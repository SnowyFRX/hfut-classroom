import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../models/course.dart';
import '../models/job.dart';
import '../models/settings.dart';
import 'asr.dart';
import 'hfut_api.dart';
import 'process_tools.dart';
import 'storage.dart';

class JobQueue extends ChangeNotifier {
  final AppStorage storage;
  final HfutApi api;
  AppSettings settings;
  final List<MediaJob> jobs = [];
  final Map<String, Cancellation> _running = {};
  final Map<String, Future<void>> _workers = {};
  bool _closing = false;
  Future<void> _saved = Future.value();
  JobQueue(this.storage, this.api, this.settings);
  Future<void> load() async {
    final data = await storage.readJson('jobs.json');
    jobs.addAll(jsonList(data).map(MediaJob.fromJson));
    notifyListeners();
  }

  Future<void> _persist() {
    final snapshot = jobs.map((j) => j.toJson()).toList();
    _saved = _saved
        .catchError((_) {})
        .then((_) => storage.writeJson('jobs.json', snapshot));
    return _saved;
  }

  MediaJob enqueue({
    required String title,
    required String course,
    required MediaSource source,
    required JobKind kind,
  }) {
    if (_closing) throw StateError('应用正在关闭');
    if (source.live) throw const ApiToolException('直播流不作为回放下载，请选择已发布的录像。');
    final job = MediaJob(
      id: '${DateTime.now().microsecondsSinceEpoch}',
      title: title,
      course: course,
      source: source,
      kind: kind,
    );
    jobs.insert(0, job);
    notifyListeners();
    unawaited(_persist());
    _pump();
    return job;
  }

  void _pump() {
    while (!_closing && _running.length < 2) {
      final job = jobs.where((j) => j.status == JobStatus.queued).firstOrNull;
      if (job == null) return;
      final cancellation = Cancellation();
      _running[job.id] = cancellation;
      job.status = JobStatus.running;
      final worker = _run(job, cancellation);
      _workers[job.id] = worker;
      unawaited(
        worker.whenComplete(() {
          _workers.remove(job.id);
        }),
      );
    }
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
    notifyListeners();
    await _persist();
  }

  Future<void> shutdown() async {
    _closing = true;
    for (final cancel in _running.values.toList()) {
      cancel.cancel();
    }
    for (final job in jobs.where((j) => j.status == JobStatus.queued)) {
      job.status = JobStatus.cancelled;
      job.stage = '应用关闭，任务已取消';
    }
    await Future.wait(_workers.values.toList());
    await _persist();
  }
}
