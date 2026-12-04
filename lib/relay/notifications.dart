import 'dart:async';
import 'dart:math';

import '../cli/store.dart';
import '../models/course.dart';

/// 中继服务端推送分类常量
abstract final class RelayPushCategory {
  /// PPT 扫签到命中与自动签到结果
  static const qrSign = 'qr_sign';

  /// 挂机 AI 答题草稿与自动提交结果
  static const autoAnswer = 'auto_answer';

  /// 雨课堂/长江雨课堂开课提醒
  static const lessonStart = 'lesson_start';

  /// 全天候自动签到与人工介入提醒
  static const autoSign = 'auto_sign';

  /// 下载与课堂转写任务完成/失败
  static const jobStatus = 'job_status';

  /// 中继账号过期与系统告警
  static const system = 'system';

  static const all = <String>[
    qrSign,
    autoAnswer,
    lessonStart,
    autoSign,
    jobStatus,
    system,
  ];

  static const labels = <String, String>{
    qrSign: 'PPT 扫签到结果',
    autoAnswer: '挂机答题提醒',
    lessonStart: '雨课堂开课提醒',
    autoSign: '全天候自动签到',
    jobStatus: '下载与转写完成',
    system: '账号与系统告警',
  };

  static bool isValid(String value) => all.contains(value);

  static String labelOf(String category) => labels[category] ?? category;
}

/// 单台配对设备在中继端保存的推送偏好
class RelayNotificationPrefs {
  final bool enabled;
  final List<String> categories;

  RelayNotificationPrefs({
    this.enabled = true,
    List<String>? categories,
  }) : categories = normalizeCategories(categories ?? RelayPushCategory.all);

  static List<String> normalizeCategories(Iterable<String> raw) {
    final seen = <String>{};
    final result = <String>[];
    for (final item in raw) {
      if (RelayPushCategory.isValid(item) && seen.add(item)) {
        result.add(item);
      }
    }
    return result;
  }

  factory RelayNotificationPrefs.fromJson(Map<String, dynamic> json) {
    final enabled = json['enabled'] is bool ? json['enabled'] as bool : true;
    final rawCategories = json['categories'];
    final categories = rawCategories is List
        ? normalizeCategories(rawCategories.whereType<String>())
        : List<String>.from(RelayPushCategory.all);
    return RelayNotificationPrefs(enabled: enabled, categories: categories);
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'categories': List<String>.from(categories),
  };
}

/// 中继推送消息实体
class RelayNotification {
  final int seq;
  final String category;
  final String title;
  final String body;
  final DateTime at;
  final String? owner;
  final Map<String, dynamic> meta;

  const RelayNotification({
    required this.seq,
    required this.category,
    required this.title,
    required this.body,
    required this.at,
    this.owner,
    this.meta = const {},
  });

  factory RelayNotification.fromJson(Map<String, dynamic> json) {
    final seq = (json['seq'] as num?)?.toInt() ?? 0;
    final rawCategory = (json['category'] ?? '').toString();
    final category = RelayPushCategory.isValid(rawCategory)
        ? rawCategory
        : RelayPushCategory.system;
    final at =
        DateTime.tryParse((json['at'] ?? '').toString()) ?? DateTime.now();
    final rawOwner = json['owner'];
    return RelayNotification(
      seq: seq,
      category: category,
      title: (json['title'] ?? '').toString(),
      body: (json['body'] ?? '').toString(),
      at: at,
      owner: rawOwner is String && rawOwner.isNotEmpty ? rawOwner : null,
      meta: json['meta'] is Map ? jsonMap(json['meta']) : const {},
    );
  }

  /// 对外返回给客户端的公开视图（不暴露内部 owner 哈希）
  Map<String, dynamic> toPublicJson() => {
    'seq': seq,
    'category': category,
    'title': title,
    'body': body,
    'at': at.toUtc().toIso8601String(),
    'meta': meta,
  };

  /// 持久化到中继磁盘的完整视图
  Map<String, dynamic> toStorageJson() => {
    ...toPublicJson(),
    if (owner != null) 'owner': owner,
  };
}

/// 中继服务端消息推送总线（纯 Dart，零 Flutter 依赖）
class RelayNotificationHub {
  static const int maxQueueSize = 200;
  static const String _queueFile = 'relay-notifications.json';
  static const String _prefsFile = 'relay-push-prefs.json';

  final AgentStore store;
  final List<RelayNotification> _items = [];
  final Map<String, RelayNotificationPrefs> _prefs = {};
  int _seq = 0;
  Future<void> _queueWrites = Future.value();
  Future<void> _prefsWrites = Future.value();

  RelayNotificationHub(this.store);

  int get latestSeq => _seq;

  /// 从磁盘恢复最近 200 条通知与各设备偏好
  Future<void> load() async {
    final queueRaw = await store.read(_queueFile);
    if (queueRaw is Map) {
      final map = jsonMap(queueRaw);
      final persistedSeq = (map['seq'] as num?)?.toInt() ?? 0;
      _items.clear();
      for (final row in jsonList(map['items'])) {
        final item = RelayNotification.fromJson(row);
        if (item.seq > 0) {
          _items.add(item);
          _seq = max(_seq, item.seq);
        }
      }
      _seq = max(_seq, persistedSeq);
      if (_items.length > maxQueueSize) {
        _items.removeRange(0, _items.length - maxQueueSize);
      }
    }

    final prefsRaw = await store.read(_prefsFile);
    if (prefsRaw is Map) {
      _prefs.clear();
      for (final entry in jsonMap(prefsRaw).entries) {
        if (entry.value is Map) {
          _prefs[entry.key] = RelayNotificationPrefs.fromJson(
            jsonMap(entry.value),
          );
        }
      }
    }
  }

  /// 发布一条推送消息并持久化（仅保留最近 200 条）
  Future<RelayNotification> publish({
    required String category,
    required String title,
    required String body,
    String? owner,
    Map<String, dynamic> meta = const {},
  }) async {
    if (!RelayPushCategory.isValid(category)) {
      throw ArgumentError.value(category, 'category', '不支持的推送分类');
    }
    final item = RelayNotification(
      seq: ++_seq,
      category: category,
      title: title,
      body: body,
      at: DateTime.now().toUtc(),
      owner: owner,
      meta: Map<String, dynamic>.from(meta),
    );
    _items.add(item);
    if (_items.length > maxQueueSize) {
      _items.removeRange(0, _items.length - maxQueueSize);
    }
    await _saveQueue();
    return item;
  }

  /// 读取设备推送偏好（未配置时默认全开启）
  RelayNotificationPrefs prefsFor(String owner) =>
      _prefs[owner] ?? RelayNotificationPrefs();

  /// 保存设备推送偏好
  Future<RelayNotificationPrefs> savePrefs(
    String owner,
    RelayNotificationPrefs prefs,
  ) async {
    final normalized = RelayNotificationPrefs(
      enabled: prefs.enabled,
      categories: prefs.categories,
    );
    _prefs[owner] = normalized;
    await _savePrefs();
    return normalized;
  }

  /// 按设备偏好与分类过滤拉取 seq > since 的增量通知
  Map<String, dynamic> list({
    required String owner,
    int since = 0,
    Set<String>? categories,
    int limit = 50,
  }) {
    final prefs = prefsFor(owner);
    if (!prefs.enabled) {
      return {
        'items': const <Map<String, dynamic>>[],
        'latestSeq': _seq,
      };
    }

    final allowed = prefs.categories.toSet();
    final effective = categories == null
        ? allowed
        : allowed.intersection(categories);
    if (effective.isEmpty) {
      return {
        'items': const <Map<String, dynamic>>[],
        'latestSeq': _seq,
      };
    }

    final safeLimit = limit.clamp(1, maxQueueSize);
    final matched = _items
        .where(
          (item) =>
              item.seq > since &&
              (item.owner == null || item.owner == owner) &&
              effective.contains(item.category),
        )
        .take(safeLimit)
        .map((item) => item.toPublicJson())
        .toList();

    return {
      'items': matched,
      'latestSeq': _seq,
    };
  }

  Future<void> _saveQueue() {
    final snapshot = {
      'seq': _seq,
      'items': _items.map((item) => item.toStorageJson()).toList(),
    };
    final write = _queueWrites.then((_) => store.write(_queueFile, snapshot));
    _queueWrites = write.catchError((Object _) {});
    return write;
  }

  Future<void> _savePrefs() {
    final snapshot = {
      for (final entry in _prefs.entries) entry.key: entry.value.toJson(),
    };
    final write = _prefsWrites.then((_) => store.write(_prefsFile, snapshot));
    _prefsWrites = write.catchError((Object _) {});
    return write;
  }
}
