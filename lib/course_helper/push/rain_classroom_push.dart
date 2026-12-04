import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../api/course.dart';
import '../api/login.dart';
import '../course_helper_bootstrap.dart' show courseHelperNavigatorKey;
import '../models/user.dart';
import '../pages/presentation/presentation.dart';
import '../platform.dart';
import '../session/account.dart';
import '../utils/logger.dart';
import '../utils/storage.dart';
import 'notification.dart';

typedef OnLessonFetcher = Future<List<dynamic>?> Function({String? userId});
typedef SessionKeepAliveChecker = Future<User?> Function(User user);

/// 雨课堂（含普通雨课堂/荷塘/长江/黄河）后台消息推送与课堂内事件提醒服务。
class RainClassroomPushService {
  static final RainClassroomPushService _instance =
      RainClassroomPushService._internal();
  factory RainClassroomPushService() => _instance;
  RainClassroomPushService._internal();

  static const _enabledKey = 'rc_push_enabled';
  static const _rainClassroomAccountsKey = 'rainclassroom_accounts';
  static const Duration _defaultInterval = Duration(seconds: 5);
  static const Duration _defaultKeepAliveInterval = Duration(minutes: 25);

  bool _isEnabled = true;
  bool _isPolling = false;
  bool _isKeepingAlive = false;
  bool _hasInitialData = false;
  Timer? _timer;
  DateTime? _lastKeepAliveAt;
  Duration _keepAliveInterval = _defaultKeepAliveInterval;
  VoidCallback? _onStateChanged;
  StreamSubscription? _accountSubscription;

  final Set<String> _knownLessonIds = <String>{};
  final Map<String, String> _courseNameCache = <String, String>{};

  /// 可注入的正在上课课程查询函数（默认调用 [RCCourseApi.getOnLesson]）。
  OnLessonFetcher onLessonFetcher = RCCourseApi.getOnLesson;

  /// 可注入的会话保活续期函数（默认调用 [RCLoginApi.getUserInfo]）。
  SessionKeepAliveChecker sessionKeepAliveChecker =
      (user) => RCLoginApi(user).getUserInfo();

  bool get isEnabled => _isEnabled;
  bool get isRunning => _timer?.isActive ?? false;

  void setStateCallback(VoidCallback? callback) {
    _onStateChanged = callback;
  }

  /// 返回指定雨课堂服务器的中文名称。
  static String serverDisplayName(RainClassroomServerType server) {
    switch (server) {
      case RainClassroomServerType.yuketang:
        return '雨课堂';
      case RainClassroomServerType.pro:
        return '荷塘雨课堂';
      case RainClassroomServerType.changjiang:
        return '长江雨课堂';
      case RainClassroomServerType.huanghe:
        return '黄河雨课堂';
    }
  }

  /// 当前所选雨课堂服务器的中文名称。
  String get currentServerDisplayName =>
      serverDisplayName(PlatformManager().currentServer);

  /// 初始化持久化开关并按需启动后台轮询。
  Future<void> initialize() async {
    try {
      _isEnabled = StorageManager.prefs.getBool(_enabledKey) ?? true;
    } catch (_) {
      _isEnabled = true;
    }

    _accountSubscription ??=
        AccountChangeNotifier().accountChanges.listen((_) {
      if (_isEnabled && _hasRainClassroomAccount()) {
        start();
      } else if (!_hasRainClassroomAccount()) {
        stop();
      }
    });

    if (_isEnabled && _hasRainClassroomAccount()) {
      start();
    } else {
      _onStateChanged?.call();
    }
  }

  /// 设置是否开启雨课堂消息推送并持久化。
  Future<void> setEnabled(bool enabled) async {
    _isEnabled = enabled;
    try {
      await StorageManager.prefs.setBool(_enabledKey, enabled);
    } catch (e, stack) {
      logger.w('保存雨课堂推送开关失败', error: e, stackTrace: stack);
    }

    if (enabled) {
      start();
    } else {
      stop();
    }
    _onStateChanged?.call();
  }

  /// 开启后台轮询（仅在已开启开关且存在雨课堂账号时启动定时器）。
  void start({
    Duration interval = _defaultInterval,
    Duration keepAliveInterval = _defaultKeepAliveInterval,
  }) {
    if (!_isEnabled || !_hasRainClassroomAccount()) return;
    if (_timer?.isActive ?? false) return;

    _keepAliveInterval = keepAliveInterval;
    _lastKeepAliveAt ??= DateTime.now();
    _timer = Timer.periodic(interval, (_) => _poll());
    unawaited(_poll());
    _onStateChanged?.call();
  }

  /// 停止后台轮询并清理本次会话的基线状态。
  void stop() {
    _timer?.cancel();
    _timer = null;
    _hasInitialData = false;
    _isKeepingAlive = false;
    _lastKeepAliveAt = null;
    _knownLessonIds.clear();
    _onStateChanged?.call();
  }

  bool _hasRainClassroomAccount() {
    final rcUid =
        AccountManager.getSessionIdForPlatform(PlatformType.rainClassroom);
    return rcUid != null && rcUid.isNotEmpty;
  }

  Future<void> _poll() async {
    if (_isPolling || !_isEnabled) return;
    final rcUid =
        AccountManager.getSessionIdForPlatform(PlatformType.rainClassroom);
    if (rcUid == null || rcUid.isEmpty) return;

    _isPolling = true;
    unawaited(_keepAliveIfNeeded());
    try {
      final onLesson = await onLessonFetcher(userId: rcUid);
      if (onLesson == null) return;

      final currentIds = <String>{};
      final itemsById = <String, Map<String, dynamic>>{};
      for (final raw in onLesson) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final lessonId = (item['lessonId'] ?? item['lesson_id'] ?? '').toString();
        if (lessonId.isEmpty) continue;
        currentIds.add(lessonId);
        itemsById[lessonId] = item;
      }

      if (!_hasInitialData) {
        _knownLessonIds
          ..clear()
          ..addAll(currentIds);
        _hasInitialData = true;
        return;
      }

      final newIds = currentIds.difference(_knownLessonIds);
      _knownLessonIds
        ..clear()
        ..addAll(currentIds);

      for (final lessonId in newIds) {
        final item = itemsById[lessonId];
        if (item == null) continue;
        final courseName = await _resolveCourseName(rcUid, item);
        final serverName = currentServerDisplayName;
        await notifyClassroomEvent(
          title: '$serverName · 上课提醒',
          body: '$courseName 正在上课',
          lessonId: lessonId,
          courseName: courseName,
        );
      }
    } catch (e, stack) {
      logger.w('雨课堂后台轮询失败', error: e, stackTrace: stack);
    } finally {
      _isPolling = false;
    }
  }

  Future<String> _resolveCourseName(
    String rcUid,
    Map<String, dynamic> item,
  ) async {
    final direct = item['courseName'] ??
        item['course_name'] ??
        item['name'] ??
        item['classroomName'] ??
        item['classroom_name'];
    if (direct != null && direct.toString().trim().isNotEmpty) {
      return direct.toString().trim();
    }

    final courseId = (item['courseId'] ?? item['course_id'] ?? '').toString();
    if (courseId.isNotEmpty && _courseNameCache.containsKey(courseId)) {
      return _courseNameCache[courseId]!;
    }

    if (courseId.isNotEmpty) {
      try {
        final response = await RCCourseApi.getCourses(userId: rcUid);
        final rawList = response?['data']?['list'] ??
            response?['results'] ??
            response?['list'];
        if (rawList is List) {
          for (final raw in rawList) {
            if (raw is! Map) continue;
            final id = (raw['course_id'] ?? raw['courseId'] ?? '').toString();
            final name =
                (raw['course_name'] ?? raw['courseName'] ?? '').toString();
            if (id.isNotEmpty && name.isNotEmpty) {
              _courseNameCache[id] = name;
            }
          }
          if (_courseNameCache.containsKey(courseId)) {
            return _courseNameCache[courseId]!;
          }
        }
      } catch (_) {}
    }

    return '雨课堂课程';
  }

  /// 触发课堂事件提醒（应用内醒目 SnackBar + 系统本地通知）。
  static Future<void> notifyClassroomEvent({
    required String title,
    required String body,
    String? lessonId,
    String? courseName,
  }) async {
    final context = courseHelperNavigatorKey.currentContext;
    if (context != null && context.mounted) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.removeCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 6),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 2),
              Text(body),
            ],
          ),
          action: lessonId != null && lessonId.isNotEmpty
              ? SnackBarAction(
                  label: '进入课堂',
                  onPressed: () {
                    final nav = courseHelperNavigatorKey.currentState;
                    nav?.push(
                      MaterialPageRoute(
                        builder: (_) => PresentationPage(
                          lessonId: lessonId,
                          title: courseName ?? '课堂',
                        ),
                      ),
                    );
                  },
                )
              : null,
        ),
      );
    }

    try {
      await NotificationService().show(
        title: title,
        body: body,
        payload: lessonId,
        androidDetails: const AndroidNotificationDetails(
          'rain_classroom_push_channel',
          '雨课堂消息推送',
          channelDescription: '雨课堂上课、随堂题目、点名与签到提醒',
          importance: Importance.high,
          priority: Priority.high,
          visibility: NotificationVisibility.public,
        ),
      );
    } catch (e, stack) {
      logger.w('发送雨课堂系统通知失败', error: e, stackTrace: stack);
    }
  }

  Future<void> _keepAliveIfNeeded() async {
    if (!_isEnabled || _isKeepingAlive) return;
    final last = _lastKeepAliveAt;
    if (last != null && DateTime.now().difference(last) < _keepAliveInterval) {
      return;
    }
    await _keepAlive();
  }

  Future<void> _keepAlive() async {
    if (_isKeepingAlive) return;
    final rcUid =
        AccountManager.getSessionIdForPlatform(PlatformType.rainClassroom);
    if (rcUid == null || rcUid.isEmpty) return;

    final accounts =
        AccountManager.getAccountsForPlatform(PlatformType.rainClassroom);
    User? targetUser;
    for (final account in accounts) {
      if (account.uid == rcUid) {
        targetUser = account;
        break;
      }
    }
    if (targetUser == null) return;

    _isKeepingAlive = true;
    _lastKeepAliveAt = DateTime.now();
    try {
      final refreshedUser = await sessionKeepAliveChecker(targetUser);
      if (refreshedUser != null) {
        logger.d('雨课堂账号 ${targetUser.uid} 会话保活成功');
        if (!targetUser.status) {
          await _updateRainClassroomAccountStatus(targetUser.uid, true);
        }
      } else {
        logger.w('雨课堂账号 ${targetUser.uid} 会话保活失败，已标记为失效');
        await _updateRainClassroomAccountStatus(targetUser.uid, false);
      }
    } catch (e, stack) {
      logger.w('雨课堂会话保活异常', error: e, stackTrace: stack);
    } finally {
      _isKeepingAlive = false;
    }
  }

  Future<void> _updateRainClassroomAccountStatus(
    String uid,
    bool status,
  ) async {
    if (PlatformManager().isRainClassroom) {
      AccountManager.getAccountById(uid)?.setStatus(status);
    }

    try {
      final accountsJson =
          StorageManager.prefs.getString(_rainClassroomAccountsKey);
      if (accountsJson == null) return;

      final List<dynamic> decoded = json.decode(accountsJson) as List<dynamic>;
      bool changed = false;
      for (final raw in decoded) {
        if (raw is Map && raw['uid']?.toString() == uid) {
          if (raw['status'] != status) {
            raw['status'] = status;
            changed = true;
          }
          break;
        }
      }
      if (changed) {
        await StorageManager.prefs.setString(
          _rainClassroomAccountsKey,
          json.encode(decoded),
        );
      }
    } catch (e, stack) {
      logger.w('更新雨课堂账号状态失败', error: e, stackTrace: stack);
    }
  }

  @visibleForTesting
  Future<void> pollOnceForTest() => _poll();

  @visibleForTesting
  Future<void> keepAliveOnceForTest() => _keepAlive();

  @visibleForTesting
  void resetForTest() {
    stop();
    _isEnabled = true;
    _isPolling = false;
    _isKeepingAlive = false;
    _lastKeepAliveAt = null;
    _keepAliveInterval = _defaultKeepAliveInterval;
    _courseNameCache.clear();
    onLessonFetcher = RCCourseApi.getOnLesson;
    sessionKeepAliveChecker = (user) => RCLoginApi(user).getUserInfo();
  }
}
