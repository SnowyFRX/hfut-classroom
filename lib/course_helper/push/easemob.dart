import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:im_flutter_sdk/im_flutter_sdk.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../classroom_core/easemob_msync.dart';
import '../course_helper_bootstrap.dart' show courseHelperNavigatorKey;
import '../models/active.dart';
import '../platform.dart';
import '../session/account.dart';
import '../utils/logger.dart';
import '../utils/time.dart';
import 'easemob_desktop.dart';
import 'easemob_webview_bridge.dart';
import 'notification.dart';

export 'easemob_desktop.dart' show EasemobGroup;
export 'easemob_webview_bridge.dart'
    show
        EasemobAttachmentKind,
        EasemobCourseActivity,
        EasemobGroupMessage,
        EasemobHistoryPage,
        EasemobRichAttachment;

/// 跳转到课程活动的回调签名，由 UI 层注入，避免 push 层直接依赖 pages/
typedef NavigateToActiveCallback = Future<void> Function(
  BuildContext context,
  Active active,
  String courseId,
  String classId,
  String courseName,
);

/// 环信即时通讯（移动端使用 im_flutter_sdk，桌面端使用纯 Dart REST 客户端）
class EasemobIM {
  static final EasemobIM _instance = EasemobIM._internal();
  factory EasemobIM() => _instance;
  EasemobIM._internal();

  static const _appKey = 'cx-dev#cxstudy';

  /// 点击活动通知弹窗后的页面跳转回调，由 UI 层注入
  static NavigateToActiveCallback? onNavigateToActive;

  bool get _isSupportedPlatform => Platform.isAndroid || Platform.isIOS;

  /// 当前平台是否为桌面端（使用 REST + 纯 Dart MSYNC 长连接）
  bool get isDesktopRestOnly => !_isSupportedPlatform;

  /// 桌面端 MSYNC 长连接（或桥接）是否已连上环信实时推送
  bool get isBridgeConnected =>
      !_isSupportedPlatform && (_msync.connected || _bridge.isConnected);

  /// 环信登录成功后的平台差异化提示文案（供账号页闹铃开关等 UI 展示）
  String get loginSuccessMessage {
    if (!isDesktopRestOnly) return '已开启消息推送';
    return isBridgeConnected
        ? '环信已登录并建立实时长连接（支持群聊历史与实时活动推送）'
        : '环信已登录，可查看群聊列表；实时活动推送重连中';
  }

  final EasemobDesktopClient _desktop = EasemobDesktopClient();
  final EasemobWebViewBridge _bridge = EasemobWebViewBridge();
  late final EasemobMsyncClient _msync = EasemobMsyncClient(
    onActivities: (events, realtime) {
      if (!realtime) return;
      for (final ev in events) {
        final activity = EasemobCourseActivity.tryParse(ev.rawExt);
        if (activity != null) {
          unawaited(_dispatchCourseActivity(activity, ev.serverTime));
        }
      }
    },
    onKicked: (reason) {
      logger.w('环信长连接被其他设备顶下线: $reason');
    },
  );

  final StreamController<bool> _connController =
      StreamController<bool>.broadcast();
  Stream<bool> get onConnectionStream => _connController.stream;

  StreamSubscription<EasemobGroupMessage>? _bridgeMsgSub;
  StreamSubscription<bool>? _bridgeConnSub;
  StreamSubscription<bool>? _msyncConnSub;

  bool _isLoggedIn = false;
  bool get isLoggedIn =>
      _isSupportedPlatform ? _isLoggedIn : (_desktop.isLoggedIn || _msync.connected);

  Function(bool)? _onConnectionChanged;

  final List<_ActivityPayload> _pending = [];
  Timer? _dialogDebounce;

  void setConnectionCallback(Function(bool)? callback) {
    _onConnectionChanged = callback;
  }

  void _emitConnChanged(bool value) {
    _onConnectionChanged?.call(value);
    if (!_connController.isClosed) {
      _connController.add(value);
    }
  }

  Future<void> initialize({
    Function(bool)? onConnectionChanged,
    Function(ChatMessage)? onMessageReceived,
  }) async {
    if (onConnectionChanged != null) {
      _onConnectionChanged = onConnectionChanged;
    }

    if (!_isSupportedPlatform) {
      _msyncConnSub ??= _msync.onConnectionChanged.listen((connected) {
        if (connected) {
          _isLoggedIn = true;
        }
        _emitConnChanged(connected || _desktop.isLoggedIn);
      });
      _bridgeMsgSub ??= _bridge.onMessage.listen((msg) {
        unawaited(_handleDesktopBridgeMessage(msg));
      });
      _bridgeConnSub ??= _bridge.onConnectionChanged.listen((connected) {
        if (connected) {
          _isLoggedIn = true;
        }
        _emitConnChanged(connected || _desktop.isLoggedIn || _msync.connected);
      });

      final restored = await _desktop.restoreSession();
      _isLoggedIn = restored;
      if (restored) {
        _emitConnChanged(true);
        final cxAccount =
            AccountManager.getActiveAccountForPlatform(PlatformType.chaoxing);
        final imAccount = cxAccount?.imAccount;
        final userName = imAccount?['userName'];
        final password = imAccount?['password'];
        if (userName != null &&
            userName.isNotEmpty &&
            password != null &&
            password.isNotEmpty) {
          unawaited(_msync.start(userName, password));
        } else {
          logger.w('环信桌面端已恢复 REST 会话，但未找到学习通活跃账号 IM 凭据，跳过 MSYNC 连接');
        }
      }
      return;
    }

    try {
      final options = ChatOptions.withAppKey(_appKey, osType: 2);
      // 使用 Linux 登录，避免让移动设备掉线
      await ChatClient.getInstance.init(options);

      ChatClient.getInstance.addConnectionEventHandler(
        'easemob_conn_handler',
        ConnectionEventHandler(
          onConnected: () {
            _isLoggedIn = true;
            logger.i('已连接到环信服务器');
            _onConnectionChanged?.call(true);
          },
          onDisconnected: () {
            logger.i('断开连接');
            _onConnectionChanged?.call(false);
          },
          // 用户从其他设备登录
          onUserDidLoginFromOtherDevice: (info) {
            _isLoggedIn = false;
            _onConnectionChanged?.call(false);
            _showKickedDialog(info);
          },
        ),
      );

      ChatClient.getInstance.chatManager.addEventHandler(
        'easemob_msg_handler',
        ChatEventHandler(
          onMessagesReceived: (List<ChatMessage> messages) {
            logger.i('收到 ${messages.length} 条新消息');
            for (final message in messages) {
              onMessageReceived?.call(message);
              _handleMessage(message);
            }
          },
        ),
      );

      _isLoggedIn = await ChatClient.getInstance.isLoginBefore();
    } catch (e) {
      logger.e('Easemob 初始化错误: $e');
    }
  }

  Future<bool> login(String userName, String password) async {
    if (!_isSupportedPlatform) {
      final results = await Future.wait([
        _desktop.login(userName, password),
        _msync.start(userName, password).then((_) => true),
      ]);
      final ok = results[0] || _msync.connected;
      _isLoggedIn = ok;
      _emitConnChanged(ok);
      return ok;
    }

    try {
      await ChatClient.getInstance.loginWithPassword(userName, password);
      _isLoggedIn = true;

      // 登录后检查并请求通知权限
      final status = await Permission.notification.status;
      if (status.isDenied) {
        await Permission.notification.request();
      }
      return true;
    } catch (e) {
      logger.e('Easemob 登录失败: $e');
      return false;
    }
  }

  Future<bool> loginCurrentAccount() async {
    final user =
        AccountManager.getActiveAccountForPlatform(PlatformType.chaoxing);
    final imAccount = user?.imAccount;
    if (imAccount == null) return false;
    final userName = imAccount['userName'];
    final password = imAccount['password'];
    if (userName == null || password == null) return false;

    return login(userName, password);
  }

  Future<void> logout() async {
    if (!_isSupportedPlatform) {
      await Future.wait([
        _desktop.logout(),
        _msync.stop(),
        _bridge.logout(),
      ]);
      _isLoggedIn = false;
      _emitConnChanged(false);
      return;
    }

    try {
      await ChatClient.getInstance.logout(true);
      _isLoggedIn = false;
      _onConnectionChanged?.call(false);
    } catch (e) {
      logger.e('Easemob 退出失败: $e');
    }
  }

  /// 分页拉取当前用户加入的全部群聊（移动端走 SDK，桌面端走 REST）。
  Future<List<EasemobGroup>> fetchJoinedGroups() async {
    if (!isLoggedIn) return [];

    if (!_isSupportedPlatform) {
      try {
        return await _desktop.fetchJoinedGroups();
      } finally {
        _isLoggedIn = _desktop.isLoggedIn;
      }
    }

    final all = <EasemobGroup>[];
    const pageSize = 20;
    var pageNum = 0;

    while (true) {
      final page =
          await ChatClient.getInstance.groupManager.fetchJoinedGroupsFromServer(
        pageSize: pageSize,
        pageNum: pageNum,
        needMemberCount: true,
      );

      for (final g in page) {
        all.add(
          EasemobGroup(
            groupId: g.groupId,
            groupName: g.groupName,
            desc: g.desc,
            memberCount: g.memberCount,
            avatarUrl: g.avatarUrl,
          ),
        );
      }

      if (page.length < pageSize) break;
      pageNum++;
    }

    return all;
  }

  /// 统一分页拉取群聊历史消息（桌面端走 WebView 桥接，移动端走 im_flutter_sdk）。
  Future<EasemobHistoryPage> fetchGroupMessages(
    String groupId, {
    String? cursor,
    int pageSize = 20,
  }) async {
    if (!isLoggedIn || groupId.isEmpty) {
      return const EasemobHistoryPage(messages: [], isLast: true);
    }

    if (!_isSupportedPlatform) {
      if (_bridge.isConnected) {
        return _bridge.fetchHistoryPage(
          groupId,
          cursor: cursor,
          pageSize: pageSize,
        );
      }
      // 通过纯 Dart 环信漫游接口拉取历史群聊消息（免依赖隐藏 WebView）
      final token = _msync.accessToken ?? _desktop.accessToken ?? '';
      final uid = _desktop.currentUserName ??
          AccountManager.getActiveAccountForPlatform(
            PlatformType.chaoxing,
          )?.imAccount?['userName'] ??
          '';
      if (token.isEmpty || uid.isEmpty || (cursor != null && cursor.isNotEmpty)) {
        return const EasemobHistoryPage(messages: [], isLast: true);
      }
      final list = await _msync.fetchGroupRoamingMessages(token, uid, groupId);
      final converted = list
          .map(
            (m) => EasemobGroupMessage(
              id: m.id,
              from: m.from,
              to: m.to,
              time: m.time,
              type: m.type,
              msg: m.msg,
              url: m.url,
              thumbUrl: m.thumbUrl,
              filename: m.filename,
              fileSize: m.fileSize,
              secret: m.secret,
              thumbSecret: m.thumbSecret,
              ext: m.ext,
            ),
          )
          .toList();
      return EasemobHistoryPage(messages: converted, isLast: true);
    }

    final merged = <String, EasemobGroupMessage>{};
    String? nextCursor;

    try {
      final result = await ChatClient.getInstance.chatManager
          .fetchHistoryMessagesByOption(
        groupId,
        ChatConversationType.GroupChat,
        cursor: cursor,
        pageSize: pageSize,
      );
      nextCursor = result.cursor;
      for (final msg in result.data) {
        final converted = _fromSdkMessage(msg);
        merged[converted.id] = converted;
      }
    } catch (e) {
      logger.e('加载云端历史消息失败: $e');
    }

    // 首次拉取时补充本地数据库中的历史消息并去重
    if (cursor == null || cursor.isEmpty) {
      try {
        final conversation =
            await ChatClient.getInstance.chatManager.getConversation(
          groupId,
          type: ChatConversationType.GroupChat,
        );
        if (conversation != null) {
          final local = await conversation.loadMessages(
            startMsgId: '',
            loadCount: pageSize,
            direction: ChatSearchDirection.Up,
          );
          for (final msg in local) {
            final converted = _fromSdkMessage(msg);
            merged.putIfAbsent(converted.id, () => converted);
          }
        }
      } catch (e) {
        logger.e('加载本地历史消息失败: $e');
      }
    }

    final messages = merged.values.toList()
      ..sort((a, b) => b.time.compareTo(a.time));

    return EasemobHistoryPage(
      messages: messages,
      cursor: (nextCursor != null && nextCursor.isNotEmpty) ? nextCursor : null,
      isLast: nextCursor == null || nextCursor.isEmpty,
    );
  }

  /// 构造环信媒体资源请求头（仅对 easemob.com / easecdn.com 域名附加认证与解密信息）。
  Map<String, String> mediaHeadersFor(
    EasemobGroupMessage message, {
    bool thumbnail = false,
  }) {
    final targetUrl =
        (thumbnail && message.thumbUrl.isNotEmpty) ? message.thumbUrl : message.url;
    final lower = targetUrl.toLowerCase();
    final isEasemobDomain =
        lower.contains('easemob.com') || lower.contains('easecdn.com');
    if (!isEasemobDomain) {
      return const {};
    }

    final headers = <String, String>{
      'Accept': 'application/octet-stream',
    };
    final token = _desktop.accessToken;
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    final secret = (thumbnail && message.thumbSecret.isNotEmpty)
        ? message.thumbSecret
        : message.secret;
    if (secret.isNotEmpty) {
      headers['share-secret'] = secret;
    }
    if (thumbnail) {
      headers['thumbnail'] = 'true';
    }
    return headers;
  }

  EasemobGroupMessage _fromSdkMessage(ChatMessage message) {
    var msgText = '';
    var url = '';
    var thumbUrl = '';
    var filename = '';
    var fileSize = 0;
    var secret = '';
    var thumbSecret = '';

    final body = message.body;
    if (body is ChatTextMessageBody) {
      msgText = body.content;
    } else if (body is ChatCustomMessageBody) {
      msgText = body.event;
    } else if (body is ChatImageMessageBody) {
      filename = body.displayName ?? '';
      msgText = filename;
      url = body.remotePath ?? '';
      thumbUrl = body.thumbnailRemotePath ?? '';
      fileSize = body.fileSize ?? 0;
      secret = body.secret ?? '';
      thumbSecret = body.thumbnailSecret ?? '';
    } else if (body is ChatFileMessageBody) {
      filename = body.displayName ?? '';
      msgText = filename;
      url = body.remotePath ?? '';
      fileSize = body.fileSize ?? 0;
      secret = body.secret ?? '';
    }

    return EasemobGroupMessage(
      id: message.msgId,
      from: message.from ?? '',
      to: message.to ?? '',
      time: message.serverTime,
      type: body.type.name,
      msg: msgText,
      url: url,
      thumbUrl: thumbUrl,
      filename: filename,
      fileSize: fileSize,
      secret: secret,
      thumbSecret: thumbSecret,
      ext: message.attributes ?? const {},
    );
  }

  Future<void> _handleDesktopBridgeMessage(EasemobGroupMessage message) async {
    final activity = message.courseActivity;
    if (activity == null) return;
    await _dispatchCourseActivity(activity, message.time);
  }

  Future<void> _handleMessage(ChatMessage message) async {
    final attributes = message.attributes;
    if (attributes == null) return;

    logger.d('消息: ${message.toJson()}');
    final activity = EasemobCourseActivity.tryParse(attributes);
    if (activity == null) return;

    await _dispatchCourseActivity(activity, message.serverTime);
  }

  Future<void> _dispatchCourseActivity(
    EasemobCourseActivity activity,
    int serverTime,
  ) async {
    await NotificationService().show(
      title: '课程活动',
      body: '收到来自${activity.courseName}的${activity.activeTypeName}活动',
      payload: '${activity.active.id}|${activity.courseId}|${activity.classId}',
      androidDetails: const AndroidNotificationDetails(
        'course_activity_channel',
        '课程活动',
        channelDescription: '接收课程活动通知',
        importance: Importance.high,
        priority: Priority.high,
        visibility: NotificationVisibility.public,
      ),
    );

    ActivityMessageStore().add(activity.courseId, activity.classId);
    _pending.add(
      _ActivityPayload(
        active: activity.active,
        activeTypeName: activity.activeTypeName,
        courseId: activity.courseId,
        classId: activity.classId,
        courseName: activity.courseName,
        serverTime: serverTime,
      ),
    );
    _scheduleDialog();
  }

  void _scheduleDialog() {
    _dialogDebounce?.cancel();
    _dialogDebounce = Timer(const Duration(milliseconds: 400), () {
      final pending = List<_ActivityPayload>.from(_pending);
      _pending.clear();
      if (pending.isEmpty) return;

      if (pending.length == 1) {
        _showActivityDialog(pending.first);
      } else {
        _showActivityListDialog(pending);
      }
    });
  }

  void _showActivityDialog(_ActivityPayload payload) {
    final context = courseHelperNavigatorKey.currentContext;
    if (context == null) return;

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('课程活动'),
        content: SingleChildScrollView(
          child: Text(
            '收到来自${payload.courseName}的${payload.activeTypeName}活动',
            style: const TextStyle(fontSize: 15),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () async {
              await PlatformManager().setPlatform(PlatformType.chaoxing);
              if (dialogContext.mounted) {
                Navigator.pop(dialogContext);
              }
              if (context.mounted) {
                await onNavigateToActive?.call(
                  context,
                  payload.active,
                  payload.courseId,
                  payload.classId,
                  '',
                );
              }
            },
            child: const Text('立即参与'),
          ),
        ],
      ),
    );
  }

  void _showActivityListDialog(List<_ActivityPayload> list) {
    final context = courseHelperNavigatorKey.currentContext;
    if (context == null) return;

    final reversed = list.reversed.toList();

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('课程活动'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: reversed.length,
            itemBuilder: (itemContext, index) {
              final payload = reversed[index];
              final title = payload.active.name.isEmpty
                  ? payload.activeTypeName
                  : payload.active.name;
              final subtitle = payload.courseName.isEmpty
                  ? payload.activeTypeName
                  : payload.courseName;

              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: Theme.of(
                    itemContext,
                  ).colorScheme.secondaryContainer,
                  child: Icon(
                    payload.active.getIcon(),
                    color: Theme.of(
                      itemContext,
                    ).colorScheme.onSecondaryContainer,
                  ),
                ),
                title: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Text(
                  formatRelativeTime(
                    DateTime.fromMillisecondsSinceEpoch(payload.serverTime),
                  ),
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
                onTap: () async {
                  await PlatformManager().setPlatform(PlatformType.chaoxing);
                  if (context.mounted) {
                    await onNavigateToActive?.call(
                      context,
                      payload.active,
                      payload.courseId,
                      payload.classId,
                      '',
                    );
                  }
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showKickedDialog(LoginExtensionInfo info) {
    final context = courseHelperNavigatorKey.currentContext;
    if (context == null) return;

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: SingleChildScrollView(
          child: Text(
            '当前学习通IM账号在${info.deviceName}登录',
            style: const TextStyle(fontSize: 15),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () async {
              await PlatformManager().setPlatform(PlatformType.chaoxing);
              await loginCurrentAccount();
              if (dialogContext.mounted) {
                Navigator.pop(dialogContext);
              }
            },
            child: const Text('重新登录'),
          ),
        ],
      ),
    );
  }

  void dispose() {
    _dialogDebounce?.cancel();
    if (!_isSupportedPlatform) {
      unawaited(_bridgeMsgSub?.cancel());
      unawaited(_bridgeConnSub?.cancel());
      _bridgeMsgSub = null;
      _bridgeConnSub = null;
      _isLoggedIn = false;
      return;
    }

    ChatClient.getInstance.chatManager.removeEventHandler(
      'easemob_msg_handler',
    );
    ChatClient.getInstance.removeConnectionEventHandler(
      'easemob_conn_handler',
    );
    _isLoggedIn = false;
  }
}

class _ActivityPayload {
  final Active active;
  final String activeTypeName;
  final String courseId;
  final String classId;
  final String courseName;
  final int serverTime;

  _ActivityPayload({
    required this.active,
    required this.activeTypeName,
    required this.courseId,
    required this.classId,
    required this.courseName,
    required this.serverTime,
  });
}

/// 课程活动未读消息存储。
class ActivityMessageStore {
  static final ActivityMessageStore _instance =
      ActivityMessageStore._internal();
  factory ActivityMessageStore() => _instance;
  ActivityMessageStore._internal();

  final Map<String, _CourseUnread> _unread = {};
  final StreamController<void> _controller = StreamController.broadcast();

  Stream<void> get changes => _controller.stream;

  String _key(String courseId, String classId) => '$courseId|$classId';

  void add(String courseId, String classId) {
    _unread.putIfAbsent(_key(courseId, classId), () => _CourseUnread()).count++;
    _controller.add(null);
  }

  int countOf(String courseId, String classId) =>
      _unread[_key(courseId, classId)]?.count ?? 0;

  void clear(String courseId, String classId) {
    if (_unread.remove(_key(courseId, classId)) != null) {
      _controller.add(null);
    }
  }

  void clearAll() {
    if (_unread.isNotEmpty) {
      _unread.clear();
      _controller.add(null);
    }
  }
}

class _CourseUnread {
  int count = 0;
}
