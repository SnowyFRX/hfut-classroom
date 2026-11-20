import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../models/course.dart';
import '../services/hfut_api.dart';
import '../services/process_tools.dart';

class RelayMedia {
  final HfutApi api;
  final Set<String> allowedHosts;
  final Directory scratch;
  final _streams = <String, _Stream>{};
  Timer? _sweep;
  bool _closed = false;

  RelayMedia(this.api, this.allowedHosts, this.scratch) {
    _sweep = Timer.periodic(const Duration(seconds: 15), (_) => _prune());
  }

  String? sourceUrl(MediaSource source) {
    final candidates = {source.url, ...source.alternativeUrls}.where((url) {
      final uri = Uri.tryParse(url);
      return uri != null &&
          uri.userInfo.isEmpty &&
          uri.fragment.isEmpty &&
          allowedHosts.contains(uri.host) &&
          ['http', 'https', 'rtmp', 'rtmps'].contains(uri.scheme);
    }).toList();
    // Prefer a direct connection to the authorized school's RTMP source.
    return candidates.where((url) => url.startsWith('rtmp')).firstOrNull ??
        candidates.firstOrNull;
  }

  List<String> input(String url) {
    final headers = api.mediaHeaders(url);
    final isHttp = url.startsWith('http');
    return [
      '-protocol_whitelist',
      'http,https,tcp,tls,rtmp,rtmps,crypto',
      '-rw_timeout',
      '7000000',
      '-analyzeduration',
      '1500000',
      '-probesize',
      '262144',
      if (isHttp && headers.isNotEmpty) ...[
        '-headers',
        headers.entries.map((e) => '${e.key}: ${e.value}\r\n').join(),
      ],
      if (url.startsWith('rtmp')) ...['-rtmp_live', 'live'],
      '-i',
      url,
    ];
  }

  Future<_Stream?> _stream(String id, MediaSource source) async {
    if (_closed) return null;
    final url = sourceUrl(source);
    if (url == null) return null;
    var stream = _streams[id];
    if (stream == null) {
      _prune();
      if (_streams.length >= 4) return null;
      stream = _Stream(
        Directory(
          p.join(scratch.path, '$id-${DateTime.now().microsecondsSinceEpoch}'),
        ),
      );
      _streams[id] = stream;
    }
    stream.lastUse = DateTime.now();
    final manifest = File(p.join(stream.directory.path, 'index.m3u8'));
    final active = stream.process;
    if (active != null) {
      final modified = (await manifest.stat()).modified;
      final lastData = modified.isAfter(stream.started)
          ? modified
          : stream.started;
      if (DateTime.now().difference(lastData) > const Duration(seconds: 18)) {
        active.kill();
      }
    } else if (stream.starting == null &&
        DateTime.now().difference(stream.started) >
            const Duration(seconds: 3)) {
      final current = stream;
      stream.starting = _start(
        current,
        url,
      ).whenComplete(() => current.starting = null);
    }
    await stream.starting;
    return stream;
  }

  Future<void> _start(_Stream stream, String url) async {
    stream.started = DateTime.now();
    if (await stream.directory.exists()) {
      await stream.directory.delete(recursive: true);
    }
    await stream.directory.create(recursive: true);
    final executable = await ProcessTools.executable(
      api.settings.ffmpegPath,
      'ffmpeg',
    );
    if (_closed || stream.closed) return;
    final process = await Process.start(executable, [
      '-nostdin',
      '-loglevel',
      'error',
      ...input(url),
      '-map',
      '0:v:0',
      '-map',
      '0:a:0?',
      '-c:v',
      'copy',
      '-c:a',
      'aac',
      '-f',
      'hls',
      '-hls_time',
      '2',
      '-hls_list_size',
      '6',
      '-hls_flags',
      'delete_segments+omit_endlist+temp_file+discont_start',
      '-hls_start_number_source',
      'epoch',
      '-hls_segment_filename',
      p.join(stream.directory.path, 'part%d.ts'),
      p.join(stream.directory.path, 'index.m3u8'),
    ]);
    stream.process = process;
    if (_closed || stream.closed) process.kill();
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    unawaited(
      process.exitCode.then((_) {
        if (stream.process == process) stream.process = null;
      }),
    );
  }

  Future<File?> asset(String id, MediaSource source, String name) async {
    if (name != 'index.m3u8' && !RegExp(r'^part\d+\.ts$').hasMatch(name)) {
      return null;
    }
    final stream = await _stream(id, source);
    if (stream == null) return null;
    final file = File(p.join(stream.directory.path, name));
    if (name == 'index.m3u8') {
      for (var i = 0; i < 25 && !await file.exists() && !_closed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    return await file.exists() ? file : null;
  }

  Future<void> frame(String url, File file, Cancellation cancel) async {
    cancel.check();
    final executable = await ProcessTools.executable(
      api.settings.ffmpegPath,
      'ffmpeg',
    );
    final process = await Process.start(executable, [
      '-nostdin',
      '-loglevel',
      'error',
      '-y',
      ...input(url),
      '-map',
      '0:v:0',
      '-an',
      '-frames:v',
      '1',
      '-threads',
      '1',
      file.path,
    ]);
    cancel.attach(process);
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    final code = await process.exitCode.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    cancel.check();
    if (code != 0 || !await file.exists()) throw StateError('暂未收到 PPT 帧');
  }

  void _prune() {
    final now = DateTime.now();
    for (final entry in List.of(_streams.entries)) {
      if (now.difference(entry.value.lastUse) < const Duration(minutes: 1)) {
        continue;
      }
      _streams.remove(entry.key);
      unawaited(_release(entry.value));
    }
  }

  Future<void> _release(_Stream stream) async {
    stream.closed = true;
    try {
      await stream.starting;
      final process = stream.process;
      if (process != null) {
        process.kill();
        await process.exitCode.timeout(const Duration(seconds: 4));
      }
      if (await stream.directory.exists()) {
        await stream.directory.delete(recursive: true);
      }
    } catch (_) {
      stream.process?.kill(ProcessSignal.sigkill);
    }
  }

  Future<void> close() async {
    _closed = true;
    _sweep?.cancel();
    await Future.wait(_streams.values.map(_release).toList());
    _streams.clear();
  }
}

class _Stream {
  final Directory directory;
  DateTime started = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime lastUse = DateTime.now();
  Future<void>? starting;
  Process? process;
  bool closed = false;
  _Stream(this.directory);
}

Future<void> serveRelayFile(
  HttpRequest request,
  File file,
  ContentType type,
) async {
  final response = request.response;
  final size = await file.length();
  final range = request.headers.value(HttpHeaders.rangeHeader);
  var start = 0, end = size - 1;
  if (range != null) {
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
    final first = int.tryParse(match?.group(1) ?? '');
    final last = int.tryParse(match?.group(2) ?? '');
    if (first == null && last != null) start = math.max(0, size - last);
    if (first != null) {
      start = first;
      if (last != null) end = math.min(last, end);
    }
    if ((first == null && last == null) || start > end || start >= size) {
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
  response.headers.contentType = type;
  response.contentLength = size == 0 ? 0 : end - start + 1;
  if (request.method == 'GET' && size > 0) {
    await response.addStream(file.openRead(start, end + 1));
  }
  await response.close();
}
