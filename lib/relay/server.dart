import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../cli/store.dart';
import '../models/academic_course.dart';
import '../models/course.dart';
import '../services/asr.dart';
import '../services/classroom_answer.dart';
import '../services/hfut_api.dart';
import '../services/process_tools.dart';
import '../services/qr_decode.dart';
import 'jobs.dart';
import 'media.dart';

class RelayServer {
  final HfutApi api;
  final AgentStore store;
  final Uri origin;
  final String _ownerHash;
  final Future<String> Function(String) readSecret;
  final RelayMedia media;
  final _devices = <String>{};
  final _pairs = <String, _Pair>{};
  final _grants = <String, _Grant>{};
  final _qrPreviews = <String, (List<int>, DateTime)>{};
  final _courses = <String, Course>{};
  final _catalog = <String, AcademicCourse>{};
  final _recordings = <String, Course>{};
  final _proxy = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 20),
      followRedirects: false,
    ),
  );
  late final RelayJobs jobs = RelayJobs(store, _runJob);
  HttpServer? _http;
  Future<void>? _refreshing;
  Future<void> _deviceWrites = Future.value();
  DateTime _freshUntil = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _pairWindow = DateTime.now();
  int _pairRequests = 0;
  Timer? _previewSweep;

  RelayServer({
    required this.api,
    required this.store,
    required this.origin,
    required String ownerKey,
    required Set<String> mediaHosts,
    Future<String> Function(String)? readSecret,
  }) : _ownerHash = digest(ownerKey),
       readSecret = readSecret ?? store.secret,
       media = RelayMedia(api, mediaHosts, Directory(store.path('relay-hls')));

  Future<int> start({int port = 8765}) async {
    await store.initialize();
    final registry = jsonMap(await store.read('relay-devices.json'));
    if (registry['ownerHash'] == _ownerHash && registry['devices'] is List) {
      _devices.addAll(
        (registry['devices'] as List).whereType<String>().take(32),
      );
    }
    await jobs.load();
    final server = _http = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      port,
    );
    server.idleTimeout = const Duration(seconds: 30);
    server.listen((request) => unawaited(_handle(request)));
    _previewSweep = Timer.periodic(const Duration(seconds: 5), (_) {
      final now = DateTime.now();
      _qrPreviews.removeWhere((_, preview) => !preview.$2.isAfter(now));
    });
    return server.port;
  }

  Future<void> close() async {
    await _http?.close(force: true);
    await jobs.close();
    await media.close();
    _previewSweep?.cancel();
    _qrPreviews.clear();
    _proxy.close(force: true);
    api.close();
  }

  bool _constantEquals(String a, String b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return difference == 0;
  }

  String? _device(HttpRequest request) {
    final authorization = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    final token = authorization?.startsWith('Bearer ') == true
        ? authorization!.substring(7)
        : request.headers.value('Token');
    if (token == null || token.length > 128) return null;
    final key = digest(token);
    return _devices.contains(key) ? key : null;
  }

  Future<Map<String, dynamic>> _body(HttpRequest request) async {
    final buffer = <int>[];
    await for (final chunk in request.timeout(const Duration(seconds: 5))) {
      buffer.addAll(chunk);
      if (buffer.length > 24000) throw const _Fault(413, '请求内容过长');
    }
    if (buffer.isEmpty) return {};
    final value = jsonDecode(utf8.decode(buffer));
    if (value is! Map) throw const _Fault(400, '需要 JSON 对象');
    return jsonMap(value);
  }

  Future<void> _send(
    HttpResponse response,
    Object? data, {
    int status = 200,
  }) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(
      jsonEncode(
        status < 400
            ? {'success': true, 'data': data}
            : {'success': false, 'code': status, 'message': data},
      ),
    );
    await response.close();
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.headers.set('Referrer-Policy', 'no-referrer');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    final path = request.uri.path;
    final parts = request.uri.pathSegments;
    final readable = request.method == 'GET' || request.method == 'HEAD';
    try {
      if (path == '/healthz' && request.method == 'GET') {
        return await _send(response, {'relay': true, 'version': 1});
      }
      if (path == '/v1/pair' && request.method == 'POST') {
        return await _newPair(response);
      }
      if (parts.length == 2 &&
          parts.first == 'pair' &&
          request.method == 'GET') {
        return await _pairPage(response, parts[1]);
      }
      if (parts.length == 3 &&
          parts.first == 'v1' &&
          parts[1] == 'pair' &&
          request.method == 'POST') {
        return await _claim(response, parts[2], await _body(request));
      }
      if (parts.length == 2 &&
          parts.first == 'pair' &&
          request.method == 'POST') {
        if (request.headers.contentType?.mimeType !=
            'application/x-www-form-urlencoded') {
          throw const _Fault(400, '配对表单格式无效');
        }
        final body = <int>[];
        await for (final chunk in request.timeout(const Duration(seconds: 5))) {
          body.addAll(chunk);
          if (body.length > 2048) throw const _Fault(413, '配对表单过长');
        }
        return await _approve(
          response,
          parts[1],
          Uri.splitQueryString(utf8.decode(body)),
        );
      }
      if (parts.length == 3 && readable && parts.first == 'media') {
        return await _serveMedia(request, parts[1], parts[2]);
      }
      final owner = _device(request);
      if (owner == null) throw const _Fault(401, '请先通过中继二维码配对');
      if (path == '/v1/device' && request.method == 'DELETE') {
        _devices.remove(owner);
        await _saveDevices();
        return await _send(response, {'revoked': true});
      }
      if (path == '/v1/jobs' && request.method == 'GET') {
        return await _send(response, {'list': jobs.list(owner)});
      }
      if (path == '/v1/jobs' && request.method == 'POST') {
        return await _send(
          response,
          await _enqueue(owner, await _body(request)),
          status: 202,
        );
      }
      if (parts.length >= 3 && parts[0] == 'v1' && parts[1] == 'jobs') {
        final id = parts[2];
        final job = jobs.get(id, owner);
        if (job == null) throw const _Fault(404, '任务不存在');
        if (parts.length == 3 && request.method == 'GET') {
          return await _send(response, job);
        }
        if (parts.length == 3 && request.method == 'DELETE') {
          await jobs.cancel(id, owner);
          return await _send(response, jobs.get(id, owner));
        }
        if (parts.length == 4 && readable) {
          return await _artifact(request, job, parts[3]);
        }
      }
      if (request.method == 'POST' && path.startsWith('/api/')) {
        final body = await _body(request);
        return await _send(response, await _classroom(path, body, owner));
      }
      throw const _Fault(404, '此中继接口不存在');
    } on _Fault catch (e) {
      await _error(response, e.status, e.message);
    } on FormatException {
      await _error(response, 400, '请求格式错误');
    } on TimeoutException {
      await _error(response, 408, '请求超时');
    } on ApiException {
      await _error(response, 503, '校园课堂服务暂不可用，请检查中继端校园账号与网络');
    } catch (_) {
      await _error(response, 503, '中继暂时无法完成此请求');
    }
  }

  Future<void> _error(HttpResponse response, int code, String message) async {
    try {
      await _send(response, message, status: code);
    } catch (_) {
      // The client can disconnect after response headers were sent.
    }
  }

  Future<void> _saveDevices() {
    final snapshot = {'ownerHash': _ownerHash, 'devices': _devices.toList()};
    final write = _deviceWrites.then(
      (_) => store.write('relay-devices.json', snapshot),
    );
    _deviceWrites = write.catchError((Object _) {});
    return write;
  }

  Future<void> _newPair(HttpResponse response) async {
    final now = DateTime.now();
    if (now.difference(_pairWindow) >= const Duration(minutes: 1)) {
      _pairWindow = now;
      _pairRequests = 0;
    }
    if (++_pairRequests > 20) throw const _Fault(429, '配对请求过多');
    _pairs.removeWhere((_, pair) => !pair.until.isAfter(now));
    if (_pairs.length >= 64) throw const _Fault(429, '配对请求过多');
    final id = nonce(), verifier = nonce() + nonce();
    _pairs[id] = _Pair(digest(verifier), now.add(const Duration(minutes: 3)));
    await _send(response, {
      'id': id,
      'verifier': verifier,
      'approvalUrl': origin.resolve('/pair/$id').toString(),
      'expiresIn': 180,
    });
  }

  _Pair _pair(String id) {
    final pair = _pairs[id];
    if (pair == null || !pair.until.isAfter(DateTime.now())) {
      throw const _Fault(404, '配对已经过期，请返回客户端重新生成二维码');
    }
    return pair;
  }

  Future<void> _pairPage(HttpResponse response, String id) async {
    _pair(id);
    response.headers.contentType = ContentType.html;
    response.headers.set(
      'Content-Security-Policy',
      "default-src 'none'; form-action 'self'; frame-ancestors 'none'",
    );
    response.write('''<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>工大课堂直播姬设备配对</title><main>
<h1>批准中继设备</h1><p>核对客户端显示的配对编号 <strong>${id.substring(0, 6)}</strong>。</p>
<form method="post"><label>中继管理密钥 <input name="key" type="password" required maxlength="256"></label>
<button type="submit">批准</button></form></main></html>''');
    await response.close();
  }

  Future<void> _approve(
    HttpResponse response,
    String id,
    Map<String, String> values,
  ) async {
    final pair = _pair(id);
    if (++pair.attempts > 5) throw const _Fault(429, '配对尝试次数过多');
    if (!_constantEquals(digest(values['key'] ?? ''), _ownerHash)) {
      throw const _Fault(403, '中继管理密钥错误');
    }
    pair.approved = true;
    response.headers.contentType = ContentType.text;
    response.write('已批准。请返回工大课堂直播姬。');
    await response.close();
  }

  Future<void> _claim(
    HttpResponse response,
    String id,
    Map<String, dynamic> body,
  ) async {
    final pair = _pair(id);
    if (!_constantEquals(digest('${body['verifier'] ?? ''}'), pair.verifier)) {
      throw const _Fault(403, '配对凭证错误');
    }
    if (!pair.approved) return await _send(response, {'pending': true});
    if (_devices.length >= 32) throw const _Fault(409, '已达配对设备上限');
    _pairs.remove(id);
    final token = nonce() + nonce();
    final hash = digest(token);
    _devices.add(hash);
    try {
      await _saveDevices();
    } catch (_) {
      _devices.remove(hash);
      rethrow;
    }
    await _send(response, {'token': token});
  }

  Future<void> _refresh() async {
    if (_freshUntil.isAfter(DateTime.now())) return;
    return _refreshing ??= _loadCourses().whenComplete(
      () => _refreshing = null,
    );
  }

  Future<void> _loadCourses() async {
    if (!api.authenticated) {
      final token = await readSecret('session_token');
      if (token.isEmpty) throw const ApiException('中继端尚未登录学校账号');
      await api.restoreToken(token);
    }
    try {
      final courses = await api.courses();
      _courses.clear();
      _courses.addEntries(courses.map((c) => MapEntry(c.id, c)));
      _freshUntil = DateTime.now().add(const Duration(seconds: 45));
    } on ApiException catch (e) {
      if (e.needsLogin) await api.logout();
      rethrow;
    }
  }

  Map<String, dynamic> _publicCourse(Course c) => {
    for (final key in [
      'id',
      'name',
      'courseName',
      'teacherName',
      'classroomName',
      'organizationName',
      'startTime',
      'endTime',
      'status',
      'statusName',
      'resourceId',
      'scheduleId',
      'isAllowDownload',
      '_resourceId',
      '_recordingResource',
    ])
      if (c.raw.containsKey(key)) key: c.raw[key],
  };

  Map<String, dynamic> _page(List<dynamic> rows, Map<String, dynamic> body) {
    final page = number(body['pageNo'], 1).clamp(1, 500);
    final limit = number(body['pageSize'], 120).clamp(1, 120);
    return {
      'count': rows.length,
      'list': rows.skip((page - 1) * limit).take(limit).toList(),
    };
  }

  Future<Map<String, dynamic>> _classroom(
    String path,
    Map<String, dynamic> body,
    String owner,
  ) async {
    switch (path) {
      case '/api/login':
      case '/api/login/info':
        return {'userName': 'Linux 中继'};
      case '/api/c/live/list':
        await _refresh();
        return _page(_courses.values.map(_publicCourse).toList(), body);
      case '/api/c/live/course/list':
        await _refresh();
        final catalog = await api.academicCourses();
        _catalog.addEntries(catalog.map((c) => MapEntry(c.id, c)));
        return _page(
          catalog
              .map(
                (c) => {
                  'id': c.id,
                  'name': c.name,
                  'teacherName': c.teacher,
                  'termName': c.term,
                  'organizationName': c.organization,
                  'isAllowDownload': c.raw['isAllowDownload'],
                },
              )
              .toList(),
          body,
        );
      case '/api/c/resource/list':
        final academic = _catalog[body['originId']];
        if (academic == null) throw const _Fault(404, '未找到教务课，请先同步课程');
        final recordings = await api.academicRecordings(academic);
        _recordings.addEntries(recordings.map((c) => MapEntry(c.id, c)));
        return _page(
          recordings
              .map((c) => {..._publicCourse(c), 'id': c.raw['_resourceId']})
              .toList(),
          body,
        );
      case '/api/c/live/detail':
      case '/api/c/resource/detail':
        final id = body['id'];
        if (id is! String || id.length > 200) {
          throw const _Fault(400, '课次 ID 无效');
        }
        final lookup = path.endsWith('resource/detail') ? 'recording:$id' : id;
        final detail = await _detail(
          lookup,
          body['code'] is String ? body['code'] : null,
        );
        return {
          ..._publicCourse(detail.course),
          'itemList': [
            for (final source in detail.streams)
              if (media.sourceUrl(source) != null)
                {
                  'id': source.id,
                  'name': source.name,
                  'stream': source.quality,
                  'playUrl': _grant(owner, lookup, source, true),
                },
          ],
          'fileList': [
            for (final source in detail.recordings)
              if (media.sourceUrl(source)?.startsWith('http') == true)
                {
                  'id': source.id,
                  'name': source.name,
                  'playUrl': _grant(owner, lookup, source, false),
                },
          ],
          'resource': {},
        };
      default:
        throw const _Fault(404, '此校园平台操作未开放');
    }
  }

  Future<CourseDetail> _detail(String id, String? code) async {
    await _refresh();
    final course = _courses[id] ?? _recordings[id];
    if (course == null) throw const _Fault(404, '课次不在该账号可访问的列表');
    final detail = await api.detail(course, accessCode: code);
    return detail;
  }

  String _grant(String owner, String course, MediaSource source, bool live) {
    final now = DateTime.now();
    _grants.removeWhere((_, value) => !value.until.isAfter(now));
    if (_grants.length >= 512) throw const _Fault(429, '播放会话过多');
    final id = nonce();
    _grants[id] = _Grant(
      owner,
      digest('$course\n${source.id}\n${source.url}').substring(0, 32),
      source,
      now.add(live ? const Duration(hours: 4) : const Duration(hours: 8)),
      live,
    );
    return '/media/$id/${live ? 'index.m3u8' : 'replay.mp4'}';
  }

  Future<void> _serveMedia(HttpRequest request, String id, String file) async {
    final grant = _grants[id];
    if (grant == null ||
        !_devices.contains(grant.owner) ||
        !grant.until.isAfter(DateTime.now())) {
      throw const _Fault(401, '播放授权已失效，请重新打开课堂');
    }
    if (grant.live) {
      final asset = await media.asset(grant.stream, grant.source, file);
      if (asset == null) throw const _Fault(503, '等待校园直播信号');
      return await serveRelayFile(
        request,
        asset,
        file.endsWith('.m3u8')
            ? ContentType('application', 'vnd.apple.mpegurl')
            : ContentType('video', 'mp2t'),
      );
    }
    if (file != 'replay.mp4') throw const _Fault(404, '录像文件不存在');
    final url = media.sourceUrl(grant.source);
    if (url == null || !url.startsWith('http')) {
      throw const _Fault(404, '录像地址不可用');
    }
    final upstream = await _proxy.request<ResponseBody>(
      url,
      options: Options(
        method: request.method,
        responseType: ResponseType.stream,
        headers: {
          ...api.mediaHeaders(url),
          if (request.headers.value(HttpHeaders.rangeHeader) case final range?)
            'Range': range,
        },
        validateStatus: (code) => code == 200 || code == 206 || code == 416,
      ),
    );
    final response = request.response;
    response.statusCode = upstream.statusCode!;
    for (final header in [
      'accept-ranges',
      'content-range',
      'content-length',
      'content-type',
    ]) {
      final value = upstream.headers.value(header);
      if (value != null) response.headers.set(header, value);
    }
    final bytes = upstream.data?.stream;
    if (bytes != null && request.method != 'HEAD') {
      await response.addStream(bytes);
    }
    await response.close();
  }

  Future<Map<String, dynamic>> _enqueue(
    String owner,
    Map<String, dynamic> input,
  ) async {
    final kind = input['kind'],
        course = input['courseId'],
        source = input['sourceId'];
    final requestId = input['requestId'];
    if (!['video', 'audio', 'transcript', 'scan', 'answer'].contains(kind) ||
        course is! String ||
        course.length > 200 ||
        source is! String ||
        source.length > 500 ||
        requestId is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{8,100}$').hasMatch(requestId)) {
      throw const _Fault(400, '任务类型、课次、通道或 requestId 无效');
    }
    final question = input['question'];
    if (question != null && (question is! String || question.length > 12000)) {
      throw const _Fault(400, '题目格式错误或过长');
    }
    final notBefore = input['notBefore'];
    final due = notBefore is String ? DateTime.tryParse(notBefore) : null;
    if (notBefore != null &&
        (due == null ||
            due.difference(DateTime.now()) > const Duration(days: 7))) {
      throw const _Fault(400, '预约时间应在未来七天内');
    }
    if ((kind == 'answer' || kind == 'transcript') &&
        input['confirmBilling'] != true) {
      throw const _Fault(400, '请确认可能产生的模型费用');
    }
    final detail = await _detail(course, null);
    final isLive = kind == 'scan' || kind == 'answer';
    final selected = (isLive ? detail.streams : detail.recordings)
        .where((entry) => entry.id == source)
        .firstOrNull;
    if (selected == null ||
        media.sourceUrl(selected) == null ||
        (isLive ? !selected.isPpt : !detail.course.allowDownload)) {
      throw const _Fault(404, '没有可用于此任务的授权通道');
    }
    return jobs.add(owner, {
      'kind': kind,
      'courseId': course,
      'sourceId': source,
      'requestId': requestId,
      'notBefore': due?.toUtc().toIso8601String(),
      'input': question,
      if (_recordings[course] case final recording?)
        'recordingRef': jsonEncode(_publicCourse(recording)),
    });
  }

  Directory _jobDirectory(String id) =>
      Directory(store.path('relay-output/$id'));

  Future<Map<String, dynamic>> _runJob(
    Map<String, dynamic> job,
    Cancellation cancel,
  ) async {
    final id = job['id'] as String,
        kind = job['kind'] as String,
        course = job['courseId'] as String;
    if (job['recordingRef'] case final String ref) {
      final recording = Course(jsonMap(jsonDecode(ref)));
      if (recording.id == course &&
          recording.raw['_recordingResource'] == true) {
        _recordings.putIfAbsent(course, () => recording);
      }
    }
    final detail = await _detail(course, null);
    final live = kind == 'scan' || kind == 'answer';
    final source = (live ? detail.streams : detail.recordings)
        .where((source) => source.id == job['sourceId'])
        .firstOrNull;
    final url = source == null ? null : media.sourceUrl(source);
    if (source == null ||
        url == null ||
        (live
            ? !source.isPpt
            : !detail.course.allowDownload || !url.startsWith('http'))) {
      throw StateError('指定通道不可用');
    }
    final directory = _jobDirectory(id);
    await directory.create(recursive: true);
    cancel.check();
    if (live) {
      final frame = File(p.join(directory.path, 'ppt.png'));
      try {
        final question = (job['input'] as String?)?.trim() ?? '';
        if (kind == 'scan') {
          final elapsed = Stopwatch()..start();
          while (elapsed.elapsed < const Duration(seconds: 25)) {
            await media.frame(url, frame, cancel);
            final png = await frame.readAsBytes();
            final hit = await Isolate.run(() => decodePptCode(png));
            if (hit != null) {
              final now = DateTime.now();
              _qrPreviews.removeWhere((_, preview) => !preview.$2.isAfter(now));
              final expiresAt = now.add(const Duration(seconds: 15));
              _qrPreviews[id] = (hit.preview, expiresAt);
              return {
                'found': true,
                'files': ['ppt.png'],
              };
            }
            await frame.delete();
            await cancel.delay(const Duration(seconds: 2));
          }
          throw StateError('没有识别到二维码');
        }
        if (question.isEmpty) await media.frame(url, frame, cancel);
        final agent = ClassroomAnswer();
        final cancellation = CancelToken();
        cancel.onCancel(cancellation.cancel);
        try {
          final text = await agent.generate(
            apiKey: await readSecret('dashscope_key'),
            input: question,
            png: question.isEmpty ? await frame.readAsBytes() : null,
            cancelToken: cancellation,
          );
          return {'draft': text};
        } finally {
          agent.close();
        }
      } finally {
        if (await frame.exists()) await frame.delete();
      }
    }
    final filename = kind == 'video' ? 'classroom.mp4' : 'classroom.mp3';
    final destination = p.join(directory.path, filename);
    await ProcessTools(api.settings).convert(
      source: url,
      destination: destination,
      audio: kind != 'video',
      cancel: cancel,
      headers: api.mediaHeaders(url),
    );
    if (kind != 'transcript') {
      return {
        'files': [filename],
      };
    }
    final asr = CloudAsr(api.settings);
    try {
      final transcript = await asr.transcribe(
        destination,
        await readSecret('dashscope_key'),
        cancel,
      );
      await File(
        p.join(directory.path, 'transcript.txt'),
      ).writeAsString(transcript.timestamped);
      await File(
        p.join(directory.path, 'transcript.srt'),
      ).writeAsString(transcript.srt);
      return {
        'files': [filename, 'transcript.txt', 'transcript.srt'],
      };
    } finally {
      asr.client.close(force: true);
    }
  }

  Future<void> _artifact(
    HttpRequest request,
    Map<String, dynamic> job,
    String name,
  ) async {
    final result = jsonMap(job['result']);
    if (job['state'] != 'succeeded' ||
        !(result['files'] as List? ?? []).contains(name) ||
        ![
          'classroom.mp4',
          'classroom.mp3',
          'transcript.txt',
          'transcript.srt',
          'ppt.png',
        ].contains(name)) {
      throw const _Fault(404, '任务产物不存在');
    }
    if (name == 'ppt.png') {
      final preview = _qrPreviews[job['id']];
      if (preview == null || !preview.$2.isAfter(DateTime.now())) {
        throw const _Fault(410, '动态码截图已过期');
      }
      request.response.headers.contentType = ContentType('image', 'png');
      request.response.contentLength = preview.$1.length;
      if (request.method == 'GET') request.response.add(preview.$1);
      return await request.response.close();
    }
    final file = File(p.join(_jobDirectory(job['id'] as String).path, name));
    if (!await file.exists()) throw const _Fault(404, '任务产物已清理');
    final type = switch (name) {
      'classroom.mp4' => ContentType('video', 'mp4'),
      'classroom.mp3' => ContentType('audio', 'mpeg'),
      _ => ContentType.text,
    };
    await serveRelayFile(request, file, type);
  }
}

class _Fault implements Exception {
  final int status;
  final String message;
  const _Fault(this.status, this.message);
}

class _Pair {
  final String verifier;
  final DateTime until;
  bool approved = false;
  int attempts = 0;
  _Pair(this.verifier, this.until);
}

class _Grant {
  final String owner;
  final String stream;
  final MediaSource source;
  final DateTime until;
  final bool live;
  _Grant(this.owner, this.stream, this.source, this.until, this.live);
}
