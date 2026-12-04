import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:webview_all/webview_all.dart';
import 'package:webview_all_linux/webview_all_linux.dart';
import 'package:webview_all_windows/webview_all_windows.dart';

import '../models/active.dart';
import '../utils/logger.dart';

/// 从环信消息 `ext` 中解析出的学习通课程活动（含签到）信息。
class EasemobCourseActivity {
  final Active active;
  final String activeTypeName;
  final String courseId;
  final String classId;
  final String courseName;

  const EasemobCourseActivity({
    required this.active,
    required this.activeTypeName,
    required this.courseId,
    required this.classId,
    required this.courseName,
  });

  bool get isSignIn => active.type == ActiveType.signIn.value;

  /// 从环信消息 `ext`（或 `attributes`）中提取 `attachment.att_chat_course`。
  static EasemobCourseActivity? tryParse(Map<String, dynamic>? ext) {
    if (ext == null || ext.isEmpty) return null;

    final attachment = _asMap(ext['attachment']);
    if (attachment == null) return null;

    final activeInfo = _asMap(attachment['att_chat_course']);
    if (activeInfo == null) return null;

    final atype = _asInt(activeInfo['atype']);
    final aid = activeInfo['aid']?.toString() ?? '';
    if (atype == null || aid.isEmpty) return null;

    final activeTypeName =
        activeInfo['atypeName']?.toString().trim().isNotEmpty == true
            ? activeInfo['atypeName'].toString()
            : (ActiveType.fromValue(atype)?.label ?? '课程活动');

    final active = Active(
      type: atype,
      id: aid,
      name: (activeInfo['title'] ?? '').toString(),
      description: (activeInfo['subTitle'] ?? '').toString(),
      startTime: 0,
      url: (activeInfo['url'] ?? '').toString(),
      attendNum: 0,
      status: true,
    );

    final courseInfo = _asMap(activeInfo['courseInfo']);
    final apnsExt = _asMap(ext['em_apns_ext']);
    final courseId = (courseInfo?['courseid'] ?? '').toString();
    final classId = (courseInfo?['classid'] ?? '').toString();
    final courseName =
        (courseInfo?['coursename'] ?? apnsExt?['em_push_title'] ?? '')
            .toString();

    return EasemobCourseActivity(
      active: active,
      activeTypeName: activeTypeName,
      courseId: courseId,
      classId: classId,
      courseName: courseName,
    );
  }
}

/// 群聊扩展附件类型（兼容环信原生媒体与学习通 `ext.attachment` 扩展）。
enum EasemobAttachmentKind { image, file, notice, link }

/// 从环信原生媒体字段或学习通 `ext.attachment` 中解析出的富媒体附件。
class EasemobRichAttachment {
  final EasemobAttachmentKind kind;
  final String title;
  final String subtitle;
  final String url;
  final String thumbUrl;
  final String shareUrl;
  final String filename;
  final int fileSize;
  final String secret;
  final String thumbSecret;
  final bool isEasemobMedia;

  const EasemobRichAttachment({
    required this.kind,
    this.title = '',
    this.subtitle = '',
    this.url = '',
    this.thumbUrl = '',
    this.shareUrl = '',
    this.filename = '',
    this.fileSize = 0,
    this.secret = '',
    this.thumbSecret = '',
    this.isEasemobMedia = false,
  });

  /// 从群聊消息中统一识别图片、文件、云盘附件与通知/链接卡片。
  static EasemobRichAttachment? tryParse(EasemobGroupMessage message) {
    if (message.type == 'img' &&
        (message.url.isNotEmpty || message.thumbUrl.isNotEmpty)) {
      return EasemobRichAttachment(
        kind: EasemobAttachmentKind.image,
        url: message.url,
        thumbUrl: message.thumbUrl,
        filename: message.filename,
        fileSize: message.fileSize,
        secret: message.secret,
        thumbSecret: message.thumbSecret,
        isEasemobMedia: true,
      );
    }

    if (message.type == 'file') {
      final name =
          message.filename.isNotEmpty ? message.filename : message.msg;
      return EasemobRichAttachment(
        kind: EasemobAttachmentKind.file,
        title: name,
        url: message.url,
        filename: name,
        fileSize: message.fileSize,
        secret: message.secret,
        isEasemobMedia: true,
      );
    }

    final attachment = _asMap(message.ext['attachment']);
    if (attachment == null) return null;

    // 1. 学习通云盘 / 文件附件
    for (final key in const ['att_clouddisk', 'att_file', 'att_doc']) {
      final fileMap = _asMap(attachment[key]);
      if (fileMap == null) continue;

      final name = _firstNonEmpty([
        fileMap['name'],
        fileMap['fileName'],
        fileMap['filename'],
        fileMap['title'],
        message.filename,
        message.msg,
      ]);
      final directUrl = _firstNonEmpty([
        fileMap['downloadUrl'],
        fileMap['downUrl'],
        fileMap['fileUrl'],
        fileMap['objectUrl'],
        fileMap['url'],
      ]);
      final shareUrl = _firstNonEmpty([
        fileMap['shareUrl'],
        fileMap['webUrl'],
        fileMap['pageUrl'],
        fileMap['link'],
      ]);
      final size = _asInt(
            fileMap['size'] ?? fileMap['fileSize'] ?? fileMap['fileLength'],
          ) ??
          0;
      if (name.isNotEmpty || directUrl.isNotEmpty || shareUrl.isNotEmpty) {
        return EasemobRichAttachment(
          kind: EasemobAttachmentKind.file,
          title: name,
          url: directUrl,
          shareUrl: shareUrl,
          filename: name,
          fileSize: size,
        );
      }
    }

    // 2. 学习通扩展图片附件
    for (final key in const ['att_pic', 'att_image']) {
      final picMap = _asMap(attachment[key]);
      if (picMap == null) continue;

      final url = _firstNonEmpty([
        picMap['url'],
        picMap['picUrl'],
        picMap['imageUrl'],
        picMap['originUrl'],
      ]);
      final thumbUrl = _firstNonEmpty([
        picMap['thumbUrl'],
        picMap['thumbnail'],
        picMap['smallUrl'],
        url,
      ]);
      if (url.isNotEmpty || thumbUrl.isNotEmpty) {
        return EasemobRichAttachment(
          kind: EasemobAttachmentKind.image,
          url: url,
          thumbUrl: thumbUrl,
          filename: _firstNonEmpty([
            picMap['name'],
            picMap['filename'],
            picMap['title'],
          ]),
        );
      }
    }

    // 3. 学习通群通知 / 链接 / 话题卡片
    for (final entry in const [
      ('att_notice', EasemobAttachmentKind.notice),
      ('att_link', EasemobAttachmentKind.link),
      ('att_topic', EasemobAttachmentKind.link),
    ]) {
      final cardMap = _asMap(attachment[entry.$1]);
      if (cardMap == null) continue;

      final title = _firstNonEmpty([
        cardMap['title'],
        cardMap['name'],
        cardMap['subject'],
        cardMap['topicName'],
      ]);
      final subtitle = _firstNonEmpty([
        cardMap['content'],
        cardMap['desc'],
        cardMap['description'],
        cardMap['summary'],
        cardMap['subTitle'],
        cardMap['text'],
      ]);
      final url = _firstNonEmpty([
        cardMap['url'],
        cardMap['link'],
        cardMap['shareUrl'],
      ]);
      if (title.isNotEmpty || subtitle.isNotEmpty || url.isNotEmpty) {
        return EasemobRichAttachment(
          kind: entry.$2,
          title: title,
          subtitle: subtitle,
          url: url,
          shareUrl: url,
        );
      }
    }

    return null;
  }
}

/// 跨平台统一的环信群聊消息模型（兼容移动端 SDK 与桌面端 WebView 桥接）。
class EasemobGroupMessage {
  final String id;
  final String from;
  final String to;
  final int time;
  final String type;
  final String msg;
  final String url;
  final String thumbUrl;
  final String filename;
  final int fileSize;
  final String secret;
  final String thumbSecret;
  final Map<String, dynamic> ext;

  const EasemobGroupMessage({
    required this.id,
    required this.from,
    required this.to,
    required this.time,
    this.type = 'txt',
    this.msg = '',
    this.url = '',
    this.thumbUrl = '',
    this.filename = '',
    this.fileSize = 0,
    this.secret = '',
    this.thumbSecret = '',
    this.ext = const {},
  });

  EasemobCourseActivity? get courseActivity =>
      EasemobCourseActivity.tryParse(ext);

  bool get isSignInActivity => courseActivity?.isSignIn ?? false;

  EasemobRichAttachment? get richAttachment =>
      EasemobRichAttachment.tryParse(this);

  /// 优先从 `ext` 提取发送者真实姓名，回退到 `from` 或 `'群成员'`。
  String get senderDisplayName {
    final attachment = _asMap(ext['attachment']);
    final courseAtt = _asMap(attachment?['att_chat_course']);
    final name = _firstNonEmpty([
      ext['userName'],
      ext['nickName'],
      ext['senderName'],
      ext['name'],
      ext['nick'],
      courseAtt?['senderName'],
      from,
    ]);
    return name.isNotEmpty ? name : '群成员';
  }

  factory EasemobGroupMessage.fromJson(Map<String, dynamic> json) {
    final extMap = _asMap(json['ext']) ?? const <String, dynamic>{};
    final rawTime = _asInt(json['time']);
    final msgText = _extractMessageText(json);

    return EasemobGroupMessage(
      id: (json['id'] ?? json['mid'] ?? json['msgId'] ?? '').toString(),
      from: (json['from'] ?? '').toString(),
      to: (json['to'] ?? '').toString(),
      time: rawTime ?? DateTime.now().millisecondsSinceEpoch,
      type: (json['type'] ?? 'txt').toString(),
      msg: msgText,
      url: (json['url'] ?? json['remotePath'] ?? '').toString(),
      thumbUrl:
          (json['thumb'] ?? json['thumbUrl'] ?? json['thumbnailRemotePath'] ?? '')
              .toString(),
      filename: (json['filename'] ?? json['displayName'] ?? '').toString(),
      fileSize:
          _asInt(json['fileLength'] ?? json['file_length'] ?? json['fileSize']) ??
              0,
      secret: (json['secret'] ?? '').toString(),
      thumbSecret:
          (json['thumbSecret'] ?? json['thumbnailSecret'] ?? '').toString(),
      ext: extMap,
    );
  }

  static String _extractMessageText(Map<String, dynamic> json) {
    final msg = json['msg'];
    if (msg is String && msg.isNotEmpty) return msg;
    final data = json['data'];
    if (data is String && data.isNotEmpty) return data;
    final customEvent = json['customEvent'];
    if (customEvent is String && customEvent.isNotEmpty) return customEvent;
    final filename = json['filename'];
    if (filename is String && filename.isNotEmpty) return filename;
    return '';
  }
}

/// 环信历史消息分页结果。
class EasemobHistoryPage {
  final List<EasemobGroupMessage> messages;
  final String? cursor;
  final bool isLast;

  const EasemobHistoryPage({
    required this.messages,
    this.cursor,
    this.isLast = true,
  });
}

/// 桌面端隐藏 WebView2 桥接官方 easemob-websdk（实现 MSYNC 实时推送与历史消息）。
///
/// 通过本地仅监听 `127.0.0.1` 随机端口的 HttpServer 提供 HTML/JS 与事件回传，
/// 绕开不同平台 WebView JS Channel 差异，实现简洁稳定的双向通信。
class EasemobWebViewBridge {
  static final EasemobWebViewBridge _instance =
      EasemobWebViewBridge._internal();
  factory EasemobWebViewBridge() => _instance;
  EasemobWebViewBridge._internal();

  static const _sdkAssetPath = 'assets/course_helper/easemob_websdk.js';
  static const _rpcTimeout = Duration(seconds: 15);
  static const _loginRpcTimeout = Duration(seconds: 20);
  static const _readyTimeout = Duration(seconds: 12);

  HttpServer? _server;
  String? _sdkScriptCache;
  WebViewController? _controller;
  OffscreenWebViewSession? _offscreenSession;
  Future<void>? _offscreenStartInFlight;

  bool _isReady = false;
  bool _isConnected = false;
  Completer<void> _readyCompleter = Completer<void>();

  String? _pendingUserName;
  String? _pendingPassword;
  String? _loggedInUser;
  Future<bool>? _loginInFlight;

  @visibleForTesting
  bool debugForceSupported = false;

  @visibleForTesting
  Future<Map<String, dynamic>> Function(
    String method,
    Map<String, dynamic> params,
  )? debugCallJsOverride;

  int _nextRequestId = 1;
  final Map<int, Completer<Map<String, dynamic>>> _pendingRpcs = {};

  final StreamController<EasemobGroupMessage> _messageController =
      StreamController<EasemobGroupMessage>.broadcast();
  final StreamController<bool> _connectionController =
      StreamController<bool>.broadcast();

  bool get isSupportedPlatform =>
      debugForceSupported || Platform.isWindows || Platform.isLinux;
  bool get isReady => _isReady;
  bool get isConnected => _isConnected;
  Uri? get bridgeUri =>
      _server == null ? null : Uri.parse('http://127.0.0.1:${_server!.port}/');

  Stream<EasemobGroupMessage> get onMessage => _messageController.stream;
  Stream<bool> get onConnectionChanged => _connectionController.stream;

  /// 启动本地 HTTP 桥接服务（幂等）。
  Future<Uri?> ensureStarted() async {
    if (!isSupportedPlatform) return null;
    if (_server != null) return bridgeUri;

    try {
      _sdkScriptCache ??= await rootBundle.loadString(_sdkAssetPath);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      server.listen(_handleHttpRequest, onError: (Object error) {
        logger.w('环信桥接 HTTP 服务异常: $error');
      });
      logger.i('环信 WebView 桥接服务已启动: http://127.0.0.1:${server.port}/');
      return bridgeUri;
    } catch (e) {
      logger.w('启动环信 WebView 桥接服务失败，已降级: $e');
      return null;
    }
  }

  /// 启动本地 HTTP 桥接服务并创建离屏 WebView2 会话（幂等、单飞）。
  Future<void> ensureOffscreenStarted() {
    if (!isSupportedPlatform ||
        (!debugForceSupported &&
            Platform.environment.containsKey('FLUTTER_TEST'))) {
      return Future.value();
    }
    if (_controller != null && _offscreenSession != null) {
      return Future.value();
    }
    return _offscreenStartInFlight ??= _startOffscreenInternal().whenComplete(
      () => _offscreenStartInFlight = null,
    );
  }

  Future<void> _startOffscreenInternal() async {
    try {
      final uri = await ensureStarted();
      if (uri == null) return;

      await _ensureDesktopWebViewEnvironment();
      if (_offscreenSession != null || _controller != null) return;

      logger.i('正在创建环信离屏 WebView 会话...');
      final session = await OffscreenWebViewSession.create()
          .timeout(const Duration(seconds: 12));
      _offscreenSession = session;
      await attachController(session.controller);
      logger.i('环信离屏 WebView 已加载桥接页: $uri');
    } catch (e, st) {
      logger.e('初始化环信离屏 WebView 桥接失败', error: e, stackTrace: st);
    }
  }

  Future<void> _ensureDesktopWebViewEnvironment() async {
    final supportDir = await getApplicationSupportDirectory();
    final sharedProfile = p.join(
      supportDir.path,
      'HFUTClassroom',
      'classroom_webview',
    );
    try {
      if (Platform.isWindows) {
        await WindowsWebViewController.ensureEnvironment(
          userDataPath: sharedProfile,
        ).timeout(const Duration(seconds: 10));
      } else if (Platform.isLinux) {
        await LinuxWebViewController.ensureEnvironment(
          userDataPath: p.join(sharedProfile, 'data'),
          cachePath: p.join(sharedProfile, 'cache'),
        ).timeout(const Duration(seconds: 10));
      }
    } catch (e) {
      logger.w('指定共享 WebView 环境失败，尝试复用现有环境: $e');
      if (Platform.isWindows) {
        await WindowsWebViewController.ensureEnvironment()
            .timeout(const Duration(seconds: 10));
      } else if (Platform.isLinux) {
        await LinuxWebViewController.ensureEnvironment()
            .timeout(const Duration(seconds: 10));
      }
    }
  }

  /// 绑定 WebViewController 并加载桥接页。
  Future<void> attachController(WebViewController controller) async {
    final uri = await ensureStarted();
    if (uri == null) return;

    _controller = controller;
    _isReady = false;
    if (_readyCompleter.isCompleted) {
      _readyCompleter = Completer<void>();
    }

    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.loadRequest(uri);
  }

  /// 登录环信 WebSDK（若桥接页尚未就绪，会在就绪后自动完成连接；并发调用合并为单飞）。
  Future<bool> login(String userName, String password) async {
    if (!isSupportedPlatform ||
        (!debugForceSupported &&
            Platform.environment.containsKey('FLUTTER_TEST')) ||
        userName.isEmpty ||
        password.isEmpty) {
      return false;
    }

    if (_isConnected && _loggedInUser == userName) {
      return true;
    }

    if (_loginInFlight != null) {
      return _loginInFlight!;
    }

    _pendingUserName = userName;
    _pendingPassword = password;

    final future = _loginInternal(userName, password);
    _loginInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_loginInFlight, future)) {
        _loginInFlight = null;
      }
    }
  }

  Future<bool> _loginInternal(String userName, String password) async {
    if (!_isReady) {
      try {
        await _readyCompleter.future.timeout(_readyTimeout);
      } catch (_) {
        // 桥接宿主尚未挂载或仍在加载，保留凭据待 ready 时自动登录
        logger.d('环信 WebView 桥接尚未就绪，将在页面就绪后自动连接');
        return false;
      }
    }

    if (_isConnected && _loggedInUser == userName) {
      return true;
    }

    return _performLogin(userName, password);
  }

  Future<bool> _performLogin(String userName, String password) async {
    try {
      final res = await _callJs(
        'login',
        {
          'user': userName,
          'pwd': password,
        },
        timeout: _loginRpcTimeout,
      );
      final ok = res['ok'] == true;
      if (ok) {
        _loggedInUser = userName;
        _setConnected(true);
      } else {
        if (!_isConnected) {
          _setConnected(false);
        }
        logger.w('环信 WebSDK 登录失败: ${res['error']}');
      }
      return ok;
    } catch (e) {
      logger.w('环信 WebSDK 登录超时或异常: $e');
      return false;
    }
  }

  /// 退出环信 WebSDK 连接。
  Future<void> logout() async {
    _pendingUserName = null;
    _pendingPassword = null;
    _loggedInUser = null;
    _loginInFlight = null;
    _setConnected(false);

    if (!_isReady || (_controller == null && debugCallJsOverride == null)) {
      return;
    }
    try {
      await _callJs('logout', const {});
    } catch (e) {
      logger.d('环信 WebSDK 退出异常（忽略）: $e');
    }
  }

  /// 拉取群聊历史消息（封装分页结果，返回消息列表）。
  Future<List<EasemobGroupMessage>> fetchHistoryMessages(
    String groupId, {
    String? cursor,
    int pageSize = 20,
  }) async {
    final page = await fetchHistoryPage(
      groupId,
      cursor: cursor,
      pageSize: pageSize,
    );
    return page.messages;
  }

  /// 拉取群聊历史消息分页（含下一页 `cursor` 与 `isLast`）。
  Future<EasemobHistoryPage> fetchHistoryPage(
    String groupId, {
    String? cursor,
    int pageSize = 20,
  }) async {
    if (!isSupportedPlatform || !_isReady || !_isConnected || groupId.isEmpty) {
      return const EasemobHistoryPage(messages: [], isLast: true);
    }

    try {
      final res = await _callJs('getHistoryMessages', {
        'targetId': groupId,
        'chatType': 'groupChat',
        'pageSize': pageSize,
        'cursor': cursor ?? '',
        'searchDirection': 'up',
      });

      if (res['ok'] != true) {
        logger.w('环信 WebSDK 拉取历史消息失败: ${res['error']}');
        return const EasemobHistoryPage(messages: [], isLast: true);
      }

      final data = _asMap(res['data']);
      final rawList = data?['messages'];
      final messages = <EasemobGroupMessage>[];
      if (rawList is List) {
        for (final item in rawList) {
          final map = _asMap(item);
          if (map != null) {
            messages.add(EasemobGroupMessage.fromJson(map));
          }
        }
      }

      final nextCursor = data?['cursor']?.toString();
      final isLast = data?['isLast'] == true ||
          nextCursor == null ||
          nextCursor.isEmpty;

      logger.i('拉取群 $groupId 历史消息成功：${messages.length} 条');
      return EasemobHistoryPage(
        messages: messages,
        cursor: (nextCursor != null && nextCursor.isNotEmpty) ? nextCursor : null,
        isLast: isLast,
      );
    } catch (e) {
      logger.w('环信 WebSDK 拉取历史消息异常: $e');
      return const EasemobHistoryPage(messages: [], isLast: true);
    }
  }

  Future<Map<String, dynamic>> _callJs(
    String method,
    Map<String, dynamic> params, {
    Duration? timeout,
  }) async {
    final override = debugCallJsOverride;
    if (override != null) {
      return override(method, params);
    }

    final controller = _controller;
    if (controller == null || !_isReady) {
      throw StateError('Easemob WebView 桥接未就绪');
    }

    final requestId = _nextRequestId++;
    final completer = Completer<Map<String, dynamic>>();
    _pendingRpcs[requestId] = completer;

    final payloadJson = jsonEncode({
      'requestId': requestId,
      'method': method,
      'params': params,
    });

    try {
      await controller.runJavaScript(
        'window.__bridgeCall && window.__bridgeCall(${jsonEncode(payloadJson)});',
      );
      return await completer.future.timeout(timeout ?? _rpcTimeout);
    } finally {
      _pendingRpcs.remove(requestId);
    }
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (request.method == 'GET' && path == '/') {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.html
          ..write(_bridgeHtml);
        await request.response.close();
        return;
      }

      if (request.method == 'GET' && path == '/easemob_websdk.js') {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType =
              ContentType('application', 'javascript', charset: 'utf-8')
          ..write(_sdkScriptCache ?? '');
        await request.response.close();
        return;
      }

      if (request.method == 'POST' && path == '/event') {
        final body = await utf8.decoder.bind(request).join();
        final json = _asMap(body);
        if (json != null) {
          _handleBridgeEvent(json);
        }
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write('{"ok":true}');
        await request.response.close();
        return;
      }

      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    } catch (e) {
      logger.w('处理环信桥接 HTTP 请求失败: $e');
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  }

  @visibleForTesting
  void handleBridgeEventForTest(Map<String, dynamic> payload) {
    _handleBridgeEvent(payload);
  }

  @visibleForTesting
  void resetForTest() {
    _isReady = false;
    _isConnected = false;
    _readyCompleter = Completer<void>();
    _pendingUserName = null;
    _pendingPassword = null;
    _loggedInUser = null;
    _loginInFlight = null;
    debugForceSupported = false;
    debugCallJsOverride = null;
  }

  void _handleBridgeEvent(Map<String, dynamic> payload) {
    final event = payload['event']?.toString() ?? '';
    switch (event) {
      case 'ready':
        _isReady = true;
        logger.i('环信 WebView 桥接页面已就绪 (ready)');
        if (!_readyCompleter.isCompleted) {
          _readyCompleter.complete();
        }
        final user = _pendingUserName;
        final pwd = _pendingPassword;
        if (user != null &&
            pwd != null &&
            !_isConnected &&
            _loginInFlight == null) {
          unawaited(login(user, pwd));
        }
        break;
      case 'connected':
        _loggedInUser ??= _pendingUserName;
        _setConnected(true);
        logger.i('环信 WebSDK 连接成功');
        break;
      case 'disconnected':
        _setConnected(false);
        break;
      case 'error':
        logger.w('环信 WebSDK 错误事件: ${payload['error']}');
        break;
      case 'message':
        final data = _asMap(payload['data']);
        if (data != null) {
          _messageController.add(EasemobGroupMessage.fromJson(data));
        }
        break;
      case 'rpc_result':
        final requestId = _asInt(payload['requestId']);
        if (requestId != null) {
          final completer = _pendingRpcs.remove(requestId);
          if (completer != null && !completer.isCompleted) {
            completer.complete(payload);
          }
        }
        break;
    }
  }

  void _setConnected(bool value) {
    if (_isConnected == value) return;
    _isConnected = value;
    _connectionController.add(value);
  }

  Future<void> dispose() async {
    _isReady = false;
    _isConnected = false;
    _loggedInUser = null;
    _loginInFlight = null;
    for (final completer in _pendingRpcs.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Bridge disposed'));
      }
    }
    _pendingRpcs.clear();
    final offscreen = _offscreenSession;
    _offscreenSession = null;
    _controller = null;
    if (offscreen != null) {
      await offscreen.close().catchError((_) {});
    }
    await _server?.close(force: true);
    _server = null;
    await _messageController.close();
    await _connectionController.close();
  }

  static const String _bridgeHtml = '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8" />
  <title>Easemob WebSDK Bridge</title>
</head>
<body>
<script src="/easemob_websdk.js"></script>
<script>
(function () {
  function postEvent(payload) {
    try {
      fetch('/event', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload)
      }).catch(function () {});
    } catch (_) {}
  }

  var sdk = (window.websdk && (window.websdk.default || window.websdk)) || window.WebIM;
  if (!sdk || !sdk.connection) {
    postEvent({ event: 'error', error: 'WebIM.connection not found' });
    return;
  }

  var conn = new sdk.connection({
    appKey: 'cx-dev#cxstudy',
    isHttpDNS: true,
    delivery: false
  });
  var currentUser = null;
  var isConnOpen = false;
  var loginPromise = null;

  function normalizeMessage(type, m, fallbackTime) {
    return {
      id: m.id || m.mid || '',
      from: m.from || '',
      to: m.to || '',
      time: m.time || fallbackTime,
      type: m.type || type || 'txt',
      msg: m.msg || m.data || m.customEvent || m.filename || '',
      url: m.url || '',
      thumb: m.thumb || m.thumbnail || '',
      filename: m.filename || '',
      fileLength: m.file_length || m.fileSize || m.fileLength || 0,
      secret: m.secret || '',
      thumbSecret: m.thumbSecret || m.thumbnailSecret || '',
      width: m.width || 0,
      height: m.height || 0,
      ext: m.ext || {}
    };
  }

  function emitMessage(type, message) {
    if (!message) return;
    postEvent({
      event: 'message',
      data: normalizeMessage(type, message, Date.now())
    });
  }

  conn.addEventHandler('bridge_handler', {
    onConnected: function () {
      isConnOpen = true;
      postEvent({ event: 'connected' });
    },
    onDisconnected: function () {
      isConnOpen = false;
      if (!loginPromise) {
        currentUser = null;
      }
      postEvent({ event: 'disconnected' });
    },
    onTextMessage: function (message) {
      emitMessage('txt', message);
    },
    onCustomMessage: function (message) {
      emitMessage('custom', message);
    },
    onFileMessage: function (message) {
      emitMessage('file', message);
    },
    onCmdMessage: function (message) {
      emitMessage('cmd', message);
    },
    onImageMessage: function (message) {
      emitMessage('img', message);
    },
    onAudioMessage: function (message) {
      emitMessage('audio', message);
    },
    onVideoMessage: function (message) {
      emitMessage('video', message);
    },
    onLocationMessage: function (message) {
      emitMessage('loc', message);
    },
    onError: function (error) {
      postEvent({
        event: 'error',
        error: (error && (error.message || error.data || JSON.stringify(error))) || 'unknown error'
      });
    }
  });

  window.__bridgeCall = async function (rawPayload) {
    var req = typeof rawPayload === 'string' ? JSON.parse(rawPayload) : rawPayload;
    var requestId = req.requestId;
    var method = req.method;
    var params = req.params || {};

    try {
      if (method === 'login') {
        if (isConnOpen && currentUser === params.user) {
          postEvent({ event: 'rpc_result', requestId: requestId, ok: true, data: {} });
          return;
        }
        if (!loginPromise) {
          loginPromise = (async function () {
            try {
              if (isConnOpen) {
                try { conn.close(); } catch (_) {}
              }
              await conn.open({
                user: params.user,
                pwd: params.pwd
              });
              currentUser = params.user;
              isConnOpen = true;
            } finally {
              loginPromise = null;
            }
          })();
        }
        await loginPromise;
        postEvent({ event: 'rpc_result', requestId: requestId, ok: true, data: {} });
        return;
      }

      if (method === 'logout') {
        currentUser = null;
        isConnOpen = false;
        conn.close();
        postEvent({ event: 'rpc_result', requestId: requestId, ok: true, data: {} });
        return;
      }

      if (method === 'getHistoryMessages') {
        var opts = {
          targetId: params.targetId,
          chatType: params.chatType || 'groupChat',
          pageSize: params.pageSize || 20,
          searchDirection: params.searchDirection || 'up'
        };
        if (params.cursor) {
          opts.cursor = params.cursor;
        }
        var res = await conn.getHistoryMessages(opts);
        var list = (res && (res.messages || (res.data && res.data.messages))) || [];
        var normalized = list.map(function (m) {
          return normalizeMessage(m.type || 'txt', m, 0);
        });
        postEvent({
          event: 'rpc_result',
          requestId: requestId,
          ok: true,
          data: {
            messages: normalized,
            cursor: (res && res.cursor) || '',
            isLast: !!(res && res.isLast)
          }
        });
        return;
      }

      postEvent({
        event: 'rpc_result',
        requestId: requestId,
        ok: false,
        error: 'Unknown method: ' + method
      });
    } catch (e) {
      postEvent({
        event: 'rpc_result',
        requestId: requestId,
        ok: false,
        error: (e && (e.message || e.data || JSON.stringify(e))) || String(e)
      });
    }
  };

  postEvent({ event: 'ready' });
})();
</script>
</body>
</html>
''';
}

/// 桌面端环信离屏 WebView2 桥接触发宿主（保持向后兼容的 Widget 挂载点）。
/// 在 `flutter test` 环境或无 WebView2 运行库时静默降级，不抛出异常。
class EasemobBridgeHost extends StatefulWidget {
  const EasemobBridgeHost({super.key});

  @override
  State<EasemobBridgeHost> createState() => _EasemobBridgeHostState();
}

class _EasemobBridgeHostState extends State<EasemobBridgeHost> {
  @override
  void initState() {
    super.initState();
    unawaited(EasemobWebViewBridge().ensureOffscreenStarted());
  }

  @override
  Widget build(BuildContext context) {
    return const SizedBox.shrink();
  }
}

Map<String, dynamic>? _asMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  if (value is String && value.isNotEmpty) {
    try {
      final decoded = jsonDecode(value);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
  }
  return null;
}

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

String _firstNonEmpty(List<dynamic> candidates) {
  for (final item in candidates) {
    if (item == null) continue;
    final text = item.toString().trim();
    if (text.isNotEmpty) return text;
  }
  return '';
}
