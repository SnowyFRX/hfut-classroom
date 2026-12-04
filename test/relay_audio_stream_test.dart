import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/relay/server.dart';
import 'package:hfut_live/services/hfut_api.dart';
import 'package:hfut_live/services/process_tools.dart';
import 'package:path/path.dart' as p;

class _StubReplayHfutApi extends HfutApi {
  final String sourceBaseUrl;
  _StubReplayHfutApi(this.sourceBaseUrl) : super(AppSettings());

  @override
  bool get authenticated => true;

  @override
  Future<List<Course>> courses({void Function(int, int)? onProgress}) async => [
    Course({
      'id': 'course-1',
      'name': '高数测试-张老师',
      'courseName': '高等数学',
      'teacherName': '张老师',
      'status': 3,
    }),
  ];

  @override
  Future<CourseDetail> detail(Course course, {String? accessCode}) async =>
      CourseDetail(
        course: course,
        streams: const [],
        recordings: [
          MediaSource(
            id: 'rec-audio',
            name: '教师画面(含音轨)',
            url: '$sourceBaseUrl/with_audio.mp4',
          ),
          MediaSource(
            id: 'rec-silent',
            name: 'PPT画面(无音轨)',
            url: '$sourceBaseUrl/video_only.mp4',
          ),
        ],
        raw: const {},
      );
}

Future<void> _serveRangeFile(HttpRequest request, File file) async {
  final size = await file.length();
  final response = request.response;
  var start = 0;
  var end = size - 1;
  final range = request.headers.value(HttpHeaders.rangeHeader);
  if (range != null) {
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
    if (match != null && (match[1]!.isNotEmpty || match[2]!.isNotEmpty)) {
      if (match[1]!.isEmpty) {
        final tail = int.parse(match[2]!);
        start = tail >= size ? 0 : size - tail;
      } else {
        start = int.parse(match[1]!);
        if (match[2]!.isNotEmpty) {
          final parsedEnd = int.parse(match[2]!);
          if (parsedEnd < end) end = parsedEnd;
        }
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
  }
  response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
  response.headers.contentType = ContentType('video', 'mp4');
  response.contentLength = end - start + 1;
  if (request.method != 'HEAD') {
    await response.addStream(file.openRead(start, end + 1));
  }
  await response.close();
}

Future<void> _genFixtureVideo(List<String> args) async {
  final exe = await ProcessTools.executable('ffmpeg', 'ffmpeg');
  final res = await Process.run(exe, ['-hide_banner', '-loglevel', 'error', '-y', ...args]);
  if (res.exitCode != 0) {
    throw StateError('生成测试媒体失败：${res.stderr}');
  }
}

void main() {
  group('ProcessTools.relayAudioStreamUri 地址重写', () {
    test('仅识别中继回放地址 /media/<32hex>/replay.mp4 并附加 targetMb', () {
      const id = '0123456789abcdef0123456789abcdef';
      final converted = ProcessTools.relayAudioStreamUri(
        'https://livekit.acgzjd.cn/media/$id/replay.mp4',
        targetMb: 80,
      );
      expect(
        converted?.toString(),
        'https://livekit.acgzjd.cn/media/$id/audio.mp3?targetMb=80',
      );

      final loopback = ProcessTools.relayAudioStreamUri(
        'http://127.0.0.1:18766/media/$id/replay.mp4',
        targetMb: 50,
      );
      expect(
        loopback?.toString(),
        'http://127.0.0.1:18766/media/$id/audio.mp3?targetMb=50',
      );

      // 非 replay.mp4 / 直播流 / 非 32hex / 直连校内地址 / 本地文件一律不重写
      expect(
        ProcessTools.relayAudioStreamUri(
          'https://livekit.acgzjd.cn/media/$id/index.m3u8',
        ),
        isNull,
      );
      expect(
        ProcessTools.relayAudioStreamUri(
          'http://172.31.241.28/media/$id/replay.mp4',
        ),
        isNotNull, // 若路径正好吻合也会请求，若非中继遇404则自动回退
      );
      expect(
        ProcessTools.relayAudioStreamUri('http://172.31.241.28/vod/lesson.mp4'),
        isNull,
      );
      expect(
        ProcessTools.relayAudioStreamUri('/media/not-hex/replay.mp4'),
        isNull,
      );
      expect(
        ProcessTools.relayAudioStreamUri(r'C:\videos\lesson.mp4'),
        isNull,
      );
    });
  });

  group('中继纯音频流 /media/<id>/audio.mp3 与客户端自动优化', () {
    late Directory tempDir;
    late File videoWithAudio;
    late File videoSilent;
    late HttpServer upstreamServer;
    late RelayServer relayServer;
    late Dio relayClient;
    late String relayBase;
    late String replayUrlWithAudio;
    late String replayUrlVideoOnly;

    setUpAll(() async {
      tempDir = await Directory.systemTemp.createTemp('hfut_audio_stream_');
      videoWithAudio = File(p.join(tempDir.path, 'with_audio.mp4'));
      videoSilent = File(p.join(tempDir.path, 'video_only.mp4'));

      await _genFixtureVideo([
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=960x540:rate=15:duration=4',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:duration=4',
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        '-crf',
        '20',
        '-c:a',
        'aac',
        '-b:a',
        '96k',
        videoWithAudio.path,
      ]);

      await _genFixtureVideo([
        '-f',
        'lavfi',
        '-i',
        'color=c=black:s=320x240:rate=10:duration=2',
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        videoSilent.path,
      ]);

      upstreamServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstreamServer.listen((req) async {
        final name = req.uri.path;
        if (name == '/with_audio.mp4') {
          await _serveRangeFile(req, videoWithAudio);
        } else if (name == '/video_only.mp4') {
          await _serveRangeFile(req, videoSilent);
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final storeDir = Directory(p.join(tempDir.path, 'relay_store'));
      final api = _StubReplayHfutApi(
        'http://127.0.0.1:${upstreamServer.port}',
      );
      relayServer = RelayServer(
        api: api,
        store: AgentStore(storeDir.path),
        origin: Uri.parse('https://relay.example.org'),
        ownerKey: '0123456789abcdef0123456789abcdef',
        accessKey: 'gw-audio-secret',
        mediaHosts: const {'127.0.0.1'},
        agentEnvironment: const {},
      );
      final relayPort = await relayServer.start(port: 0);
      relayBase = 'http://127.0.0.1:$relayPort';
      final token = await relayServer.issueLocalDeviceToken();

      relayClient = Dio(
        BaseOptions(
          baseUrl: relayBase,
          headers: {
            'X-Relay-Access-Key': 'gw-audio-secret',
            'Authorization': 'Bearer $token',
          },
          validateStatus: (_) => true,
        ),
      );

      final detailResp = await relayClient.post<Map<String, dynamic>>(
        '/api/c/live/detail',
        data: {'id': 'course-1'},
      );
      expect(detailResp.statusCode, 200);
      final files = (detailResp.data!['data'] as Map)['fileList'] as List;
      replayUrlWithAudio =
          '$relayBase${(files[0] as Map)['playUrl'] as String}';
      replayUrlVideoOnly =
          '$relayBase${(files[1] as Map)['playUrl'] as String}';
    });

    tearDownAll(() async {
      relayClient.close(force: true);
      await relayServer.close();
      await upstreamServer.close(force: true);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('中继 /audio.mp3 支持 Access-Key 鉴权与 HEAD 响应头', () async {
      final audioUri = ProcessTools.relayAudioStreamUri(
        replayUrlWithAudio,
        targetMb: 50,
      )!;

      final denied = await Dio(
        BaseOptions(validateStatus: (_) => true),
      ).headUri(audioUri);
      expect(denied.statusCode, 403);

      final head = await relayClient.headUri(audioUri);
      expect(head.statusCode, 200);
      expect(head.headers.value('content-type'), contains('audio/mpeg'));
      expect(head.headers.value('x-accel-buffering'), 'no');
      expect(
        double.tryParse(head.headers.value('x-audio-duration') ?? ''),
        greaterThan(3.0),
      );
      expect(
        int.tryParse(head.headers.value('x-estimated-bytes') ?? ''),
        greaterThan(0),
      );
    });

    test('中继模式提取音频自动走 /audio.mp3 纯音频流，体积显著减小并支持本地无损拷贝', () async {
      final outMp3 = p.join(tempDir.path, 'streamed_out.mp3');
      final progresses = <double>[];
      final tools = ProcessTools(AppSettings(audioTargetMb: 50));

      final resultPath = await tools.convert(
        source: replayUrlWithAudio,
        destination: outMp3,
        audio: true,
        cancel: Cancellation(),
        headers: const {'X-Relay-Access-Key': 'gw-audio-secret'},
        onProgress: progresses.add,
      );
      expect(resultPath, outMp3);
      expect(progresses, isNotEmpty);
      expect(progresses.last, 1.0);

      final mp4Size = await videoWithAudio.length();
      final mp3Size = await File(outMp3).length();
      expect(mp3Size, greaterThan(1000));
      expect(mp3Size, lessThan(mp4Size ~/ 2));

      final probed = await tools.probe(outMp3, Cancellation());
      expect(probed['hasAudio'], isTrue);
      expect(probed['hasVideo'], isFalse);
      expect(probed['audioCodec'], 'mp3');
      expect((probed['duration'] as num).toDouble(), greaterThan(3.0));

      // 验证纯 MP3 输入走本地无损 -c:a copy 路径同样正常输出
      final copiedMp3 = p.join(tempDir.path, 'copied_out.mp3');
      await tools.convert(
        source: outMp3,
        destination: copiedMp3,
        audio: true,
        cancel: Cancellation(),
      );
      expect(await File(copiedMp3).length(), greaterThan(1000));
    });

    test('无音轨录像请求 /audio.mp3 返回 422 且客户端不回退下载整视频', () async {
      final outMp3 = p.join(tempDir.path, 'silent_fail.mp3');
      final tools = ProcessTools(AppSettings(audioTargetMb: 50));

      await expectLater(
        () => tools.convert(
          source: replayUrlVideoOnly,
          destination: outMp3,
          audio: true,
          cancel: Cancellation(),
          headers: const {'X-Relay-Access-Key': 'gw-audio-secret'},
        ),
        throwsA(
          isA<ApiToolException>().having(
            (e) => e.message,
            'message',
            contains('没有音轨'),
          ),
        ),
      );
      expect(await File(outMp3).exists(), isFalse);
    });

    test('对接旧版中继遇到 404 时无缝回退到 /replay.mp4', () async {
      final legacyPaths = <String>[];
      final legacyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => legacyServer.close(force: true));
      legacyServer.listen((req) async {
        legacyPaths.add(req.uri.path);
        if (req.uri.path.endsWith('/audio.mp3')) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/replay.mp4')) {
          await _serveRangeFile(req, videoWithAudio);
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      const fakeId = 'abcdefabcdefabcdefabcdefabcdefab';
      final fallbackMp3 = p.join(tempDir.path, 'legacy_fallback.mp3');
      final tools = ProcessTools(AppSettings(audioTargetMb: 50));

      await tools.convert(
        source: 'http://127.0.0.1:${legacyServer.port}/media/$fakeId/replay.mp4',
        destination: fallbackMp3,
        audio: true,
        cancel: Cancellation(),
      );

      expect(legacyPaths.first, '/media/$fakeId/audio.mp3');
      expect(legacyPaths, contains('/media/$fakeId/replay.mp4'));
      expect(await File(fallbackMp3).length(), greaterThan(1000));
    });
  });
}
