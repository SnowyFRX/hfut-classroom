import 'dart:convert';
import 'dart:io';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/process_tools.dart';

Future<void> main(List<String> args) async {
  if (args.length != 3) {
    throw ArgumentError(
      'verify-compact-media.dart <tools-dir> <fixture-ffmpeg> <output-dir>',
    );
  }
  final toolsDirectory = Directory(args[0]).absolute.path;
  final baseline = File(args[1]).absolute.path;
  final output = Directory(args[2]).absolute;
  await output.create(recursive: true);
  final tools = ProcessTools(
    AppSettings(
      ffmpegPath: '$toolsDirectory/ffmpeg.exe',
      ffprobePath: '$toolsDirectory/ffprobe.exe',
    ),
  );
  Future<void> fixture(List<String> command) async {
    final result = await Process.run(baseline, [
      '-v',
      'error',
      '-nostdin',
      '-y',
      ...command,
    ]);
    if (result.exitCode != 0) {
      throw StateError('Fixture generation failed: ${result.stderr}');
    }
  }

  void check(bool value, String message) {
    if (!value) throw StateError(message);
  }

  final video = '${output.path}/课堂 视频.mp4';
  await fixture([
    '-f',
    'lavfi',
    '-i',
    'testsrc2=size=320x180:rate=24',
    '-f',
    'lavfi',
    '-i',
    'sine=frequency=440:sample_rate=48000',
    '-t',
    '3',
    '-c:v',
    'libx264',
    '-preset',
    'ultrafast',
    '-g',
    '24',
    '-c:a',
    'aac',
    '-movflags',
    '+faststart',
    video,
  ]);
  final results = <String>[];
  Future<void> convertAudio(
    String source,
    String name, {
    Map<String, String> headers = const {},
  }) async {
    final info = await tools.probe(source, Cancellation(), headers: headers);
    check(info['hasAudio'] == true, '$name audio not detected');
    final exported = await tools.convert(
      source: source,
      destination: '${output.path}/$name.mp3',
      audio: true,
      cancel: Cancellation(),
      headers: headers,
    );
    final result = await tools.probe(exported, Cancellation());
    check(
      result['hasAudio'] == true && (result['duration'] as double) >= 2.9,
      '$name export invalid',
    );
    results.add(name);
  }

  await convertAudio(video, '本地 AAC 视频');
  for (final (codec, extension) in [
    ('pcm_s16le', 'wav'),
    ('flac', 'flac'),
    ('libopus', 'opus'),
    ('libvorbis', 'ogg'),
    ('libmp3lame', 'mp3'),
  ]) {
    final source = '${output.path}/input.$extension';
    await fixture([
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=550',
      '-t',
      '3',
      '-c:a',
      codec,
      source,
    ]);
    await convertAudio(source, codec);
  }
  final silence = '${output.path}/no-audio.mp4';
  await fixture(['-i', video, '-an', '-c:v', 'copy', silence]);
  check(
    (await tools.probe(silence, Cancellation()))['hasAudio'] == false,
    'Silent video detection failed',
  );
  results.add('无音轨检测');
  final copy = await tools.convert(
    source: video,
    destination: '${output.path}/原码导出.mp4',
    audio: false,
    cancel: Cancellation(),
  );
  final hashes = <String>[];
  for (final source in [video, copy]) {
    final result = await Process.run(baseline, [
      '-v',
      'error',
      '-i',
      source,
      '-map',
      '0:v:0',
      '-c',
      'copy',
      '-f',
      'hash',
      '-hash',
      'sha256',
      '-',
    ]);
    check(result.exitCode == 0, 'Cannot hash video stream');
    hashes.add('${result.stdout}'.trim());
  }
  check(hashes[0] == hashes[1], 'Video stream changed during MP4 export');
  results.add('MP4 原码视频哈希一致');
  await fixture([
    '-i',
    video,
    '-c',
    'copy',
    '-hls_time',
    '1',
    '-hls_list_size',
    '0',
    '-hls_segment_filename',
    '${output.path}/segment_%03d.ts',
    '${output.path}/index.m3u8',
  ]);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  var requests = 0;
  server.listen((request) async {
    if (request.headers.value('X-Test-Media') != 'compact-test') {
      request.response.statusCode = 403;
      await request.response.close();
      return;
    }
    requests++;
    final name = request.uri.pathSegments.last;
    final file = name == 'video.mp4'
        ? File(video)
        : File('${output.path}/$name');
    if (!await file.exists()) {
      request.response.statusCode = 404;
      await request.response.close();
      return;
    }
    final length = await file.length();
    final range = RegExp(
      r'^bytes=(\d+)-(\d*)$',
    ).firstMatch(request.headers.value('range') ?? '');
    final start = range == null ? 0 : int.parse(range[1]!);
    final end = range == null || range[2]!.isEmpty
        ? length - 1
        : int.parse(range[2]!).clamp(0, length - 1);
    if (range != null) {
      request.response.statusCode = 206;
      request.response.headers.set(
        'Content-Range',
        'bytes $start-$end/$length',
      );
    }
    request.response.contentLength = end - start + 1;
    await request.response.addStream(file.openRead(start, end + 1));
    await request.response.close();
  });
  try {
    const headers = {'X-Test-Media': 'compact-test'};
    await convertAudio(
      'http://127.0.0.1:${server.port}/video.mp4',
      'HTTP 认证与 Range',
      headers: headers,
    );
    await convertAudio(
      'http://127.0.0.1:${server.port}/index.m3u8',
      'HLS 认证分片',
      headers: headers,
    );
    check(requests >= 4, 'Authenticated HTTP test did not run');
  } finally {
    await server.close(force: true);
  }
  final protocols = await Process.run('$toolsDirectory/ffmpeg.exe', [
    '-protocols',
  ]);
  check(
    '${protocols.stdout}'.contains('https') &&
        '${protocols.stdout}'.contains('rtmp'),
    'Missing network protocols',
  );
  results.add('HTTPS 与 RTMP 协议已编入');
  await File(
    '${output.path}/results.json',
  ).writeAsString(const JsonEncoder.withIndent('  ').convert(results));
  stdout.writeln('Compact media verified: ${results.length} checks passed');
  for (final result in results) {
    stdout.writeln('  $result');
  }
}
