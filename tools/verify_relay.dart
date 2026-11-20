import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/relay/media.dart';
import 'package:hfut_live/relay/server.dart';
import 'package:hfut_live/services/hfut_api.dart';

class FixtureApi extends HfutApi {
  final String url;
  final String liveUrl;
  FixtureApi(this.url, this.liveUrl) : super(AppSettings());
  final course = Course({'id': 'fixture-lesson', 'name': '测试课堂', 'status': 2});
  @override
  bool get authenticated => true;
  @override
  Future<List<Course>> courses({void Function(int, int)? onProgress}) async => [
    course,
  ];
  @override
  Future<CourseDetail> detail(Course course, {String? accessCode}) async =>
      CourseDetail(
        course: course,
        streams: [
          MediaSource(id: 'ppt', name: 'PPT', url: liveUrl, live: true),
        ],
        recordings: [MediaSource(id: 'teacher', name: '老师', url: url)],
        raw: const {},
      );
}

void check(bool ok, String message) {
  if (!ok) throw StateError(message);
}

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.length > 2) {
    throw ArgumentError('verify_relay.dart <fixture.mp4> [local-rtmp-url]');
  }
  final fixture = File(args.first).absolute;
  check(await fixture.exists(), 'Fixture missing');
  final root = await Directory.systemTemp.createTemp(
    'hfut-relay-verification-',
  );
  final school = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  school.listen(
    (req) => serveRelayFile(req, fixture, ContentType('video', 'mp4')),
  );
  const key = 'fixture-owner-key-000000000000000000000000000000';
  final origin = Uri.parse('https://classroom.example.test');
  RelayServer makeRelay() => RelayServer(
    api: FixtureApi(
      'http://127.0.0.1:${school.port}/fixture.mp4',
      args.length == 2
          ? args.last
          : 'http://127.0.0.1:${school.port}/fixture.mp4',
    ),
    store: AgentStore(root.path),
    origin: origin,
    ownerKey: key,
    mediaHosts: {'127.0.0.1'},
  );
  var server = makeRelay();
  final dio = Dio(BaseOptions(validateStatus: (_) => true));
  Future<Response<dynamic>> request(
    String path, {
    String method = 'GET',
    Object? data,
    String? token,
    ResponseType? type,
  }) => dio.request<dynamic>(
    path,
    data: data,
    options: Options(
      method: method,
      responseType: type,
      headers: {if (token != null) 'Authorization': 'Bearer $token'},
    ),
  );
  Map<String, dynamic> dataOf(Response<dynamic> r) =>
      jsonMap(jsonMap(r.data)['data']);

  try {
    var port = await server.start(port: 0);
    dio.options.baseUrl = 'http://127.0.0.1:$port';
    Future<String> pair() async {
      final pending = dataOf(await request('/v1/pair', method: 'POST'));
      final path = Uri.parse(pending['approvalUrl'] as String).path;
      final id = pending['id'] as String, verifier = pending['verifier'];
      final claim = '/v1/pair/$id';
      check((await request(path)).statusCode == 200, 'Approval page');
      check(
        (await request(
              claim,
              method: 'POST',
              data: {'verifier': 'invalid'},
            )).statusCode ==
            403,
        'Verifier check',
      );
      check(
        dataOf(
              await request(
                claim,
                method: 'POST',
                data: {'verifier': verifier},
              ),
            )['pending'] ==
            true,
        'Must approve',
      );
      final approval = await dio.post(
        path,
        data: 'key=$key',
        options: Options(contentType: 'application/x-www-form-urlencoded'),
      );
      check(approval.statusCode == 200, 'Approval failed');
      final token =
          dataOf(
                await request(
                  claim,
                  method: 'POST',
                  data: {'verifier': verifier},
                ),
              )['token']
              as String;
      check(
        (await request(
              claim,
              method: 'POST',
              data: {'verifier': verifier},
            )).statusCode ==
            404,
        'Single use pairing',
      );
      return token;
    }

    check(
      (await request('/api/c/live/list', method: 'POST')).statusCode == 401,
      'Anonymous access',
    );
    final token = await pair(), other = await pair();
    check(
      (await request(
            '/api/unlisted',
            method: 'POST',
            token: token,
          )).statusCode ==
          404,
      'Open proxy',
    );
    check(
      (await request(
            '/api/c/live/detail',
            method: 'POST',
            token: token,
            data: {'id': 'unknown'},
          )).statusCode ==
          404,
      'Unlisted lesson',
    );
    final courses = dataOf(
      await request('/api/c/live/list', method: 'POST', token: token),
    );
    check(
      jsonList(courses['list']).single['id'] == 'fixture-lesson',
      'Course list',
    );
    final detail = dataOf(
      await request(
        '/api/c/live/detail',
        method: 'POST',
        token: token,
        data: {'id': 'fixture-lesson'},
      ),
    );
    final hls = jsonList(detail['itemList']).single['playUrl'] as String;
    final replay = jsonList(detail['fileList']).single['playUrl'] as String;
    check(!jsonEncode(detail).contains('127.0.0.1'), 'Leaked source URL');
    final hlsDeadline = Stopwatch()..start();
    var playlist = await request(hls, type: ResponseType.plain);
    while (playlist.statusCode == 503 &&
        hlsDeadline.elapsed < const Duration(seconds: 28)) {
      await Future<void>.delayed(const Duration(seconds: 1));
      playlist = await request(hls, type: ResponseType.plain);
    }
    check(
      playlist.statusCode == 200 &&
          (playlist.data as String).contains('#EXTM3U'),
      'Real FFmpeg HLS playlist',
    );
    final segment = (playlist.data as String)
        .split('\n')
        .firstWhere((line) => line.trim().endsWith('.ts'))
        .trim();
    check(
      (await request(
            Uri.parse(hls).resolve(segment).path,
            type: ResponseType.bytes,
          )).statusCode ==
          200,
      'HLS segment',
    );
    final range = await dio.get(
      replay,
      options: Options(
        responseType: ResponseType.bytes,
        headers: {'Range': 'bytes=5-19'},
      ),
    );
    check(
      range.statusCode == 206 && (range.data as List).length == 15,
      'Replay range',
    );
    final spec = {
      'kind': 'video',
      'requestId': 'fixture-download',
      'courseId': 'fixture-lesson',
      'sourceId': 'teacher',
    };
    final job = dataOf(
      await request('/v1/jobs', method: 'POST', token: token, data: spec),
    );
    final jobId = job['id'] as String, jobPath = '/v1/jobs/${job['id']}';
    check(
      (await request(jobPath, token: other)).statusCode == 404,
      'Cross device job access',
    );
    check(
      dataOf(
            await request('/v1/jobs', method: 'POST', token: token, data: spec),
          )['id'] ==
          jobId,
      'Duplicate job',
    );
    Map<String, dynamic> state = {};
    final timer = Stopwatch()..start();
    do {
      state = dataOf(await request(jobPath, token: token));
      if (state['state'] == 'succeeded' || state['state'] == 'failed') break;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    } while (timer.elapsed < const Duration(seconds: 25));
    check(
      state['state'] == 'succeeded',
      'Actual FFmpeg recording download failed',
    );
    final artifact = await request(
      '$jobPath/classroom.mp4',
      token: token,
      type: ResponseType.bytes,
    );
    check(
      artifact.statusCode == 200 && (artifact.data as List).isNotEmpty,
      'Download artifact',
    );
    check(
      (await request(
            '/v1/jobs',
            method: 'POST',
            token: token,
            data: {
              ...spec,
              'kind': 'transcript',
              'requestId': 'fixture-billing1',
            },
          )).statusCode ==
          400,
      'Paid ASR blocked',
    );
    await server.close();
    server = makeRelay();
    port = await server.start(port: 0);
    dio.options.baseUrl = 'http://127.0.0.1:$port';
    check(
      dataOf(await request(jobPath, token: token))['state'] == 'succeeded',
      'Persisted token and job',
    );
    check(
      (await request(
            '/v1/device',
            method: 'DELETE',
            token: token,
          )).statusCode ==
          200,
      'Revoke device',
    );
    check(
      (await request(jobPath, token: token)).statusCode == 401,
      'Revoked credential',
    );
    stdout.writeln(
      'PASS: pairing, access checks, real HLS, Range replay, recording download, restart persistence, device revoke',
    );
  } finally {
    dio.close(force: true);
    await server.close();
    await school.close(force: true);
    await root.delete(recursive: true);
  }
}
