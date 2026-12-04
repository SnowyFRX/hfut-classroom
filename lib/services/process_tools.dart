import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:path/path.dart' as p;
import '../models/course.dart';
import '../models/settings.dart';
import 'platform_support.dart';
import 'tool_process.dart';

class TaskCancelled implements Exception {
  @override
  String toString() => '任务已取消';
}

class Cancellation {
  bool cancelled = false;
  final List<Process> _processes = [];
  final List<void Function()> _callbacks = [];
  void check() {
    if (cancelled) throw TaskCancelled();
  }

  void attach(Process process) {
    _processes.add(process);
    if (cancelled) process.kill();
  }

  void onCancel(void Function() fn) {
    if (cancelled) {
      fn();
    } else {
      _callbacks.add(fn);
    }
  }

  void cancel() {
    cancelled = true;
    for (final process in _processes) {
      process.kill();
    }
    for (final callback in _callbacks) {
      callback();
    }
    _callbacks.clear();
  }

  Future<void> delay(Duration duration) async {
    check();
    final completer = Completer<void>();
    final timer = Timer(duration, () {
      if (!completer.isCompleted) completer.complete();
    });
    void callback() {
      timer.cancel();
      if (!completer.isCompleted) completer.complete();
    }

    onCancel(callback);
    await completer.future;
    _callbacks.remove(callback);
    check();
  }
}

String safeFilename(String value) {
  var name = value
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty) name = '课堂';
  if (RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$',
    caseSensitive: false,
  ).hasMatch(name)) {
    name = '_$name';
  }
  return name.length > 70 ? name.substring(0, 70) : name;
}

class ProcessTools {
  static Future<ToolProcess> Function(String, List<String>)? nativeStart;
  AppSettings settings;
  ProcessTools(this.settings);
  static Future<String> executable(String configured, String fallback) async {
    if (configured != fallback && configured != '$fallback.exe') {
      return configured;
    }
    final bundled = File(
      p.join(
        p.dirname(Platform.resolvedExecutable),
        'tools',
        AppPlatform.toolName(fallback),
      ),
    );
    return await bundled.exists() ? bundled.path : fallback;
  }

  Future<ToolProcess> _start(
    String configured,
    String name,
    List<String> args,
  ) async {
    if (Platform.isAndroid) {
      final start = nativeStart;
      if (start == null) throw const ApiToolException('手机媒体处理尚未初始化。');
      return start(name, args);
    }
    return SystemToolProcess(
      await Process.start(await executable(configured, name), args),
    );
  }

  static int targetBitrate(double seconds, int targetMb) => seconds <= 0
      ? 64
      : (targetMb * 1024 * 1024 * 8 * .94 / seconds / 1000).floor().clamp(
          16,
          128,
        );
  List<String> _input(String source, Map<String, String> headers) => [
    if (headers.isNotEmpty) ...[
      '-headers',
      headers.entries.map((e) => '${e.key}: ${e.value}\r\n').join(),
    ],
    if (source.startsWith('http')) ...['-rw_timeout', '15000000'],
    '-i',
    source,
  ];
  Future<Map<String, dynamic>> probe(
    String source,
    Cancellation cancel, {
    Map<String, String> headers = const {},
  }) async {
    cancel.check();
    ToolProcess process;
    try {
      process = await _start(settings.ffprobePath, 'ffprobe', [
        '-v',
        'error',
        ..._input(source, headers),
        '-show_format',
        '-show_streams',
        '-of',
        'json',
      ]);
    } on ProcessException {
      throw const ApiToolException('找不到 ffprobe，请在设置中指定路径。');
    }
    cancel.onCancel(() => process.kill());
    final stdout = process.stdout.transform(utf8.decoder).join();
    final stderr = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final code = await process.exitCode.timeout(
      const Duration(seconds: 45),
      onTimeout: () {
        process.kill();
        throw const ApiToolException('媒体探测超时，请检查回放地址。');
      },
    );
    final out = await stdout;
    await stderr;
    cancel.check();
    if (code != 0) throw const ApiToolException('无法读取媒体，请检查文件或回放地址是否有效。');
    final data = jsonMap(jsonDecode(out));
    final streams = jsonList(data['streams']);
    final video = streams
        .where((s) => s['codec_type'] == 'video')
        .firstOrNull;
    final audioStream = streams
        .where((s) => s['codec_type'] == 'audio')
        .firstOrNull;
    final format = jsonMap(data['format']);
    return {
      'duration': double.tryParse('${format['duration']}') ?? 0,
      'hasAudio': audioStream != null,
      'hasVideo': video != null,
      'audioCodec': '${audioStream?['codec_name'] ?? ''}'.trim().toLowerCase(),
      'size': int.tryParse('${format['size']}') ?? 0,
      'width': number(video?['width']),
      'height': number(video?['height']),
      'startTime': double.tryParse('${format['start_time']}') ?? 0.0,
    };
  }

  /// Accurate decoding after input seeking; a requested time selects the first
  /// decoded frame at or after it, rather than exporting a nearby keyframe.
  Future<Map<String, dynamic>> frame({
    required String source,
    required String destination,
    required double seconds,
    required Cancellation cancel,
    int maxWidth = 1600,
    Map<String, String> headers = const {},
    Map<String, dynamic>? mediaInfo,
  }) async {
    if (!seconds.isFinite || seconds < 0 || maxWidth < 64 || maxWidth > 7680) {
      throw const ApiToolException('截图时间必须非负，最大宽度必须在 64–7680 之间。');
    }
    final info = mediaInfo ?? await probe(source, cancel, headers: headers);
    final duration = (info['duration'] as num).toDouble();
    if (info['hasVideo'] != true) throw const ApiToolException('媒体没有视频画面。');
    if (duration > 0 && seconds >= duration) {
      throw const ApiToolException('截图时间超出了视频时长。');
    }
    final extension = p.extension(destination).toLowerCase();
    if (!['.png', '.jpg', '.jpeg'].contains(extension)) {
      throw const ApiToolException('截图格式必须为 png 或 jpg。');
    }
    await Directory(p.dirname(destination)).create(recursive: true);
    final partial = '${p.withoutExtension(destination)}.part$extension';
    ToolProcess? process;
    double? actual;
    try {
      cancel.check();
      try {
        process = await _start(settings.ffmpegPath, 'ffmpeg', [
          '-hide_banner',
          '-nostdin',
          '-y',
          '-copyts',
          '-ss',
          seconds.toStringAsFixed(6),
          ..._input(source, headers),
          '-map',
          '0:v:0',
          '-frames:v',
          '1',
          '-an',
          '-vf',
          "scale=w='min($maxWidth,iw)':h=-2,format=${extension == '.png' ? 'rgb24' : 'yuvj420p'},showinfo",
          '-fps_mode',
          'vfr',
          '-threads',
          '1',
          '-update',
          '1',
          if (extension != '.png') ...['-q:v', '2'],
          partial,
        ]);
      } on ProcessException {
        throw const ApiToolException('找不到 ffmpeg，请在设置中指定路径。');
      }
      cancel.onCancel(() => process?.kill());
      final output = process.stdout.drain<void>();
      final errorOutput = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((line) {
            final pts = RegExp(
              r'\bn:\s*0\s+pts:.*?pts_time:([\d.eE+\-]+)',
            ).firstMatch(line);
            if (pts != null) actual = double.tryParse(pts[1]!);
          });
      final errorsDone = errorOutput.asFuture<void>();
      final code = await process.exitCode.timeout(
        const Duration(minutes: 3),
        onTimeout: () {
          process?.kill();
          throw const ApiToolException('截图超时，请先下载录播后重试。');
        },
      );
      await output;
      await errorsDone;
      cancel.check();
      final file = File(partial);
      if (code != 0 || !await file.exists() || await file.length() == 0) {
        throw const ApiToolException(
          '无法截取画面，请确认时间点有效且 ffmpeg 支持 PNG/JPEG 编码和 scale/showinfo 滤镜。',
        );
      }
      await file.rename(destination);
      final startTime = (info['startTime'] as num? ?? 0).toDouble();
      return {
        'path': p.absolute(destination),
        'requestedMs': (seconds * 1000).round(),
        'actualMs': actual == null
            ? null
            : ((actual! - startTime) * 1000).round(),
        'timestampBasis': actual == null ? 'requested' : 'decoded_frame_pts',
        'format': extension == '.png' ? 'png' : 'jpg',
        'maxWidth': maxWidth,
      };
    } finally {
      process?.kill();
      if (await File(partial).exists()) await File(partial).delete();
    }
  }

  static Uri? relayAudioStreamUri(String source, {int? targetMb}) {
    final uri = Uri.tryParse(source.trim());
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty) {
      return null;
    }
    final segments = uri.pathSegments;
    if (segments.length != 3 ||
        segments[0] != 'media' ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(segments[1]) ||
        segments[2] != 'replay.mp4') {
      return null;
    }
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: '/media/${segments[1]}/audio.mp3',
      queryParameters: targetMb == null
          ? null
          : {'targetMb': '${targetMb.clamp(1, 2000)}'},
    );
  }

  Future<bool> _downloadRelayAudioStream({
    required Uri uri,
    required String destination,
    required Cancellation cancel,
    Map<String, String> headers = const {},
    void Function(double)? onProgress,
  }) async {
    cancel.check();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    cancel.onCancel(() => client.close(force: true));
    final partial =
        '${p.withoutExtension(destination)}.part${p.extension(destination)}';
    IOSink? sink;
    try {
      final request = await client.getUrl(uri);
      headers.forEach(request.headers.set);
      final response = await request.close();
      cancel.check();

      if (response.statusCode == HttpStatus.notFound) {
        await response.drain<void>();
        return false;
      }
      if (response.statusCode != HttpStatus.ok) {
        final raw = await utf8.decodeStream(response);
        String msg = '无法从中继下载音频流（HTTP ${response.statusCode}）。';
        try {
          final parsed = jsonDecode(raw);
          if (parsed is Map && parsed['message'] is String) {
            final serverMsg = (parsed['message'] as String).trim();
            if (serverMsg.isNotEmpty) msg = serverMsg;
          }
        } catch (_) {}
        throw ApiToolException(msg);
      }

      final estHeader = int.tryParse(
        response.headers.value('x-estimated-bytes') ?? '',
      );
      final expected = response.contentLength > 0
          ? response.contentLength
          : (estHeader ?? 0);

      await Directory(p.dirname(destination)).create(recursive: true);
      final partFile = File(partial);
      sink = partFile.openWrite();
      var received = 0;

      await for (final chunk in response) {
        cancel.check();
        sink.add(chunk);
        received += chunk.length;
        if (expected > 0) {
          onProgress?.call((received / expected).clamp(0.0, 0.99));
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      cancel.check();

      if (received == 0 || !await partFile.exists()) {
        throw const ApiToolException('中继返回了空音频流。');
      }
      await partFile.rename(destination);
      onProgress?.call(1);
      return true;
    } on TaskCancelled {
      rethrow;
    } on ApiToolException {
      rethrow;
    } catch (e) {
      throw ApiToolException('下载纯音频流失败：$e');
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      client.close(force: true);
      final partFile = File(partial);
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
    }
  }

  Future<String> convert({
    required String source,
    required String destination,
    required bool audio,
    required Cancellation cancel,
    Map<String, String> headers = const {},
    void Function(double)? onProgress,
  }) async {
    cancel.check();
    final isMp3Dest = p.extension(destination).toLowerCase() == '.mp3';
    if (audio && isMp3Dest) {
      final audioUri = relayAudioStreamUri(
        source,
        targetMb: settings.audioTargetMb,
      );
      if (audioUri != null &&
          await _downloadRelayAudioStream(
            uri: audioUri,
            destination: destination,
            cancel: cancel,
            headers: headers,
            onProgress: onProgress,
          )) {
        return destination;
      }
    }
    final info = await probe(source, cancel, headers: headers);
    if (audio && info['hasAudio'] != true) {
      throw const ApiToolException('这个画面没有音轨，请选择老师／PGM等有声音的通道。');
    }
    final duration = (info['duration'] as num).toDouble();
    final bitrate = targetBitrate(duration, settings.audioTargetMb);
    final sourceSize = (info['size'] as num? ?? 0).toInt();
    final canCopyMp3 =
        audio &&
        isMp3Dest &&
        info['hasVideo'] != true &&
        info['audioCodec'] == 'mp3' &&
        sourceSize > 0 &&
        sourceSize <= settings.audioTargetMb * 1024 * 1024;
    await Directory(p.dirname(destination)).create(recursive: true);
    final partial =
        '${p.withoutExtension(destination)}.part${p.extension(destination)}';
    final args = [
      '-hide_banner',
      '-nostdin',
      '-y',
      ..._input(source, headers),
      if (canCopyMp3) ...[
        '-vn',
        '-map',
        '0:a:0',
        '-c:a',
        'copy',
      ] else if (audio) ...[
        '-vn',
        '-map',
        '0:a:0',
        '-ac',
        '1',
        '-ar',
        '44100',
        '-c:a',
        'libmp3lame',
        '-b:a',
        '${bitrate}k',
      ] else ...[
        '-map',
        '0:v?',
        '-map',
        '0:a?',
        '-c',
        'copy',
        '-movflags',
        '+faststart',
      ],
      '-progress',
      'pipe:1',
      '-nostats',
      partial,
    ];
    ToolProcess? process;
    final errors = <String>[];
    try {
      try {
        process = await _start(settings.ffmpegPath, 'ffmpeg', args);
      } on ProcessException {
        throw const ApiToolException('找不到 ffmpeg，请在设置中指定路径。');
      }
      cancel.onCancel(() => process?.kill());
      final output = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((line) {
            if (line.startsWith('out_time_us=') && duration > 0) {
              final microseconds = double.tryParse(line.substring(12)) ?? 0;
              onProgress?.call(min(.99, microseconds / 1000000 / duration));
            }
          });
      final errorStream = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((line) {
            errors.add(
              line.replaceAll(RegExp(r'(https?|rtmp|rtsp)://\S+'), '[媒体地址]'),
            );
            if (errors.length > 12) errors.removeAt(0);
          });
      final code = await process.exitCode;
      await output.cancel();
      await errorStream.cancel();
      cancel.check();
      if (code != 0) {
        throw ApiToolException('媒体处理失败：${errors.take(5).join('\n')}');
      }
      final file = File(partial);
      if (!await file.exists() || await file.length() == 0) {
        throw const ApiToolException('输出文件为空。');
      }
      await file.rename(destination);
      onProgress?.call(1);
      return destination;
    } finally {
      process?.kill();
      final file = File(partial);
      if (await file.exists()) await file.delete();
    }
  }
}

class ApiToolException implements Exception {
  final String message;
  const ApiToolException(this.message);
  @override
  String toString() => message;
}
