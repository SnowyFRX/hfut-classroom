import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import '../models/course.dart';
import '../models/settings.dart';
import 'process_tools.dart';
import 'platform_support.dart';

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
        AppPlatform.toolName('cloudflared'),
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
    Future<void> Function()? onSubmitting,
    Future<void> Function(String)? onSubmitted,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw const ApiToolException('请在设置中填写 DashScope API Key。');
    }
    if (Platform.isAndroid ||
        (Platform.isLinux && settings.cloudflaredPath.isEmpty)) {
      return transcribeUploaded(
        audio,
        apiKey,
        cancel,
        onStage: onStage,
        onSubmitting: onSubmitting,
        onSubmitted: onSubmitted,
      );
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
        onSubmitting: onSubmitting,
        onSubmitted: onSubmitted,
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
    Future<void> Function()? onSubmitting,
    Future<void> Function(String)? onSubmitted,
  }) async {
    final uri = Uri.tryParse(publicUrl);
    if (uri == null ||
        !['https', 'oss'].contains(uri.scheme) ||
        uri.host.isEmpty) {
      throw const ApiToolException('音频传输地址必须使用 HTTPS 或临时 OSS 地址。');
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
          if (uri.scheme == 'oss') 'X-DashScope-OssResourceResolve': 'enable',
        },
      );
      await onSubmitting?.call();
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
      await onSubmitted?.call(taskId);
      return await resume(taskId, apiKey, cancel, onStage: onStage);
    } on DioException catch (e) {
      cancel.check();
      throw ApiToolException(
        '云端识别请求失败${e.response != null ? '（HTTP ${e.response!.statusCode}）' : '，请检查网络'}。',
      );
    }
  }

  /// Official temporary upload flow; Android cannot run a cloudflared process.
  /// https://help.aliyun.com/zh/model-studio/get-temporary-file-url
  Future<Transcript> transcribeUploaded(
    String audio,
    String apiKey,
    Cancellation cancel, {
    void Function(String)? onStage,
    Future<void> Function()? onSubmitting,
    Future<void> Function(String)? onSubmitted,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw const ApiToolException('请先填写 DashScope API Key。');
    }
    final token = CancelToken();
    cancel.onCancel(() => token.cancel());
    cancel.check();
    final file = File(audio);
    final bytes = await file.length();
    final base = settings.asrBase.replaceAll(RegExp(r'/$'), '');
    try {
      onStage?.call('获取临时上传凭证');
      final response = await client.get(
        '$base/uploads',
        queryParameters: {'action': 'getPolicy', 'model': settings.asrModel},
        options: Options(headers: {'Authorization': 'Bearer ${apiKey.trim()}'}),
        cancelToken: token,
      );
      final policy = jsonMap(jsonMap(response.data)['data']);
      final host = Uri.tryParse('${policy['upload_host'] ?? ''}');
      final directory = '${policy['upload_dir'] ?? ''}';
      if (host == null ||
          host.scheme != 'https' ||
          host.host.isEmpty ||
          directory.isEmpty ||
          policy['signature'] == null ||
          policy['policy'] == null) {
        throw const ApiToolException('未能获取有效的临时上传凭证。');
      }
      final maxMb = double.tryParse('${policy['max_file_size_mb']}') ?? 1024;
      if (bytes > min(maxMb, 1024) * 1024 * 1024) {
        throw const ApiToolException('音频超过上传限制，请在设置中降低音频目标大小。');
      }
      cancel.check();
      final objectKey =
          '$directory/${DateTime.now().microsecondsSinceEpoch}-${p.basename(audio)}';
      final form = FormData.fromMap({
        'OSSAccessKeyId': policy['oss_access_key_id'],
        'Signature': policy['signature'],
        'policy': policy['policy'],
        'x-oss-object-acl': policy['x_oss_object_acl'] ?? 'private',
        'x-oss-forbid-overwrite': policy['x_oss_forbid_overwrite'] ?? 'true',
        'key': objectKey,
        'success_action_status': '200',
        'file': await MultipartFile.fromFile(audio),
      });
      onStage?.call('上传课堂音频');
      // Only the signed upload form goes to OSS, never the ASR API key.
      await client.postUri(
        host,
        data: form,
        cancelToken: token,
        options: Options(
          responseType: ResponseType.plain,
          sendTimeout: const Duration(minutes: 30),
        ),
        onSendProgress: (sent, total) {
          if (total > 0) {
            onStage?.call('上传课堂音频 ${(sent / total * 100).floor()}%');
          }
        },
      );
      cancel.check();
      return await recognizeUrl(
        'oss://$objectKey',
        apiKey,
        cancel,
        onStage: onStage,
        onSubmitting: onSubmitting,
        onSubmitted: onSubmitted,
      );
    } on DioException {
      cancel.check();
      throw const ApiToolException('音频上传失败，请检查网络和识别模型的上传权限。');
    }
  }

  /// Poll an already submitted task without creating a second billable request.
  Future<Transcript> resume(
    String taskId,
    String apiKey,
    Cancellation cancel, {
    void Function(String)? onStage,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(taskId)) {
      throw const ApiToolException('无效云端任务 ID。');
    }
    final base = settings.asrBase.replaceAll(RegExp(r'/$'), '');
    final cancelToken = CancelToken();
    cancel.onCancel(() => cancelToken.cancel());
    try {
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
