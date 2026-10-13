import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:path/path.dart' as p;
import '../models/course.dart';
import '../models/settings.dart';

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
  AppSettings settings;
  ProcessTools(this.settings);
  static Future<String> executable(String configured, String fallback) async {
    if (configured != fallback && configured != '$fallback.exe') {
      return configured;
    }
    final bundled = File(
      p.join(p.dirname(Platform.resolvedExecutable), 'tools', '$fallback.exe'),
    );
    return await bundled.exists() ? bundled.path : configured;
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
    Process process;
    try {
      process = await Process.start(
        await executable(settings.ffprobePath, 'ffprobe'),
        [
          '-v',
          'error',
          ..._input(source, headers),
          '-show_format',
          '-show_streams',
          '-of',
          'json',
        ],
      );
    } on ProcessException {
      throw const ApiToolException('找不到 ffprobe，请在设置中指定路径。');
    }
    cancel.attach(process);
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
    return {
      'duration':
          double.tryParse('${jsonMap(data['format'])['duration']}') ?? 0,
      'hasAudio': jsonList(
        data['streams'],
      ).any((s) => s['codec_type'] == 'audio'),
    };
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
    final info = await probe(source, cancel, headers: headers);
    if (audio && info['hasAudio'] != true) {
      throw const ApiToolException('这个画面没有音轨，请选择老师／PGM等有声音的通道。');
    }
    final duration = (info['duration'] as num).toDouble();
    final bitrate = targetBitrate(duration, settings.audioTargetMb);
    await Directory(p.dirname(destination)).create(recursive: true);
    final partial =
        '${p.withoutExtension(destination)}.part${p.extension(destination)}';
    final args = [
      '-hide_banner',
      '-nostdin',
      '-y',
      ..._input(source, headers),
      if (audio) ...[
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
    Process? process;
    final errors = <String>[];
    try {
      try {
        process = await Process.start(
          await executable(settings.ffmpegPath, 'ffmpeg'),
          args,
        );
      } on ProcessException {
        throw const ApiToolException('找不到 ffmpeg，请在设置中指定路径。');
      }
      cancel.attach(process);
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
