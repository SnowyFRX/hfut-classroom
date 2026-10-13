import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import '../models/course.dart';
import '../models/settings.dart';
import 'process_tools.dart';

/// A single, unguessable path exposes exactly one file. Directory browsing is impossible.
class AudioFileServer {
  final File file;
  final String accessPath;
  HttpServer? _server;
  AudioFileServer(this.file)
    : accessPath =
          '/${List.generate(24, (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')).join()}/${Uri.encodeComponent(p.basename(file.path))}';
  Future<int> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_serve);
    return _server!.port;
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.uri.path != Uri.parse(accessPath).path ||
          !['GET', 'HEAD'].contains(request.method)) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final size = await file.length();
      var start = 0;
      var end = size - 1;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
        if (match == null || (match[1]!.isEmpty && match[2]!.isEmpty)) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
          await response.close();
          return;
        }
        if (match[1]!.isEmpty) {
          start = max(0, size - int.parse(match[2]!));
        } else {
          start = int.parse(match[1]!);
          if (match[2]!.isNotEmpty) end = min(end, int.parse(match[2]!));
        }
        if (start > end || start >= size) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
          await response.close();
          return;
        }
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$size',
        );
      }
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.headers.contentType = ContentType('audio', 'mpeg');
      response.contentLength = max(0, end - start + 1);
      if (request.method != 'HEAD') {
        await response.addStream(file.openRead(start, end + 1));
      }
      await response.close();
    } catch (_) {
      await response.close();
    }
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
  }
}

class CloudAsr {
  AppSettings settings;
  final Dio client;
  CloudAsr(this.settings, {Dio? client})
    : client =
          client ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 60),
            ),
          );
  Future<String> _cloudflared() async {
    if (settings.cloudflaredPath.isNotEmpty) return settings.cloudflaredPath;
    final bundled = File(
      p.join(
        p.dirname(Platform.resolvedExecutable),
        'tools',
        'cloudflared.exe',
      ),
    );
    if (await bundled.exists()) return bundled.path;
    for (final candidate in [
      r'C:\Program Files\cloudflared\cloudflared.exe',
      r'C:\Program Files (x86)\cloudflared\cloudflared.exe',
    ]) {
      if (await File(candidate).exists()) return candidate;
    }
    return 'cloudflared';
  }

  Future<Transcript> transcribe(
    String audio,
    String apiKey,
    Cancellation cancel, {
    void Function(String)? onStage,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw const ApiToolException('请在设置中填写 DashScope API Key。');
    }
    final server = AudioFileServer(File(audio));
    Process? tunnel;
    StreamSubscription<String>? logs;
    StreamSubscription<String>? outputLogs;
    try {
      cancel.check();
      onStage?.call('建立音频传输通道');
      final port = await server.start();
      try {
        tunnel = await Process.start(await _cloudflared(), [
          'tunnel',
          '--url',
          'http://127.0.0.1:$port',
          '--no-autoupdate',
        ]);
      } on ProcessException {
        throw const ApiToolException('找不到 cloudflared，请在设置中指定路径。');
      }
      cancel.attach(tunnel);
      final address = Completer<String>();
      void read(String line) {
        final url = RegExp(
          r'https://[a-zA-Z0-9-]+\.trycloudflare\.com',
        ).firstMatch(line)?.group(0);
        if (url != null && !address.isCompleted) address.complete(url);
      }

      logs = tunnel.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(read);
      outputLogs = tunnel.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(read);
      cancel.onCancel(() {
        if (!address.isCompleted) address.completeError(TaskCancelled());
      });
      unawaited(
        tunnel.exitCode.then((_) {
          if (!address.isCompleted) {
            address.completeError(const ApiToolException('音频隧道提前退出。'));
          }
        }),
      );
      String publicBase;
      try {
        publicBase = await address.future.timeout(const Duration(seconds: 45));
      } on TimeoutException {
        throw const ApiToolException('音频隧道建立超时，请检查网络。');
      }
      cancel.check();
      return await recognizeUrl(
        '$publicBase${server.accessPath}',
        apiKey,
        cancel,
        onStage: onStage,
      );
    } on DioException catch (e) {
      cancel.check();
      throw ApiToolException(
        '云端识别请求失败${e.response != null ? '（HTTP ${e.response!.statusCode}）' : '，请检查网络'}。',
      );
    } finally {
      await logs?.cancel();
      await outputLogs?.cancel();
      tunnel?.kill();
      if (tunnel != null) {
        await tunnel.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () {
            tunnel!.kill();
            return -1;
          },
        );
      }
      await server.close();
      client.close(force: true);
    }
  }

  Future<Transcript> recognizeUrl(
    String publicUrl,
    String apiKey,
    Cancellation cancel, {
    void Function(String)? onStage,
  }) async {
    final uri = Uri.tryParse(publicUrl);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw const ApiToolException('音频传输地址必须使用 HTTPS。');
    }
    final cancelToken = CancelToken();
    cancel.onCancel(() => cancelToken.cancel());
    cancel.check();
    try {
      onStage?.call('提交云端识别');
      final base = settings.asrBase.replaceAll(RegExp(r'/$'), '');
      final options = Options(
        headers: {
          'Authorization': 'Bearer ${apiKey.trim()}',
          'X-DashScope-Async': 'enable',
        },
      );
      final submission = await client.post(
        '$base/services/audio/asr/transcription',
        cancelToken: cancelToken,
        options: options,
        data: {
          'model': settings.asrModel,
          'input': {
            'file_urls': [publicUrl],
          },
          'parameters': {
            'channel_id': [0],
            if (settings.asrLanguage.isNotEmpty)
              'language_hints': [settings.asrLanguage],
          },
        },
      );
      final response = jsonMap(submission.data);
      final taskId = '${jsonMap(response['output'])['task_id'] ?? ''}';
      if (taskId.isEmpty) {
        throw ApiToolException(
          '转写提交失败：${response['message'] ?? response['code'] ?? '无任务 ID'}',
        );
      }
      final deadline = DateTime.now().add(const Duration(hours: 3));
      while (DateTime.now().isBefore(deadline)) {
        cancel.check();
        onStage?.call('云端识别中');
        final poll = await client.get(
          '$base/tasks/$taskId',
          cancelToken: cancelToken,
          options: Options(
            headers: {'Authorization': 'Bearer ${apiKey.trim()}'},
          ),
        );
        final data = jsonMap(jsonMap(poll.data)['output']);
        final status = data['task_status'];
        if (['FAILED', 'CANCELED', 'UNKNOWN'].contains(status)) {
          throw ApiToolException('转写失败：${data['message'] ?? status}');
        }
        if (status == 'SUCCEEDED') {
          final results = jsonList(data['results']);
          final result = results
              .where(
                (r) =>
                    r['transcription_url'] != null &&
                    r['subtask_status'] != 'FAILED',
              )
              .firstOrNull;
          if (result == null) {
            throw ApiToolException(
              '音频识别失败：${results.firstOrNull?['message'] ?? '没有识别结果'}',
            );
          }
          final resultUrl = Uri.parse('${result['transcription_url']}');
          if (resultUrl.scheme != 'https') {
            throw const ApiToolException('识别结果地址不是 HTTPS。');
          }
          onStage?.call('保存识别结果');
          // Never send the provider credential to the object-storage result URL.
          final transcript = await client.getUri(
            resultUrl,
            cancelToken: cancelToken,
          );
          final value = transcript.data is String
              ? jsonDecode(transcript.data)
              : transcript.data;
          return Transcript.fromAsr(jsonMap(value));
        }
        await cancel.delay(const Duration(seconds: 3));
      }
      throw const ApiToolException('转写任务超过等待时限。');
    } on DioException catch (e) {
      cancel.check();
      throw ApiToolException(
        '云端识别请求失败${e.response != null ? '（HTTP ${e.response!.statusCode}）' : '，请检查网络'}。',
      );
    }
  }
}
