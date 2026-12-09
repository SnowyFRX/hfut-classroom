import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/course.dart';
import 'storage.dart';
import 'campus_time.dart';

class ScheduledLive {
  final Course course;
  final DateTime at;
  final DateTime until;
  final List<String> sourceIds;
  final bool scan;

  const ScheduledLive(
    this.course,
    this.at,
    this.until,
    this.sourceIds,
    this.scan,
  );

  static ScheduledLive? fromJson(Map<String, dynamic> json) {
    final course = Course(jsonMap(json['course']));
    final at = courseDate(json['at']);
    final until = courseDate(json['until']);
    if (course.id.isEmpty ||
        at == null ||
        until == null ||
        !until.isAfter(at)) {
      return null;
    }
    final sources = json['sourceIds'];
    return ScheduledLive(
      course,
      at,
      until,
      sources is List ? sources.whereType<String>().toList() : const [],
      json['scan'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'course': {
      'id': course.id,
      'courseName': course.subject,
      'startTime': course.start?.toIso8601String(),
      'endTime': course.end?.toIso8601String(),
      'status': 1,
    },
    'at': at.toIso8601String(),
    'until': until.toIso8601String(),
    'sourceIds': sourceIds,
    'scan': scan,
  };
}

class LiveSchedule extends ChangeNotifier {
  final AppStorage storage;
  final Future<bool> Function(ScheduledLive) onStart;
  final _entries = <String, ScheduledLive>{};
  Timer? _timer;
  Future<void> _writes = Future.value();
  bool _closed = false;
  bool _starting = false;
  bool _loaded = false;
  String status = '';
  ScheduledLive? active;

  LiveSchedule(this.storage, {required this.onStart});

  List<ScheduledLive> get entries =>
      _entries.values.toList()..sort((a, b) => a.at.compareTo(b.at));
  bool contains(ScheduledLive entry) =>
      !_closed &&
      identical(_entries[entry.course.id], entry) &&
      entry.until.isAfter(campusNow());

  Future<void> load() async {
    final rows = jsonList(await storage.readJson('scheduled_live.json'));
    if (_closed) return;
    for (final row in rows) {
      final entry = ScheduledLive.fromJson(row);
      if (entry != null && entry.until.isAfter(campusNow())) {
        _entries[entry.course.id] = entry;
      }
    }
    _loaded = true;
    _changed();
  }

  Future<void> add(ScheduledLive entry) async {
    if (!_loaded || _closed) throw StateError('定时播放尚未就绪。');
    final old = _entries[entry.course.id];
    _entries[entry.course.id] = entry;
    try {
      await _save();
    } catch (_) {
      if (identical(_entries[entry.course.id], entry)) {
        if (old == null) {
          _entries.remove(entry.course.id);
        } else {
          _entries[entry.course.id] = old;
        }
      }
      rethrow;
    }
    _changed();
    unawaited(check());
  }

  Future<void> remove(String id) async {
    final old = _entries.remove(id);
    if (old == null) return;
    try {
      await _save();
    } catch (_) {
      _entries.putIfAbsent(id, () => old);
      rethrow;
    } finally {
      _changed();
    }
  }

  Future<void> clear() async {
    _entries.clear();
    active = null;
    status = '';
    _changed();
    if (_loaded) await _save();
  }

  void _changed() {
    if (_closed) return;
    if (_entries.isEmpty && active == null) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(
        const Duration(seconds: 15),
        (_) => unawaited(check()),
      );
    }
    notifyListeners();
  }

  Future<void> _save() {
    final snapshot = entries.map((entry) => entry.toJson()).toList();
    final write = _writes.then(
      (_) => storage.writeJson('scheduled_live.json', snapshot),
    );
    _writes = write.catchError((Object _) {});
    return write;
  }

  Future<void> check() async {
    if (_closed || _starting || !_loaded) return;
    _starting = true;
    try {
      final now = campusNow();
      if (active != null && !active!.until.isAfter(now)) {
        active = null;
        _changed();
      }
      final oldCount = _entries.length;
      _entries.removeWhere((_, entry) => !entry.until.isAfter(now));
      if (oldCount != _entries.length) {
        await _save();
        _changed();
      }
      if (_closed) return;
      final due = entries.where((entry) => !entry.at.isAfter(now)).firstOrNull;
      if (due == null) return;
      if (!await onStart(due) || !contains(due)) return;
      active = due;
      _entries.remove(due.course.id);
      status = '已打开 ${due.course.subject}';
      _changed();
      await _save();
    } catch (_) {
      status = '暂时无法打开或保存定时课堂';
      _changed();
    } finally {
      _starting = false;
    }
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    super.dispose();
  }
}
