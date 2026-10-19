import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';
import '../models/course.dart';
import '../services/asr.dart';
import '../services/hfut_api.dart';
import '../services/process_tools.dart';
import 'cli.dart';
import 'frames.dart';
import 'store.dart';

class AgentJobs {
  final CliContext context;
  AgentStore get store => context.store;
  AgentJobs(this.context);
  static const terminal = ['succeeded', 'failed', 'cancelled', 'interrupted'];
  void validateId(String id) {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw const CliFailure('invalid_job_id', '无效任务 ID。', 2);
    }
  }

  Future<Map<String, dynamic>> _read(String id) async {
    validateId(id);
    final value = await store.read('jobs/$id.json');
    if (value == null) throw const CliFailure('job_not_found', '找不到任务。', 4);
    return jsonMap(value);
  }

  bool _alive(int processId) {
    if (processId <= 0) return false;
    if (Platform.isLinux) return Directory('/proc/$processId').existsSync();
    if (!Platform.isWindows) return false;
    final handle = OpenProcess(SYNCHRONIZE, FALSE, processId);
    if (handle == 0) return false;
    try {
      return WaitForSingleObject(handle, 0) == WAIT_TIMEOUT;
    } finally {
      CloseHandle(handle);
    }
  }

  Future<Map<String, dynamic>> status(String id) async {
    final job = await _read(id);
    if (!terminal.contains(job['state'])) {
      final owner = number(job['workerPid']);
      final created =
          DateTime.tryParse('${job['updatedAt']}') ?? DateTime.now();
      if ((owner > 0 && !_alive(owner)) ||
          (owner == 0 && DateTime.now().difference(created).inSeconds > 30)) {
        return {
          ...job,
          'state': 'interrupted',
          'error': {
            'code': 'worker_interrupted',
            'message': '任务进程已退出，可以使用 jobs retry 恢复。',
          },
        };
      }
    }
    return job;
  }

  Future<List<Map<String, dynamic>>> list({
    String? sessionId,
    int limit = 100,
  }) async {
    final values = <Map<String, dynamic>>[];
    await for (final file in Directory(store.path('jobs')).list()) {
      if (file is! File || !file.path.endsWith('.json')) continue;
      final id = p.basenameWithoutExtension(file.path);
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) continue;
      final job = await status(id);
      if (sessionId != null && jsonMap(job['spec'])['sessionId'] != sessionId) {
        continue;
      }
      values.add(job);
    }
    values.sort((a, b) => '${b['updatedAt']}'.compareTo('${a['updatedAt']}'));
    return values.take(limit).toList();
  }

  Future<bool> _artifactsExist(Map<String, dynamic> job) async {
    if (job['state'] != 'succeeded') return false;
    final result = jsonMap(job['result']);
    final files = <String>[
      if (result['audio'] is String) result['audio'] as String,
      if (result['video'] is String) result['video'] as String,
      if (result['transcript'] is String) result['transcript'] as String,
      if (result['index'] is String) result['index'] as String,
      for (final frame in jsonList(result['frames'])) '${frame['path']}',
    ];
    if (files.isEmpty) return false;
    for (final path in files) {
      if (!await File(path).exists() || await File(path).length() == 0) {
        return false;
      }
    }
    return true;
  }

  Future<Map<String, dynamic>> submit(String kind) async {
    final args = context.args;
    if (!['frames', 'video', 'audio', 'transcript'].contains(kind)) {
      throw const CliFailure('invalid_kind', 'kind 必须为 video 或 audio。', 2);
    }
    final input = args['file'] as String?;
    final sessionId = args['session-id'] as String?;
    if ((input == null) == (sessionId == null)) {
      throw const CliFailure(
        'invalid_input',
        '必须且只能指定 --file 或 --session-id。',
        2,
      );
    }
    final channel = args['channel'] as String? ?? 'auto';
    if (!['auto', 'ppt', 'teacher'].contains(channel)) {
      throw const CliFailure(
        'invalid_channel',
        'channel 必须为 auto、ppt 或 teacher。',
        2,
      );
    }
    final spec = <String, dynamic>{
      'kind': kind,
      'sessionId': sessionId,
      'sourceId': args['source-id'],
      'channel': channel,
      if (kind != 'frames') 'audioTargetMb': context.api.settings.audioTargetMb,
    };
    if (input != null) {
      final file = File(input);
      if (!await file.exists()) {
        throw const CliFailure('file_not_found', '输入文件不存在。', 4);
      }
      final resolved = await file.resolveSymbolicLinks();
      final stat = await file.stat();
      spec.addAll({
        'file': resolved,
        'size': stat.size,
        'modified': stat.modified.toIso8601String(),
      });
    }
    if (kind == 'frames') {
      spec['times'] = frameTimes(
        at: args['at'] as String?,
        from: args['from'] as String?,
        to: args['to'] as String?,
        every: args['every'] as String?,
        limit: positiveOption(args, 'limit', 100, maximum: 1000),
      );
      final width = positiveOption(args, 'width', 1600, maximum: 7680);
      if (width < 64) {
        throw const CliFailure('invalid_width', '截图宽度不能小于 64。', 2);
      }
      final format = args['format'] as String? ?? 'png';
      if (!['png', 'jpg'].contains(format)) {
        throw const CliFailure('invalid_format', 'format 必须为 png 或 jpg。', 2);
      }
      spec.addAll({'width': width, 'format': format});
    }
    if (kind == 'transcript') {
      spec.addAll({
        'asrModel': context.api.settings.asrModel,
        'asrLanguage': context.api.settings.asrLanguage,
        'asrBase': context.api.settings.asrBase,
      });
    }
    final output = args['output'] as String?;
    if (output != null) spec['output'] = p.absolute(output);
    final fingerprint = digest(jsonEncode(spec));
    final requestId = args['request-id'] as String?;
    final id = digest(
      requestId == null ? fingerprint : 'request:$requestId',
    ).substring(0, 32);
    var shouldStart = false;
    final job = await store.locked('submit', () async {
      final raw = await store.read('jobs/$id.json');
      if (raw != null) {
        final previous = await status(id);
        if (previous['fingerprint'] != fingerprint) {
          throw const CliFailure('request_conflict', 'request-id 已用于不同参数。', 2);
        }
        if (previous['state'] == 'succeeded' &&
            !await _artifactsExist(previous)) {
          throw const CliFailure(
            'artifacts_missing',
            '任务输出已删除，请使用 jobs retry 重新生成。',
            4,
          );
        }
        return {...previous, 'reused': true};
      }
      if (kind == 'transcript' &&
          (await context.credential(
            'DASHSCOPE_API_KEY',
            'dashscope_key',
          )).isEmpty) {
        throw const CliFailure(
          'asr_key_required',
          '请在桌面端配置转写密钥，或通过 auth asr-key / DASHSCOPE_API_KEY 设置。',
          3,
        );
      }
      if (sessionId != null) {
        // Resolve permission/channel now; workers request fresh URLs, never persist tokens.
        await context.replay(
          sessionId,
          sourceId: args['source-id'] as String?,
          channel: channel,
          audio: kind != 'frames' && kind != 'video',
        );
      }
      final now = DateTime.now().toIso8601String();
      final value = <String, dynamic>{
        'id': id,
        'kind': kind,
        'state': 'queued',
        'stage': '等待处理',
        'progress': 0,
        'createdAt': now,
        'updatedAt': now,
        'fingerprint': fingerprint,
        'spec': spec,
        'attempt': 1,
      };
      await store.write('jobs/$id.json', value);
      shouldStart = true;
      return value;
    });
    if (shouldStart) await _launch(id);
    if (args['wait'] == true) {
      return wait(id, positiveOption(args, 'timeout', 300, maximum: 10800));
    }
    return job;
  }

  Future<void> _launch(String id) async {
    try {
      await Process.start(
        Platform.resolvedExecutable,
        [
          if (Platform.script.path.endsWith('.dart'))
            Platform.script.toFilePath(),
          'jobs',
          '_run',
          '--job-id',
          id,
          if (context.args['data-dir'] != null) ...[
            '--data-dir',
            store.root.path,
          ],
        ],
        mode: ProcessStartMode.detached,
        workingDirectory: store.root.path,
      );
    } on ProcessException {
      final job = await _read(id);
      job.addAll({
        'state': 'failed',
        'error': {
          'code': 'worker_launch_failed',
          'message': '无法启动任务进程，请使用完整 CLI 安装目录。',
        },
      });
      await store.write('jobs/$id.json', job);
      throw const CliFailure('worker_launch_failed', '无法启动任务进程。', 6);
    }
  }

  Future<Map<String, dynamic>> wait(String id, int seconds) async {
    final deadline = DateTime.now().add(Duration(seconds: seconds));
    while (true) {
      final job = await status(id);
      if (terminal.contains(job['state'])) return job;
      if (DateTime.now().isAfter(deadline)) {
        return {...job, 'waitTimedOut': true};
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  Future<Map<String, dynamic>> cancel(String id) async {
    final job = await status(id);
    if (terminal.contains(job['state'])) return job;
    await File(store.path('jobs/$id.cancel')).writeAsString('cancel');
    return {
      ...job,
      'cancelRequested': true,
      'cloudTaskMayContinue':
          job['cloudTaskId'] != null || job['submissionStarted'] == true,
    };
  }

  Future<Map<String, dynamic>> retry(String id) async {
    var start = false;
    final result = await store.locked('submit', () async {
      final job = await status(id);
      if (!terminal.contains(job['state'])) return job;
      if (job['state'] == 'succeeded' && await _artifactsExist(job)) {
        return {...job, 'reused': true};
      }
      if (job['submissionStarted'] == true &&
          job['cloudTaskId'] == null &&
          context.args['resubmit'] != true) {
        throw const CliFailure(
          'submission_unknown',
          '上次云端提交结果未知。请先核查云端账单；确认要再次提交时使用 --resubmit。',
          3,
        );
      }
      final marker = File(store.path('jobs/$id.cancel'));
      if (await marker.exists()) await marker.delete();
      job.addAll({
        'state': 'queued',
        'stage': '等待重试',
        'progress': 0,
        'updatedAt': DateTime.now().toIso8601String(),
        'workerPid': 0,
        'attempt': number(job['attempt']) + 1,
      });
      job.remove('error');
      if (context.args['resubmit'] == true) {
        job.remove('cloudTaskId');
        job.remove('submissionStarted');
      }
      await store.write('jobs/$id.json', job);
      start = true;
      return job;
    });
    if (start) await _launch(id);
    return context.args['wait'] == true
        ? wait(id, positiveOption(context.args, 'timeout', 300, maximum: 10800))
        : result;
  }

  Future<void> run(String id) async {
    validateId(id);
    await store.locked('jobs/$id', () async {
      final job = await _read(id);
      if (terminal.contains(job['state'])) return;
      final cancel = Cancellation();
      final marker = File(store.path('jobs/$id.cancel'));
      Future<void> writes = Future.value();
      Future<void> persist() {
        job['updatedAt'] = DateTime.now().toIso8601String();
        final snapshot = jsonDecode(jsonEncode(job));
        writes = writes.then((_) => store.write('jobs/$id.json', snapshot));
        return writes;
      }

      void stage(String text) {
        job['stage'] = text;
        unawaited(persist());
      }

      job['workerPid'] = pid;
      await persist();
      final timer = Timer.periodic(const Duration(milliseconds: 300), (_) {
        if (marker.existsSync() && !cancel.cancelled) cancel.cancel();
      });
      CloudAsr? asr;
      try {
        // One media pipeline per profile; queued workers retain separate cancel markers.
        await store.locked('media-worker', () async {
          cancel.check();
          job['state'] = 'running';
          await persist();
          final spec = jsonMap(job['spec']);
          if (spec['audioTargetMb'] is int) {
            context.api.settings.audioTargetMb = spec['audioTargetMb'] as int;
          }
          if (spec['asrModel'] is String) {
            context.api.settings.asrModel = spec['asrModel'] as String;
          }
          if (spec['asrLanguage'] is String) {
            context.api.settings.asrLanguage = spec['asrLanguage'] as String;
          }
          if (spec['asrBase'] is String) {
            context.api.settings.asrBase = spec['asrBase'] as String;
          }
          final kind = '${job['kind']}';
          final sessionId = spec['sessionId'] as String?;
          final local = spec['file'] as String?;
          late String source;
          var headers = <String, String>{};
          var channel = 'local';
          var sourceId = 'local';
          if (local != null) {
            final stat = await File(local).stat();
            if (stat.size != spec['size'] ||
                stat.modified.toIso8601String() != spec['modified']) {
              throw const CliFailure('input_changed', '输入文件已更改，请重新提交任务。', 4);
            }
            source = local;
          } else {
            stage('获取录播地址');
            final replay = await context.replay(
              sessionId!,
              sourceId: spec['sourceId'] as String?,
              channel: '${spec['channel']}',
              audio: kind != 'frames' && kind != 'video',
            );
            source = replay.url;
            headers = replay.headers;
            channel = replay.channel;
            sourceId = replay.sourceId;
          }
          final output = spec['output'] as String? ?? store.path('artifacts');
          final directory = p.join(output, id);
          await Directory(directory).create(recursive: true);
          final tools = ProcessTools(context.api.settings);
          var lastProgress = DateTime(1970);
          void progress(double value) {
            job['progress'] = kind == 'transcript' ? value * .45 : value;
            final now = DateTime.now();
            if (now.difference(lastProgress).inMilliseconds >= 500) {
              lastProgress = now;
              unawaited(persist());
            }
          }

          final result = <String, dynamic>{
            'sessionId': sessionId,
            'sourceId': sourceId,
            'channel': channel,
            'directory': directory,
          };
          if (kind == 'frames') {
            stage('读取视频信息');
            final info = await tools.probe(source, cancel, headers: headers);
            final times = (spec['times'] as List).cast<num>();
            final duration = (info['duration'] as num).toDouble();
            if (duration > 0 && times.any((t) => t >= duration)) {
              throw const CliFailure(
                'time_out_of_range',
                '至少一个截图时间超出视频时长，请缩小范围。',
                2,
              );
            }
            final frames = <Map<String, dynamic>>[];
            for (var i = 0; i < times.length; i++) {
              stage('截取画面 ${i + 1}/${times.length}');
              final timestamp = (times[i] * 1000).round();
              final frame = await tools.frame(
                source: source,
                destination: p.join(
                  directory,
                  'frame_${i.toString().padLeft(4, '0')}_${timestamp.toString().padLeft(10, '0')}.${spec['format']}',
                ),
                seconds: times[i].toDouble(),
                cancel: cancel,
                maxWidth: number(spec['width'], 1600),
                headers: headers,
                mediaInfo: info,
              );
              frames.add({
                ...frame,
                'sessionId': sessionId,
                'sourceId': sourceId,
                'channel': channel,
              });
              job['progress'] = (i + 1) / times.length;
              await persist();
            }
            final index = p.join(directory, 'frames.json');
            await File(index).writeAsString(
              jsonEncode({
                'sessionId': sessionId,
                'sourceId': sourceId,
                'channel': channel,
                'duration': duration,
                'frames': frames,
              }),
              flush: true,
            );
            result.addAll({'index': index, 'frames': frames});
          } else {
            final audio = p.join(directory, 'audio.mp3');
            if (kind == 'video') {
              stage('下载视频');
              result['video'] = await tools.convert(
                source: source,
                destination: p.join(directory, 'video.mp4'),
                audio: false,
                cancel: cancel,
                headers: headers,
                onProgress: progress,
              );
            } else {
              if (!await File(audio).exists()) {
                stage('提取音频');
                await tools.convert(
                  source: source,
                  destination: audio,
                  audio: true,
                  cancel: cancel,
                  headers: headers,
                  onProgress: progress,
                );
              }
              result['audio'] = audio;
              if (kind == 'transcript') {
                final key = await context.credential(
                  'DASHSCOPE_API_KEY',
                  'dashscope_key',
                );
                if (key.isEmpty) {
                  throw const CliFailure('asr_key_required', '没有配置转写密钥。', 3);
                }
                asr = CloudAsr(context.api.settings);
                final Transcript transcript;
                if (job['cloudTaskId'] != null) {
                  transcript = await asr!.resume(
                    '${job['cloudTaskId']}',
                    key,
                    cancel,
                    onStage: stage,
                  );
                } else {
                  if (job['submissionStarted'] == true) {
                    throw const CliFailure(
                      'submission_unknown',
                      '云端提交结果未知，请核查后显式重试。',
                      3,
                    );
                  }
                  transcript = await asr!.transcribe(
                    audio,
                    key,
                    cancel,
                    onStage: stage,
                    onSubmitting: () async {
                      job['submissionStarted'] = true;
                      await persist();
                    },
                    onSubmitted: (taskId) async {
                      job['cloudTaskId'] = taskId;
                      await persist();
                    },
                  );
                }
                final path = p.join(directory, 'transcript.json');
                await File(
                  path,
                ).writeAsString(transcript.toEncodedJson(), flush: true);
                await File(
                  p.join(directory, 'transcript.txt'),
                ).writeAsString(transcript.text, flush: true);
                await File(
                  p.join(directory, 'transcript.srt'),
                ).writeAsString(transcript.srt, flush: true);
                await File(
                  p.join(directory, 'timestamps.txt'),
                ).writeAsString(transcript.timestamped, flush: true);
                result.addAll({
                  'transcript': path,
                  'segments': transcript.segments.length,
                });
              }
            }
          }
          cancel.check();
          job.addAll({
            'state': 'succeeded',
            'stage': '完成',
            'progress': 1,
            'result': result,
          });
        });
      } catch (error) {
        job.addAll({
          'state': error is TaskCancelled ? 'cancelled' : 'failed',
          'stage': error is TaskCancelled ? '已取消' : '失败',
          'error': {
            'code': error is CliFailure
                ? error.code
                : error is TaskCancelled
                ? 'cancelled'
                : 'processing_failed',
            'message': error is CliFailure
                ? error.message
                : error is ApiException || error is ApiToolException
                ? '$error'
                : '媒体处理失败，请检查文件、配置和磁盘空间。',
          },
          'cloudTaskMayContinue': job['submissionStarted'] == true,
        });
      } finally {
        timer.cancel();
        asr?.client.close(force: true);
        await persist();
        await writes;
      }
    });
  }
}
