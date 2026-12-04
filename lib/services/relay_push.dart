import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../course_helper/push/notification.dart';
import '../models/course.dart';
import '../relay/notifications.dart' show RelayPushCategory;
import 'hfut_api.dart';
import 'storage.dart';

export '../relay/notifications.dart' show RelayPushCategory;

/// 客户端中继推送偏好设置
class RelayPushPrefs {
  final bool enabled;
  final Set<String> categories;
  final int pollIntervalSec;
  final int lastSeq;

  RelayPushPrefs({
    this.enabled = false,
    Set<String>? categories,
    int pollIntervalSec = 10,
    int lastSeq = 0,
  }) : categories = Set<String>.unmodifiable(
         (categories ?? RelayPushCategory.all.toSet()).where(
           RelayPushCategory.isValid,
         ),
       ),
       pollIntervalSec = pollIntervalSec.clamp(5, 300),
       lastSeq = max(0, lastSeq);

  RelayPushPrefs copyWith({
    bool? enabled,
    Set<String>? categories,
    int? pollIntervalSec,
    int? lastSeq,
  }) => RelayPushPrefs(
    enabled: enabled ?? this.enabled,
    categories: categories ?? this.categories,
    pollIntervalSec: pollIntervalSec ?? this.pollIntervalSec,
    lastSeq: lastSeq ?? this.lastSeq,
  );

  factory RelayPushPrefs.fromJson(Map<String, dynamic> json) {
    final enabled = json['enabled'] is bool ? json['enabled'] as bool : false;
    final rawCategories = json['categories'];
    final categories = rawCategories is List
        ? rawCategories
              .whereType<String>()
              .where(RelayPushCategory.isValid)
              .toSet()
        : RelayPushCategory.all.toSet();
    final interval = (json['pollIntervalSec'] as num?)?.toInt() ?? 10;
    final lastSeq = (json['lastSeq'] as num?)?.toInt() ?? 0;
    return RelayPushPrefs(
      enabled: enabled,
      categories: categories,
      pollIntervalSec: interval,
      lastSeq: lastSeq,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'categories': categories.toList(),
    'pollIntervalSec': pollIntervalSec,
    'lastSeq': lastSeq,
  };
}

/// 客户端接收到的单条中继推送消息
class RelayPushMessage {
  final int seq;
  final String category;
  final String title;
  final String body;
  final DateTime at;
  final Map<String, dynamic> meta;

  const RelayPushMessage({
    required this.seq,
    required this.category,
    required this.title,
    required this.body,
    required this.at,
    this.meta = const {},
  });

  factory RelayPushMessage.fromJson(Map<String, dynamic> json) {
    final seq = (json['seq'] as num?)?.toInt() ?? 0;
    final rawCategory = (json['category'] ?? '').toString();
    final category = RelayPushCategory.isValid(rawCategory)
        ? rawCategory
        : RelayPushCategory.system;
    final at =
        DateTime.tryParse((json['at'] ?? '').toString()) ?? DateTime.now();
    return RelayPushMessage(
      seq: seq,
      category: category,
      title: (json['title'] ?? '').toString(),
      body: (json['body'] ?? '').toString(),
      at: at,
      meta: json['meta'] is Map ? jsonMap(json['meta']) : const {},
    );
  }

  Map<String, dynamic> toJson() => {
    'seq': seq,
    'category': category,
    'title': title,
    'body': body,
    'at': at.toUtc().toIso8601String(),
    'meta': meta,
  };
}

/// 客户端中继推送轮询、持久化与通知分发服务
class RelayPushService extends ChangeNotifier {
  static const String _storageFile = 'relay_push.json';
  static const int maxHistory = 50;

  final HfutApi api;
  final AppStorage storage;
  final Future<void> Function(RelayPushMessage message)? _notificationSender;

  /// 桌面端/应用内收到新推送时的可选回调（如弹 Toast 或横幅）
  void Function(RelayPushMessage message)? onIncomingMessage;

  RelayPushPrefs _prefs = RelayPushPrefs();
  final List<RelayPushMessage> _history = [];
  Timer? _timer;
  bool _initialized = false;
  bool _polling = false;
  bool _disposed = false;
  bool? _connectedOverride;
  String? _lastError;

  RelayPushService({
    required this.api,
    required this.storage,
    this.onIncomingMessage,
    Future<void> Function(RelayPushMessage message)? notificationSender,
  }) : _notificationSender = notificationSender;

  RelayPushPrefs get prefs => _prefs;
  List<RelayPushMessage> get history => List.unmodifiable(_history);
  bool get initialized => _initialized;
  bool get polling => _polling;
  String? get lastError => _lastError;

  /// 当前是否已连接并认证到中继
  bool get connectedToRelay =>
      _connectedOverride ?? (api.settings.usingRelay && api.authenticated);

  /// 供 lib/main.dart 联动 Android 前台保活服务 setBackgroundTasks
  bool get activeForBackground => _prefs.enabled && connectedToRelay;

  /// 外部显式同步中继连接状态（如在登录/切换中继后调用）
  void updateConnection(bool connected) {
    if (_connectedOverride == connected) return;
    _connectedOverride = connected;
    _syncPollingTimer();
    notifyListeners();
  }

  /// 初始化：从 AppStorage 恢复配置与最近 50 条历史记录
  Future<void> initialize() async {
    final raw = await storage.readJson(_storageFile);
    if (raw is Map) {
      final map = jsonMap(raw);
      if (map['prefs'] is Map) {
        _prefs = RelayPushPrefs.fromJson(jsonMap(map['prefs']));
      }
      _history
        ..clear()
        ..addAll(
          jsonList(map['history'])
              .map(RelayPushMessage.fromJson)
              .where((m) => m.seq > 0)
              .take(maxHistory),
        );
    }
    _initialized = true;
    _syncPollingTimer();
    if (!_disposed) notifyListeners();
  }

  /// 更新推送配置：保存本地并在已连接中继时同步 PUT /v1/notifications/prefs
  Future<void> updatePrefs(RelayPushPrefs next) async {
    _prefs = next.copyWith();
    _lastError = null;
    await _persist();
    _syncPollingTimer();
    if (!_disposed) notifyListeners();

    if (connectedToRelay) {
      try {
        await api.relayRequest(
          '/v1/notifications/prefs',
          method: 'PUT',
          data: {
            'enabled': _prefs.enabled,
            'categories': _prefs.categories.toList(),
          },
        );
      } catch (e) {
        _lastError = '$e';
        if (!_disposed) notifyListeners();
      }
    }
  }

  /// 执行一次增量拉取
  Future<List<RelayPushMessage>> pollOnce() async {
    if (_disposed || !connectedToRelay || _polling) return const [];
    if (_prefs.categories.isEmpty) return const [];

    _polling = true;
    try {
      final csv = Uri.encodeQueryComponent(_prefs.categories.join(','));
      final data = await api.relayRequest(
        '/v1/notifications?since=${_prefs.lastSeq}&categories=$csv&limit=$maxHistory',
      );
      final latestSeq = (data['latestSeq'] as num?)?.toInt() ?? _prefs.lastSeq;
      final incoming = jsonList(data['items'])
          .map(RelayPushMessage.fromJson)
          .where(
            (msg) =>
                msg.seq > _prefs.lastSeq &&
                _prefs.categories.contains(msg.category),
          )
          .toList()
        ..sort((a, b) => a.seq.compareTo(b.seq));

      var nextSeq = max(_prefs.lastSeq, latestSeq);
      for (final msg in incoming) {
        nextSeq = max(nextSeq, msg.seq);
      }

      if (incoming.isNotEmpty || nextSeq != _prefs.lastSeq) {
        _prefs = _prefs.copyWith(lastSeq: nextSeq);
        if (incoming.isNotEmpty) {
          for (final msg in incoming) {
            _history.removeWhere((existing) => existing.seq == msg.seq);
            _history.insert(0, msg);
          }
          if (_history.length > maxHistory) {
            _history.removeRange(maxHistory, _history.length);
          }
        }
        await _persist();
      }

      _lastError = null;
      if (!_disposed) notifyListeners();

      for (final msg in incoming) {
        await _dispatchNotification(msg);
        onIncomingMessage?.call(msg);
      }
      return incoming;
    } catch (e) {
      _lastError = '$e';
      if (!_disposed) notifyListeners();
      return const [];
    } finally {
      _polling = false;
    }
  }

  /// 发送一条测试推送并立即拉取一次验证
  Future<RelayPushMessage?> sendTestPush({
    String category = RelayPushCategory.system,
  }) async {
    final created = await api.relayRequest(
      '/v1/notifications/test',
      method: 'POST',
      data: {'category': category},
    );
    final polled = await pollOnce();
    if (polled.isNotEmpty) return polled.last;
    if (created.isNotEmpty) return RelayPushMessage.fromJson(created);
    return null;
  }

  /// 清空本地推送历史
  Future<void> clearHistory() async {
    _history.clear();
    await _persist();
    if (!_disposed) notifyListeners();
  }

  void _syncPollingTimer() {
    _timer?.cancel();
    _timer = null;
    if (_disposed || !_prefs.enabled || !connectedToRelay) return;
    _timer = Timer.periodic(
      Duration(seconds: _prefs.pollIntervalSec),
      (_) => unawaited(pollOnce()),
    );
  }

  Future<void> _persist() => storage.writeJson(_storageFile, {
    'prefs': _prefs.toJson(),
    'history': _history.map((m) => m.toJson()).toList(),
  });

  Future<void> _dispatchNotification(RelayPushMessage msg) async {
    try {
      if (_notificationSender != null) {
        await _notificationSender(msg);
        return;
      }
      await NotificationService().show(
        title: msg.title,
        body: msg.body,
        payload: 'relay_push:${msg.category}:${msg.seq}',
        androidDetails: _androidDetailsFor(msg.category),
      );
    } catch (_) {
      // 桌面端或测试环境插件未注册时安全降级，不崩溃
    }
  }

  static AndroidNotificationDetails _androidDetailsFor(String category) {
    final (channelId, channelName, desc) = switch (category) {
      RelayPushCategory.qrSign => (
        'relay_push_qr_sign',
        '中继 PPT 扫签到',
        'PPT 扫签到命中与自动签到结果通知',
      ),
      RelayPushCategory.autoAnswer => (
        'relay_push_auto_answer',
        '中继挂机答题',
        '挂机 AI 答题草稿与自动提交结果通知',
      ),
      RelayPushCategory.lessonStart => (
        'relay_push_lesson_start',
        '中继开课提醒',
        '雨课堂/长江雨课堂开课提醒通知',
      ),
      RelayPushCategory.jobStatus => (
        'relay_push_job_status',
        '中继任务状态',
        '视频下载、音频提取与课堂转写任务状态通知',
      ),
      _ => (
        'relay_push_system',
        '中继系统告警',
        '中继账号失效与系统状态告警通知',
      ),
    };
    return AndroidNotificationDetails(
      channelId,
      channelName,
      channelDescription: desc,
      importance: Importance.high,
      priority: Priority.high,
      visibility: NotificationVisibility.public,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}
