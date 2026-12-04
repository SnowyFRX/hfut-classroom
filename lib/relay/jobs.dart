import 'dart:async';
import 'dart:io';

import '../cli/store.dart';
import '../models/course.dart';
import '../services/process_tools.dart';

class RelayJobs {
  final AgentStore store;
  final Future<Map<String, dynamic>> Function(
    Map<String, dynamic>,
    Cancellation,
  )
  run;
  final void Function(Map<String, dynamic> job)? onFinished;
  final _jobs = <String, Map<String, dynamic>>{};
  Timer? _timer;
  Future<void> _writes = Future.value();
  Cancellation? _cancel;
  Future<void>? _work;
  bool _closed = false;

  RelayJobs(this.store, this.run, {this.onFinished});

  Future<void> load() async {
    for (final job in jsonList(await store.read('relay-jobs.json'))) {
      final id = job['id'];
      if (id is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) continue;
      if (job['state'] == 'running') {
        job['state'] = 'interrupted';
        job['error'] = '服务进程重启，核对外部调用后可手动新建任务。';
      }
      _jobs[id] = job;
    }
    await _save();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _pump());
    _pump();
  }

  List<Map<String, dynamic>> list(String owner) => _jobs.values
      .where((job) => job['owner'] == owner)
      .toList()
      .reversed
      .map(_public)
      .toList();

  Map<String, dynamic>? get(String id, String owner) {
    final job = _jobs[id];
    return job == null || job['owner'] != owner ? null : _public(job);
  }

  Map<String, dynamic> _public(Map<String, dynamic> job) => Map.of(job)
    ..remove('owner')
    ..remove('input')
    ..remove('recordingRef');

  Future<Map<String, dynamic>> add(
    String owner,
    Map<String, dynamic> spec,
  ) async {
    final id = digest('$owner\n${spec['requestId']}').substring(0, 32);
    final existing = _jobs[id];
    if (existing != null) {
      if (spec.entries.any((e) => existing[e.key] != e.value)) {
        throw StateError('requestId 已用于不同的参数');
      }
      await _writes;
      return _public(existing);
    }
    if (_jobs.length >= 1000 ||
        list(owner).where((j) => j['state'] == 'queued').length >= 20) {
      throw StateError('任务队列已满');
    }
    final job = {...spec, 'id': id, 'owner': owner, 'state': 'queued'};
    _jobs[id] = job;
    try {
      await _save();
    } catch (_) {
      _jobs.remove(id);
      rethrow;
    }
    _pump();
    return _public(job);
  }

  Future<void> cancel(String id, String owner) async {
    final job = _jobs[id];
    if (job == null || job['owner'] != owner) return;
    if (job['state'] == 'queued') {
      job['state'] = 'cancelled';
      await _save();
    } else if (job['state'] == 'running') {
      _cancel?.cancel();
    }
  }

  Future<void> _save() {
    final rows = _jobs.values.map(Map<String, dynamic>.of).toList();
    final write = _writes.then((_) => store.write('relay-jobs.json', rows));
    _writes = write.catchError((Object _) {});
    return write;
  }

  void _pump() {
    if (_closed || _work != null) return;
    final now = DateTime.now();
    final job = _jobs.values
        .where(
          (j) =>
              j['state'] == 'queued' &&
              !(DateTime.tryParse('${j['notBefore']}')?.isAfter(now) ?? false),
        )
        .firstOrNull;
    if (job == null) return;
    final cancel = _cancel = Cancellation();
    job['state'] = 'running';
    _work = () async {
      try {
        await _save();
        job['result'] = await run(job, cancel);
        cancel.check();
        job['state'] = 'succeeded';
        onFinished?.call(Map<String, dynamic>.of(job));
      } catch (_) {
        if (cancel.cancelled) {
          // 长期挂机任务（auto_scan / auto_answer）被优雅取消时保留已记录的阶段性结果
          job['state'] = 'cancelled';
        } else {
          job.remove('result');
          job['state'] = 'failed';
          job['error'] = '媒体或识别任务失败，请检查服务器配置和课程状态。';
          onFinished?.call(Map<String, dynamic>.of(job));
        }
      } finally {
        try {
          await _save();
        } catch (_) {
          stderr.writeln('relay: failed to persist job status');
        }
        _cancel = null;
        _work = null;
      }
    }();
  }

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    _cancel?.cancel();
    await _work?.timeout(const Duration(seconds: 4), onTimeout: () {});
  }
}
