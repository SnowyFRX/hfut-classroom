import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import '../models/course.dart';
import '../models/job.dart';
import '../models/settings.dart';
import 'asr.dart';
import 'hfut_api.dart';
import 'process_tools.dart';
import 'storage.dart';
import 'job_history.dart';
import 'campus_time.dart';

class JobQueue extends ChangeNotifier {
  final AppStorage storage;
  final HfutApi api;
  AppSettings settings;
  final List<MediaJob> jobs = [];
  final Map<String, Cancellation> _running = {};
  final Map<String, Future<void>> _workers = {};
  bool _closing = false;
  late final JobHistory history = JobHistory(storage);
  Future<void>? _loading;
  Future<void>? _shutdown;
  String persistenceError = '';
  Future<void> _saved = Future.value();
  Timer? _scheduleTimer;
  int _seq = 0;
  JobQueue(this.storage, this.api, this.settings);
  Future<void> load() => _loading ??= _load();
  Future<void> _load() async {
    jobs.addAll(
      await history.load(downloadDirectory: settings.downloadDirectory),
    );
    if (!_closing) {
      notifyListeners();
      _pump();
    }
  }

  Future<void> _persist() {
    if (!history.loaded) return Future<void>.value();
    final snapshot = jobs.map((j) => j.toJson()).toList();
    _saved = _saved
        .catchError((_) {})
        .then((_) => history.save(snapshot))
        .catchError((Object error) {
          persistenceError = '任务记录保存失败，请检查磁盘空间和目录权限。已有文件保留。';
          if (!_closing) notifyListeners();
        });
    return _saved;
  }

  MediaJob enqueue({
    required String title,
    required String course,
    required MediaSource source,
    required JobKind kind,
    DateTime? notBefore,
  }) {
    if (_closing) throw StateError('应用正在关闭');
    if (!history.loaded) throw StateError('任务记录正在恢复，请稍后再试。');
    if (source.live) throw const ApiToolException('直播流不作为回放下载，请选择已发布的录像。');
    final now = DateTime.now();
    final scheduledAt =
        notBefore != null && notBefore.isAfter(now) ? notBefore : null;
    final job = MediaJob(
      id: '${now.microsecondsSinceEpoch}-${_seq++}-$pid',
      title: title,
      course: course,
      source: source,
      kind: kind,
      notBefore: scheduledAt,
      stage: scheduledAt != null
          ? '已预约 ${DateFormat('MM-dd HH:mm').format(toCampus(scheduledAt))} 开始'
          : '等待处理',
    );
    jobs.insert(0, job);
    notifyListeners();
    unawaited(_persist());
    _pump();
    return job;
  }

  void _pump() {
    final now = DateTime.now();
    while (!_closing && _running.length < 2) {
      final job = jobs
          .where(
            (j) =>
                j.status == JobStatus.queued &&
                (j.notBefore == null || !j.notBefore!.isAfter(now)),
          )
          .firstOrNull;
      if (job == null) break;
      final cancellation = Cancellation();
      _running[job.id] = cancellation;
      job.notBefore = null;
      job.stage = '等待处理';
      job.status = JobStatus.running;
      final worker = _run(job, cancellation);
      _workers[job.id] = worker;
      unawaited(
        worker.whenComplete(() {
          _workers.remove(job.id);
        }),
      );
    }
    _rescheduleNextTimer();
  }

  void _rescheduleNextTimer() {
    _scheduleTimer?.cancel();
    _scheduleTimer = null;
    if (_closing) return;
    final now = DateTime.now();
    DateTime? earliest;
    for (final j in jobs) {
      if (j.status != JobStatus.queued || j.notBefore == null) continue;
      if (!j.notBefore!.isAfter(now)) {
        _scheduleTimer = Timer(Duration.zero, _pump);
        return;
      }
      if (earliest == null || j.notBefore!.isBefore(earliest)) {
        earliest = j.notBefore;
      }
    }
    if (earliest != null) {
      final delay = earliest.difference(now) + const Duration(milliseconds: 50);
      _scheduleTimer = Timer(delay, _pump);
    }
  }

  /// 提前立即开始一个尚未到点的定时预约任务
  void runScheduledNow(MediaJob job) {
    if (job.status != JobStatus.queued || job.notBefore == null) return;
    job.notBefore = null;
    job.stage = '等待处理';
    notifyListeners();
    unawaited(_persist());
    _pump();
  }

  Future<void> _run(MediaJob job, Cancellation cancel) async {
    final tools = ProcessTools(settings);
    final directory = p.join(
      settings.downloadDirectory,
      safeFilename(job.course),
    );
    final base = p.join(
      directory,
      '${safeFilename(job.title)}_${safeFilename(job.source.name)}_${job.id}',
    );
    void update(String stage, [double? progress]) {
      job.stage = stage;
      if (progress != null) job.progress = progress.clamp(0, 1);
      if (!_closing) notifyListeners();
    }

    try {
      update('读取媒体信息');
      await _persist();
      final headers = api.mediaHeaders(job.source.url);
      final audio = job.kind != JobKind.video;
      final media = '$base.${audio ? 'mp3' : 'mp4'}';
      await tools.convert(
        source: job.source.url,
        destination: media,
        audio: audio,
        cancel: cancel,
        headers: headers,
        onProgress: (p) => update(
          audio ? '提取音频' : '下载视频',
          p * (job.kind == JobKind.transcript ? .45 : 1),
        ),
      );
      cancel.check();
      if (job.kind == JobKind.transcript) {
        final key = await storage.secret('dashscope_key');
        final result = await CloudAsr(
          settings,
        ).transcribe(media, key, cancel, onStage: (stage) => update(stage, .5));
        cancel.check();
        job.transcript = result;
        await File('$base.txt').writeAsString(result.text, flush: true);
        await File(
          '$base.timestamped.txt',
        ).writeAsString(result.timestamped, flush: true);
        await File('$base.srt').writeAsString(result.srt, flush: true);
        await File(
          '$base.json',
        ).writeAsString(result.toEncodedJson(), flush: true);
        job.output = '$base.txt';
      } else {
        job.output = media;
      }
      job.status = JobStatus.completed;
      update('已完成', 1);
    } on TaskCancelled {
      job.status = JobStatus.cancelled;
      update('已取消');
    } catch (e) {
      job.status = cancel.cancelled ? JobStatus.cancelled : JobStatus.failed;
      job.error = e.toString();
      update(cancel.cancelled ? '已取消' : '处理失败');
    } finally {
      _running.remove(job.id);
      await _persist();
      if (!_closing) {
        notifyListeners();
        _pump();
      }
    }
  }

  void cancel(MediaJob job) {
    if (job.status == JobStatus.queued) {
      job.status = JobStatus.cancelled;
      job.stage = '已取消';
    } else if (job.status == JobStatus.running) {
      _running[job.id]?.cancel();
      job.stage = '正在取消';
    }
    _rescheduleNextTimer();
    notifyListeners();
    unawaited(_persist());
  }

  void retry(MediaJob job) => enqueue(
    title: job.title,
    course: job.course,
    source: job.source,
    kind: job.kind,
  );
  Future<void> remove(MediaJob job) async {
    if (job.active) return;
    jobs.remove(job);
    await history.remove(job.id);
    _rescheduleNextTimer();
    notifyListeners();
    await _persist();
  }

  Future<void> shutdown() => _shutdown ??= _stop();
  Future<void> _stop() async {
    _closing = true;
    _scheduleTimer?.cancel();
    _scheduleTimer = null;
    for (final cancel in _running.values.toList()) {
      cancel.cancel();
    }
    for (final job in jobs.where((j) => j.status == JobStatus.queued)) {
      job.status = JobStatus.cancelled;
      job.stage = '应用关闭，任务已取消';
    }
    // Persist cancellation before waiting for external processes to wind down.
    await _persist();
    await Future.wait(
      _workers.values.toList(),
    ).timeout(const Duration(seconds: 3), onTimeout: () => []);
    await _persist();
  }
}
