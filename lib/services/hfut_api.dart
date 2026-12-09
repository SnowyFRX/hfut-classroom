import 'dart:convert';
import 'dart:typed_data';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:encrypt/encrypt.dart' as aes;
import 'package:html/parser.dart' as html;
import '../models/course.dart';
import '../models/academic_course.dart';
import '../models/settings.dart';

class ApiException implements Exception {
  final String message;
  final bool needsLogin;
  final bool needsCaptcha;
  const ApiException(
    this.message, {
    this.needsLogin = false,
    this.needsCaptcha = false,
  });
  @override
  String toString() => message;
}

class LoginChallenge {
  final Map<String, String> hidden;
  final bool needsCaptcha;
  final bool needsSms;
  final Uint8List? image;
  const LoginChallenge(
    this.hidden,
    this.needsCaptcha,
    this.needsSms,
    this.image,
  );
}

class HfutApi {
  AppSettings settings;
  final Dio client;
  final CookieJar cookies;
  String _token = '';
  String _relayAccessKey = '';
  LoginChallenge? _challenge;
  Map<String, dynamic> user = {};

  String get relayAccessKey => _relayAccessKey;
  void setRelayAccessKey(String value) {
    _relayAccessKey = value.trim();
  }
  HfutApi(this.settings, {Dio? client, CookieJar? cookies})
    : client = client ?? Dio(),
      cookies = cookies ?? CookieJar() {
    this.client.options = BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 25),
      followRedirects: false,
      validateStatus: (s) => s != null && s >= 200 && s < 400,
      headers: {
        'User-Agent': 'Mozilla/5.0 HFUTClassroom/1.0',
        'Accept': 'application/json, text/plain, */*',
      },
    );
    this.client.interceptors.add(CookieManager(this.cookies));
  }
  bool get authenticated => _token.isNotEmpty;
  Uri get _cas => Uri.parse(settings.effectiveCasBase);
  Uri get _live => Uri.parse(settings.effectiveLiveBase);
  Uri get loginUri => _cas
      .resolve('/cas/login')
      .replace(queryParameters: {'service': settings.effectiveService});

  Future<Response<dynamic>> _request(
    Uri uri, {
    String method = 'GET',
    dynamic data,
    bool form = false,
    ResponseType? responseType,
    Map<String, String>? headers,
  }) async {
    var target = uri;
    var verb = method;
    var body = data;
    for (var redirects = 0; redirects < 12; redirects++) {
      // The business credential is scoped to the configured business origin.
      final allowed =
          target.scheme == _live.scheme &&
          target.host == _live.host &&
          target.port == _live.port;
      final requestHeaders = <String, dynamic>{
        ...?(headers),
        if (allowed && authenticated) 'Token': _token,
        if (allowed && settings.usingRelay && _relayAccessKey.isNotEmpty)
          'X-Relay-Access-Key': _relayAccessKey,
      };
      Response<dynamic> response;
      try {
        response = await client.requestUri(
          target,
          data: body,
          options: Options(
            method: verb,
            headers: requestHeaders,
            contentType: form && verb == 'POST'
                ? Headers.formUrlEncodedContentType
                : Headers.jsonContentType,
            responseType: responseType,
          ),
        );
      } on DioException catch (e) {
        if (e.response?.statusCode == 401 || e.response?.statusCode == 403) {
          throw const ApiException('登录已失效，请重新登录。', needsLogin: true);
        }
        throw ApiException(
          e.response != null
              ? '请求失败（HTTP ${e.response!.statusCode}）。'
              : '无法连接服务，请检查校园网／VPN和地址设置。',
        );
      }
      final code = response.statusCode ?? 200;
      final location = response.headers.value('location');
      if (code >= 300 && location != null) {
        final next = target.resolve(location);
        final configuredHosts = {
          _cas.host,
          _live.host,
          Uri.parse(settings.effectiveService).host,
        };
        if (!configuredHosts.contains(next.host)) {
          throw const ApiException('登录跳转到了未配置的主机，请核对服务地址。');
        }
        if (settings.usingRelay && next.origin != _live.origin) {
          throw const ApiException('中继请求跳转到了其他服务。');
        }
        target = next;
        if (code == 303 || ((code == 301 || code == 302) && verb == 'POST')) {
          verb = 'GET';
          body = null;
        }
        continue;
      }
      return response;
    }
    throw const ApiException('登录重定向次数过多。');
  }

  Future<LoginChallenge> prepareLogin() async {
    if (settings.usingRelay) {
      throw const ApiException('请通过中继二维码配对。', needsLogin: true);
    }
    await cookies.deleteAll();
    _token = '';
    user = {};
    final page = await _request(loginUri, responseType: ResponseType.plain);
    final document = html.parse('${page.data}');
    final hidden = <String, String>{};
    for (final input in document.querySelectorAll('input[type="hidden"]')) {
      final name = input.attributes['name'];
      if (name != null) hidden[name] = input.attributes['value'] ?? '';
    }
    if ((hidden['execution'] ?? '').isEmpty) {
      throw const ApiException('无法解析 CAS 登录表单，请检查认证地址。');
    }
    final init = await _request(_cas.resolve('/cas/checkInitParams'));
    final policy = _decode(init.data);
    final needsCaptcha = policy['vercode'] == true;
    Uint8List? image;
    if (needsCaptcha) image = await captchaImage();
    _challenge = LoginChallenge(
      hidden,
      needsCaptcha,
      policy['dynamicVercode'] == true,
      image,
    );
    return _challenge!;
  }

  Future<Uint8List> captchaImage() async {
    final response = await _request(
      _cas
          .resolve('/cas/vercode')
          .replace(
            queryParameters: {
              'time': '${DateTime.now().millisecondsSinceEpoch}',
            },
          ),
      responseType: ResponseType.bytes,
    );
    return Uint8List.fromList(List<int>.from(response.data));
  }

  /// Contains authentication material: persist only in the OS credential vault.
  Future<Map<String, dynamic>> exportLoginChallenge() async {
    final challenge = _challenge;
    if (challenge == null) throw const ApiException('请先获取登录验证码。');
    return {
      'createdAt': DateTime.now().toIso8601String(),
      'loginUri': loginUri.toString(),
      'hidden': challenge.hidden,
      'needsCaptcha': challenge.needsCaptcha,
      'needsSms': challenge.needsSms,
      'cookies': [
        for (final uri in {
          loginUri,
          _live,
          Uri.parse(settings.effectiveService),
        })
          {
            'uri': uri.toString(),
            'values': (await cookies.loadForRequest(
              uri,
            )).map((c) => c.toString()).toList(),
          },
      ],
    };
  }

  Future<void> importLoginChallenge(Map<String, dynamic> value) async {
    final created = DateTime.tryParse('${value['createdAt']}');
    if (created == null ||
        DateTime.now().difference(created).inMinutes >= 5 ||
        value['loginUri'] != loginUri.toString()) {
      throw const ApiException('登录挑战已过期或服务地址已更改，请重新获取验证码。');
    }
    await cookies.deleteAll();
    final allowed = {
      loginUri.toString(),
      _live.toString(),
      settings.effectiveService,
    };
    for (final entry in jsonList(value['cookies'])) {
      if (!allowed.contains(entry['uri'])) continue;
      await cookies.saveFromResponse(Uri.parse('${entry['uri']}'), [
        for (final cookie in (entry['values'] as List? ?? []))
          Cookie.fromSetCookieValue('$cookie'),
      ]);
    }
    _challenge = LoginChallenge(
      jsonMap(value['hidden']).map((k, v) => MapEntry(k, '$v')),
      value['needsCaptcha'] == true,
      value['needsSms'] == true,
      null,
    );
  }

  static String encryptPassword(String password, String salt) {
    final key = aes.Key.fromUtf8(salt);
    return aes.Encrypter(
      aes.AES(key, mode: aes.AESMode.ecb),
    ).encrypt(password).base64;
  }

  Future<void> login(
    String username,
    String password, {
    String captcha = '',
    void Function(String)? onStage,
  }) async {
    if (_challenge == null) await prepareLogin();
    final challenge = _challenge!;
    if (challenge.needsSms) {
      throw const ApiException('该账号需要短信认证，请在学校网页完成认证后使用“Token 登录”。');
    }
    onStage?.call('校验账号');
    final jar = await cookies.loadForRequest(_cas.resolve('/cas/login'));
    final salt = jar
        .where((c) => c.name == 'LOGIN_FLAVORING')
        .firstOrNull
        ?.value;
    if (salt == null || salt.isEmpty) {
      throw const ApiException('CAS 未返回密码加密参数，请刷新登录页。');
    }
    final encrypted = encryptPassword(password, Uri.decodeComponent(salt));
    final precheck = await _request(
      _cas
          .resolve('/cas/policy/checkUserIdenty')
          .replace(
            queryParameters: {
              'username': username.trim(),
              'password': encrypted,
              if (captcha.isNotEmpty) 'capcha': captcha,
            },
          ),
    );
    final policy = _decode(precheck.data);
    if (number(policy['code']) != 1) {
      final message = '${policy['msg'] ?? '认证失败，请检查账号、密码和验证码。'}';
      throw ApiException(
        message,
        needsCaptcha: RegExp(
          r'验证码|驗證碼|cap(?:t)?cha',
          caseSensitive: false,
        ).hasMatch(message),
      );
    }
    final info = jsonMap(policy['data']);
    if ([
      'phoneRequired',
      'mailRequired',
      'updatePwdRequired',
      'needUpdatePwd',
      'regularUpdatePwdRequired',
      'regularUpdatePwd',
    ].any((k) => info[k] == true)) {
      throw const ApiException('学校要求更新密码或完善账号信息，请先在官方 CAS 页面处理。');
    }
    onStage?.call('建立直播会话');
    final landing = await _request(
      loginUri,
      method: 'POST',
      form: true,
      responseType: ResponseType.plain,
      data: {
        ...challenge.hidden,
        'username': info['username'] ?? username.trim(),
        'password': encrypted,
        '_eventId': 'submit',
        'geolocation': '',
        if (captcha.isNotEmpty) 'capcha': captcha,
      },
    );
    final token = landing.realUri.queryParameters['token'];
    if (token == null || token.isEmpty) {
      final doc = html.parse('${landing.data}');
      final errors = doc
          .querySelectorAll(
            '.errors, #errorpassword, #errorcapcha, .errMessage',
          )
          .map((e) => e.text.trim())
          .where((s) => s.isNotEmpty)
          .join('；');
      throw ApiException(
        errors.isEmpty ? 'CAS 未返回直播 Token，请刷新验证码后重试。' : errors,
        needsCaptcha:
            errors.isNotEmpty &&
            RegExp(
              r'验证码|驗證碼|cap(?:t)?cha',
              caseSensitive: false,
            ).hasMatch(errors),
      );
    }
    await loginWithToken(token);
    _challenge = null;
  }

  Future<void> loginWithToken(String token) async {
    _token = token.trim();
    if (_token.isEmpty) throw const ApiException('Token 不能为空。');
    await cookies.saveFromResponse(_live, [
      Cookie('Token', _token)..path = '/',
      Cookie('JSESSIONID', _token)..path = '/',
    ]);
    try {
      final data = await _post('/api/login', {});
      final fresh = '${data['token'] ?? ''}';
      if (fresh.isEmpty) throw const ApiException('直播系统未返回有效业务 Token。');
      _token = fresh;
      user = jsonMap(data['userInfo']);
      await cookies.saveFromResponse(_live, [
        Cookie('Token', _token)..path = '/',
        Cookie('JSESSIONID', _token)..path = '/',
      ]);
    } catch (_) {
      _token = '';
      rethrow;
    }
  }

  Future<void> restoreToken(String token) async {
    _token = token;
    try {
      if (!settings.usingRelay) {
        await cookies.saveFromResponse(_live, [
          Cookie('Token', _token)..path = '/',
          Cookie('JSESSIONID', _token)..path = '/',
        ]);
      }
      user = await _post('/api/login/info', {});
    } catch (_) {
      _token = '';
      rethrow;
    }
  }

  Future<void> logout() async {
    _token = '';
    user = {};
    _challenge = null;
    await cookies.deleteAll();
  }

  String get sessionToken => _token;
  Map<String, String> mediaHeaders(String url) {
    final target = Uri.tryParse(url);
    if (target?.scheme != _live.scheme ||
        target?.host != _live.host ||
        target?.port != _live.port) {
      return {};
    }
    if (settings.usingRelay) {
      return _relayAccessKey.isNotEmpty
          ? {'X-Relay-Access-Key': _relayAccessKey}
          : const {};
    }
    return {
      'Token': _token,
      'Cookie': 'Token=$_token; JSESSIONID=$_token',
      'Referer': '${settings.effectiveLiveBase}/live',
    };
  }

  Future<Map<String, dynamic>> relayRequest(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? data,
  }) async {
    if (!settings.usingRelay || !path.startsWith('/v1/')) {
      throw const ApiException('请先配置中继。');
    }
    final headers = <String, String>{
      if (path == '/v1/pair' && _live.scheme == 'http')
        'X-Relay-Client-Origin': _live.origin,
    };
    final response = await _request(
      _live.resolve(path),
      method: method,
      data: data,
      headers: headers.isEmpty ? null : headers,
    );
    final decoded = _decode(response.data);
    if (decoded['success'] != true) {
      throw ApiException('${decoded['message'] ?? '中继请求失败'}');
    }
    return jsonMap(decoded['data']);
  }

  Future<void> downloadRelayArtifact(
    String jobId,
    String filename,
    String destination,
  ) async {
    if (!settings.usingRelay ||
        !authenticated ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(jobId) ||
        !RegExp(r'^[A-Za-z0-9._-]{1,70}$').hasMatch(filename)) {
      throw const ApiException('中继产物地址无效。');
    }
    try {
      await client.downloadUri(
        _live.resolve('/v1/jobs/$jobId/$filename'),
        destination,
        options: Options(
          followRedirects: false,
          headers: {
            'Token': _token,
            if (_relayAccessKey.isNotEmpty)
              'X-Relay-Access-Key': _relayAccessKey,
          },
          receiveTimeout: const Duration(seconds: 45),
          validateStatus: (status) => status == 200,
        ),
      );
    } on DioException {
      throw const ApiException('无法下载中继任务产物。');
    }
  }

  Map<String, dynamic> _decode(dynamic value) {
    if (value is String) {
      try {
        return jsonMap(jsonDecode(value));
      } catch (_) {
        throw const ApiException('服务返回了非 JSON 内容。');
      }
    }
    return jsonMap(value);
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    final response = await _request(
      _live.resolve(path),
      method: 'POST',
      data: body,
      headers: {'Referer': '${settings.effectiveLiveBase}/live'},
    );
    final root = _decode(response.data);
    if (root['success'] != true) {
      final code = number(root['code']);
      throw ApiException(
        '${root['msg'] ?? root['message'] ?? '接口请求失败'}',
        needsLogin: code == 401 || code == 403 || !authenticated,
      );
    }
    return jsonMap(root['data']);
  }

  Future<List<Course>> courses({void Function(int, int)? onProgress}) async {
    final result = <String, Course>{};
    const size = 120;
    var page = 1;
    while (true) {
      final data = await _post('/api/c/live/list', {
        'pageNo': page,
        'pageSize': size,
        'name': '',
        'organizationId': '',
        'error': false,
      });
      final entries = jsonList(data['list']);
      final previous = result.length;
      for (final entry in entries) {
        final course = Course(entry);
        if (course.id.isNotEmpty) result[course.id] = course;
      }
      final total = number(data['count'], result.length);
      onProgress?.call(result.length, total);
      if (entries.isEmpty || result.length >= total) break;
      if (result.length == previous) {
        throw const ApiException('服务未正确响应分页，已停止重复读取。');
      }
      if (++page > 500) throw const ApiException('课程数量超过客户端读取上限。');
    }
    final list = result.values.toList();
    list.sort(
      (a, b) =>
          (a.start ?? DateTime(1970)).compareTo(b.start ?? DateTime(1970)),
    );
    return list;
  }

  String _resolveMedia(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null) return '';
    if (!uri.hasScheme) {
      return settings.rewriteUrl(_live.resolve(value).toString());
    }
    if (!['http', 'https', 'rtmp', 'rtmps', 'rtsp'].contains(uri.scheme)) {
      return '';
    }
    return settings.rewriteUrl(value);
  }

  Future<CourseDetail> detail(Course course, {String? accessCode}) async {
    final resource = course.raw['_recordingResource'] == true;
    final data = await _post(
      resource ? '/api/c/resource/detail' : '/api/c/live/detail',
      {
        'id': course.raw['_resourceId'] ?? course.id,
        if (!resource) 'code': accessCode,
      },
    );
    final streams = liveSources(data, resolve: _resolveMedia);
    final resourceId =
        '${data['resourceId'] ?? course.raw['resourceId'] ?? ''}';
    if (!resource && resourceId.isNotEmpty && data['resource'] == null) {
      data['resource'] = await _post('/api/c/resource/detail', {
        'id': resourceId,
      });
    }
    final recordings = recordingSources(
      resource ? {'resource': data} : data,
      resolve: _resolveMedia,
    );
    return CourseDetail(
      course: Course({...course.raw, ...data}),
      streams: streams,
      recordings: recordings,
      raw: data,
    );
  }

  static List<MediaSource> liveSources(
    Map<String, dynamic> data, {
    required String Function(String) resolve,
  }) => jsonList(data['itemList'])
      .map((item) {
        final urls = ['playUrl', 'url', 'httpUrl']
            .map((key) => '${item[key] ?? ''}')
            .where((url) => url.isNotEmpty)
            .map(resolve)
            .where((url) => url.isNotEmpty)
            .toSet()
            .toList();
        final url = urls.firstOrNull ?? '';
        return MediaSource(
          id: '${item['id'] ?? url}',
          name: '${item['name'] ?? '画面'}',
          url: url,
          alternativeUrls: urls.skip(1).toList(),
          live: true,
          quality: '${item['stream'] ?? ''}',
        );
      })
      .where((s) => s.url.isNotEmpty)
      .toList();

  static List<MediaSource> recordingSources(
    Map<String, dynamic> detail, {
    String Function(String)? resolve,
  }) {
    final result = <String, MediaSource>{};
    // Only inspect recording resources. Ended live itemList addresses are not recordings.
    void scan(dynamic value) {
      if (value is List) {
        for (final item in value) {
          scan(item);
        }
        return;
      }
      if (value is! Map) return;
      final file = jsonMap(value);
      // isVisible 只看录像文件本身：平台会把旧课的资源对象标成 isVisible=0
      // （列表里不显示），其中的录像文件仍可播放，官方网页也照常回放。
      final hidden = [false, 0, '0'].contains(file['isVisible']);
      String url = '';
      for (final key in [
        'playUrl',
        'httpUrl0',
        'httpPath',
        'httpUrl',
        'url',
        'fileUrl',
        'downloadUrl',
        'rtmpPath',
      ]) {
        final candidate = file[key];
        if (candidate is String && candidate.isNotEmpty) {
          url = candidate;
          break;
        }
      }
      if (url.isNotEmpty && !hidden) {
        final resolved = resolve?.call(url) ?? url;
        if (resolved.isNotEmpty) {
          result.putIfAbsent(
            resolved,
            () => MediaSource(
              id: '${file['id'] ?? resolved}',
              name:
                  '${file['sceneName'] ?? file['scene'] ?? file['name'] ?? file['fileName'] ?? file['streamName'] ?? '课堂回放'}',
              url: resolved,
              audio: RegExp(
                r'\.(mp3|wav|m4a|aac)(\?|$)',
                caseSensitive: false,
              ).hasMatch(resolved),
            ),
          );
        }
      }
      for (final key in [
        'fileList',
        'itemList',
        'files',
        'resource',
        'resourceList',
      ]) {
        if (file.containsKey(key)) scan(file[key]);
      }
    }

    scan(detail['resource']);
    scan(detail['resourceList']);
    scan(detail['fileList']);
    return result.values.toList();
  }

  void close() => client.close(force: true);

  Future<List<AcademicCourse>> academicCourses() async {
    final result = <String, AcademicCourse>{};
    for (var page = 1; page <= 500; page++) {
      final data = await _post('/api/c/live/course/list', {
        'keyWord': '',
        'termId': null,
        'pageNo': page,
        'pageSize': 120,
        'sort': '',
        'filterSc0': true,
        'organizationId': '',
      });
      final entries = jsonList(data['list']);
      final before = result.length;
      for (final entry in entries) {
        final course = AcademicCourse(entry);
        if (course.id.isNotEmpty) result[course.id] = course;
      }
      if (entries.isEmpty ||
          result.length >= number(data['count'], result.length)) {
        return result.values.toList();
      }
      if (result.length == before) throw const ApiException('教务课接口未正确响应分页。');
    }
    throw const ApiException('教务课数量超过客户端读取上限。');
  }

  Future<List<Course>> academicRecordings(AcademicCourse course) async {
    final result = <String, Course>{};
    for (var page = 1; page <= 500; page++) {
      final data = await _post('/api/c/resource/list', {
        'types': ['MULTISCREEN'],
        'originId': course.id,
        'sort': 'beginTime_asc',
        'orSource': 'LOCAL',
        'pageNo': page,
        'pageSize': 120,
      });
      final entries = jsonList(data['list']);
      final before = result.length;
      for (final entry in entries) {
        final id = '${entry['id'] ?? ''}';
        if (id.isEmpty) continue;
        result[id] = Course({
          ...entry,
          'id': 'recording:$id',
          '_resourceId': id,
          '_recordingResource': true,
          'resourceId': id,
          'status': 3,
          'statusName': '已结束',
          'courseName': course.name,
          'name': entry['name'] ?? course.name,
          'organizationName': course.organization,
          'teacherName': course.teacher,
          'isAllowDownload': course.raw['isAllowDownload'],
          'startTime':
              entry['scheduleBeginTime'] ??
              entry['beginTime'] ??
              entry['startTime'],
          'endTime': entry['endTime'] ?? _recordingEnd(entry),
        });
      }
      if (entries.isEmpty ||
          result.length >= number(data['count'], result.length)) {
        return result.values.toList();
      }
      if (result.length == before) throw const ApiException('录像接口未正确响应分页。');
    }
    throw const ApiException('录像数量超过客户端读取上限。');
  }

  static String? _recordingEnd(Map<String, dynamic> entry) {
    final start = courseDate(
      entry['scheduleBeginTime'] ?? entry['beginTime'] ?? entry['startTime'],
    );
    final seconds = double.tryParse('${entry['duration']}');
    if (start == null || seconds == null || seconds <= 0 || seconds > 86400) {
      return null;
    }
    return start
        .add(Duration(milliseconds: (seconds * 1000).round()))
        .toIso8601String();
  }

  Future<Map<String, dynamic>> autoSignStatus() =>
      relayRequest('/v1/autosign/status');

  Future<Map<String, dynamic>> updateAutoSignConfig(
    Map<String, dynamic> config,
  ) => relayRequest('/v1/autosign/config', method: 'PUT', data: config);

  Future<Map<String, dynamic>> triggerAutoSign({String platform = 'all'}) =>
      relayRequest(
        '/v1/autosign/trigger',
        method: 'POST',
        data: {'platform': platform},
      );

  Future<Map<String, dynamic>> testAutoSignWebhook([String? url]) =>
      relayRequest(
        '/v1/autosign/test-webhook',
        method: 'POST',
        data: {if (url != null) 'url': url},
      );

  Future<Map<String, dynamic>> clearAutoSignEvents() =>
      relayRequest('/v1/autosign/clear-events', method: 'POST', data: {});
}
