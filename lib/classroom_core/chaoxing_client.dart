import 'dart:convert';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import '../course_helper/utils/encrypt.dart';
import '../services/classroom_answer.dart';
import 'captcha_solver.dart';
import 'chaoxing_face.dart';
import 'chaoxing_location.dart';
import 'geo_service.dart';
import 'models.dart';
import 'store.dart';

/// 学习通签到活动详情（来自 getPPTActiveInfo）
class ChaoxingActiveDetail {
  final String activeId;
  final int otherId;
  final String signType; // normal | qrCode | pattern | location | code
  final bool needCaptcha;
  final bool needFace;
  final bool needPhoto;
  final String locationText;
  final String locationRange;
  final int? endTimeMs;

  const ChaoxingActiveDetail({
    required this.activeId,
    required this.otherId,
    required this.signType,
    this.needCaptcha = false,
    this.needFace = false,
    this.needPhoto = false,
    this.locationText = '',
    this.locationRange = '',
    this.endTimeMs,
  });
}

/// 学习通单次签到结构化结果
class ChaoxingSignOutcome {
  final bool ok;

  /// signed | already | need_action | ended | failed
  final String status;
  final String detail;
  final List<String> needs;
  final GeoPoint? usedLocation;
  final bool calibrated;

  const ChaoxingSignOutcome({
    required this.ok,
    required this.status,
    required this.detail,
    this.needs = const [],
    this.usedLocation,
    this.calibrated = false,
  });

  bool get completed => status == 'signed' || status == 'already';
}

enum CxQrAuthStatus { pending, scanned, confirmed, expired, failed }

class CxQrLoginSession {
  final String sessionId;
  final String uuid;
  final String enc;
  final Uint8List pngBytes;

  const CxQrLoginSession({
    required this.sessionId,
    required this.uuid,
    required this.enc,
    required this.pngBytes,
  });

  Map<String, dynamic> toJson() => {
        'sessionId': sessionId,
        'uuid': uuid,
        'enc': enc,
        'pngBytes': base64Encode(pngBytes),
      };
}

class CxQrPollResult {
  final CxQrAuthStatus status;
  final String message;
  final HelperAccount? account;

  const CxQrPollResult({
    required this.status,
    required this.message,
    this.account,
  });

  Map<String, dynamic> toJson() => {
        'status': status.name,
        'message': message,
        if (account != null) 'account': account!.toJson(),
      };
}

class _CxQrSessionState {
  final String uuid;
  final String enc;
  final CookieJar jar;
  final Dio dio;

  _CxQrSessionState({
    required this.uuid,
    required this.enc,
    required this.jar,
    required this.dio,
  });
}

/// 纯 Dart 学习通协议客户端
class HeadlessChaoxingClient {
  static const _brand = 'google';
  static const _deviceModel = 'Pixel 9 Pro';
  static const _systemVersion = '16';
  static const _systemHttpAgent =
      'Dalvik/2.1.0 (Linux; U; Android 16; Pixel 9 Pro Build/BP4A.260205.002)';
  static const _cxProductId = '3';
  static const _cxVersion = '6.7.4';
  static const _cxVersionCode = '10940';
  static const _cxApiVersion = '314';

  final HelperStore store;
  final Dio? _baseDio;
  final String _uniqueId;
  late final Map<String, String> _headers;
  final Map<String, _CxQrSessionState> _qrSessions = {};

  HeadlessChaoxingClient(this.store, {Dio? dio})
      : _baseDio = dio,
        _uniqueId = EncryptionUtil.getUniqueId() {
    final userAgentTemp =
        '(device:$_deviceModel) Language/zh_CN com.chaoxing.mobile/ChaoXingStudy_${_cxProductId}_${_cxVersion}_android_phone_${_cxVersionCode}_$_cxApiVersion (@Kalimdor)_$_uniqueId';
    final schild = EncryptionUtil.md5Hash(
      '(schild:${Constant.schildSalt}) $userAgentTemp',
    );
    _headers = {
      'User-Agent': '$_systemHttpAgent (schild:$schild) $userAgentTemp',
      'Accept-Language': 'zh_CN',
      'Connection': 'keep-alive',
      'Accept-Encoding': 'gzip',
      'content-type': 'application/x-www-form-urlencoded',
    };
  }

  Dio _createDio(CookieJar jar) {
    final dio = _baseDio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 15),
            sendTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 20),
          ),
        );
    final client = Dio(dio.options.copyWith(headers: Map.of(_headers)));
    client.httpClientAdapter = dio.httpClientAdapter;
    client.interceptors.add(CookieManager(jar));
    return client;
  }

  Future<Dio> _dioForAccount(HelperAccount account) async {
    final jar = await store.cookieJarFor(account.uid, HelperPlatform.chaoxing);
    return _createDio(jar);
  }

  Map<String, dynamic>? _asJsonMap(dynamic data) {
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String && data.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }

  /// 发起学习通二维码登录：refreshQRCode + 同会话 Cookie 拉取 createqr 图片字节
  Future<CxQrLoginSession> startQrLogin() async {
    final jar = CookieJar();
    final dio = _createDio(jar);

    final refreshResp = await dio.post<dynamic>(
      'https://passport2.chaoxing.com/refreshQRCode',
    );
    final refreshData = _asJsonMap(refreshResp.data);
    final uuid = refreshData?['uuid']?.toString() ?? '';
    final enc = refreshData?['enc']?.toString() ?? '';
    if (uuid.isEmpty || enc.isEmpty) {
      throw StateError('获取学习通登录二维码参数失败');
    }

    final imgResp = await dio.get<dynamic>(
      'https://passport2.chaoxing.com/createqr?uuid=$uuid&fid=-1',
      options: Options(responseType: ResponseType.bytes),
    );
    final rawBytes = imgResp.data;
    final pngBytes = rawBytes is Uint8List
        ? rawBytes
        : Uint8List.fromList((rawBytes as List).cast<int>());

    final sessionId = EncryptionUtil.getUniqueId();
    _qrSessions[sessionId] = _CxQrSessionState(
      uuid: uuid,
      enc: enc,
      jar: jar,
      dio: dio,
    );

    return CxQrLoginSession(
      sessionId: sessionId,
      uuid: uuid,
      enc: enc,
      pngBytes: pngBytes,
    );
  }

  /// 轮询学习通二维码扫码状态，成功后自动拉取用户信息并保存账号与 Cookie
  Future<CxQrPollResult> pollQrLogin(String sessionId) async {
    final session = _qrSessions[sessionId];
    if (session == null) {
      return const CxQrPollResult(
        status: CxQrAuthStatus.expired,
        message: '二维码会话不存在或已过期',
      );
    }

    final resp = await session.dio.post<dynamic>(
      'https://passport2.chaoxing.com/getauthstatus/v2',
      data: {
        'enc': session.enc,
        'uuid': session.uuid,
        'doubleFactorLogin': '0',
        'forbidotherlogin': '0',
      },
    );
    final data = _asJsonMap(resp.data);
    if (data == null) {
      return const CxQrPollResult(
        status: CxQrAuthStatus.failed,
        message: '学习通扫码状态响应异常',
      );
    }

    if (data['status'] == true) {
      final account = await _fetchUserInfo(session.dio);
      if (account == null || account.uid.isEmpty) {
        return const CxQrPollResult(
          status: CxQrAuthStatus.failed,
          message: '扫码成功但获取学习通用户信息失败',
        );
      }

      await _persistSessionCookies(account.uid, session.jar);
      await store.saveAccount(account, setActive: true);
      _qrSessions.remove(sessionId);

      return CxQrPollResult(
        status: CxQrAuthStatus.confirmed,
        message: '登录成功',
        account: account,
      );
    }

    final type = data['type']?.toString() ?? '';
    final mes = data['mes']?.toString() ?? '';
    if (type == '4') {
      return CxQrPollResult(
        status: CxQrAuthStatus.scanned,
        message: mes.isEmpty ? '已扫码，等待手机端确认' : mes,
      );
    }
    if (type == '2') {
      _qrSessions.remove(sessionId);
      return CxQrPollResult(
        status: CxQrAuthStatus.expired,
        message: mes.isEmpty ? '二维码已过期' : mes,
      );
    }
    return CxQrPollResult(
      status: CxQrAuthStatus.pending,
      message: mes.isEmpty ? '等待扫码' : mes,
    );
  }

  Future<void> _persistSessionCookies(String uid, CookieJar jar) async {
    if (jar is! DefaultCookieJar) return;
    final allEntries = <String, List<Cookie>>{};
    for (final domainEntry in jar.domainCookies.entries) {
      final rawDomain = domainEntry.key;
      final cleanDomain =
          rawDomain.startsWith('.') ? rawDomain.substring(1) : rawDomain;
      if (!cleanDomain.endsWith('chaoxing.com')) continue;
      final cookies = <Cookie>[];
      for (final pathEntry in domainEntry.value.entries) {
        for (final cookieEntry in pathEntry.value.entries) {
          cookies.add(cookieEntry.value.cookie);
        }
      }
      if (cookies.isNotEmpty) {
        allEntries.putIfAbsent(cleanDomain, () => []).addAll(cookies);
      }
    }
    for (final entry in allEntries.entries) {
      await store.saveCookies(
        uid,
        Uri.https(entry.key, '/'),
        entry.value,
        platform: HelperPlatform.chaoxing,
      );
    }
  }

  Future<HelperAccount?> _fetchUserInfo(Dio dio) async {
    final deviceId = EncryptionUtil.getUniqueId();
    final deviceInfoPayload = {
      'app_name': 'com.chaoxing.mobile',
      'app_ver': _cxVersion,
      'board': 'caiman',
      'brand': _brand,
      'cdid': deviceId,
      'cdtype': _deviceModel,
      'cpu_ar': 'arm64-v8a,armeabi-v7a,armeabi',
      'device_id': deviceId,
      'dpi': '440',
      'hardware': 'caiman',
      'mediaDrmId': '',
      'oaid': '1004',
      'os_lang': '',
      'os_name': 'REL',
      'os_ver': _systemVersion,
      'platform': 'android',
      'resolution': '1080*2243',
      'time_stamp': DateTime.now().millisecondsSinceEpoch,
    };

    final resp = await dio.post<dynamic>(
      'https://sso.chaoxing.com/apis/login/userLogin4Uname.do',
      data: {
        'data': EncryptionUtil.rsaEncrypt(
          jsonEncode(deviceInfoPayload),
          Constant.rsaKey,
        ),
      },
    );
    final body = _asJsonMap(resp.data);
    if (body == null || body['result'] != 1) return null;

    final msg = _asJsonMap(body['msg']);
    if (msg == null) return null;

    Map<String, dynamic>? decodedDevice;
    final clientId = msg['clientId']?.toString() ?? '';
    if (clientId.isNotEmpty) {
      final decrypted = EncryptionUtil.rsaDecrypt(clientId, Constant.rsaKey);
      if (decrypted.isNotEmpty) {
        decodedDevice = _asJsonMap(decrypted);
      }
    }

    Map<String, String>? imAccount;
    final accountInfo = _asJsonMap(msg['accountInfo']);
    final rawIm = _asJsonMap(accountInfo?['imAccount']);
    final imUid = (rawIm?['username'] ?? rawIm?['userName'] ?? '').toString().trim();
    final imEncPwd = (rawIm?['password'] ?? '').toString();
    if (imUid.isNotEmpty && imEncPwd.isNotEmpty) {
      var decodedPwd = imEncPwd;
      try {
        decodedPwd = EncryptionUtil.desEcbDecrypt(imEncPwd, Constant.imKey);
      } catch (_) {}
      imAccount = {'userName': imUid, 'password': decodedPwd};
    }

    return HelperAccount(
      uid: msg['puid']?.toString() ?? '',
      name: msg['name']?.toString() ?? '未知用户',
      phone: msg['phone']?.toString() ?? '',
      school: msg['schoolname']?.toString() ?? '',
      avatar: msg['pic']?.toString() ?? '',
      platform: HelperPlatform.chaoxing,
      deviceInfo: decodedDevice,
      imAccount: imAccount,
    );
  }

  /// 拉取学习通课程列表（includeInactive=true 时同时纳入未激活/历史班级）
  /// [strict] 为 true 时接口异常（多为登录失效）直接抛错，而不是返回空列表
  Future<List<HelperCourse>> courses(
    HelperAccount account, {
    bool includeInactive = false,
    bool strict = false,
  }) async {
    final dio = await _dioForAccount(account);
    final resp = await dio.get<dynamic>(
      'https://mooc1-api.chaoxing.com/mycourse/backclazzdata?view=json&getTchClazzType=1&mcode=',
    );
    final data = _asJsonMap(resp.data);
    if (data == null || data['result'] != 1) {
      if (strict) {
        final msg = (data?['msg'] ?? data?['errorMsg'] ?? '').toString();
        throw StateError(
          '学习通课程接口返回异常${msg.isEmpty ? '' : '：$msg'}（登录可能已失效）',
        );
      }
      return const [];
    }

    final channelList = data['channelList'];
    if (channelList is! List) return const [];

    final result = <HelperCourse>[];
    for (final raw in channelList) {
      if (raw is! Map) continue;
      final content = raw['content'];
      if (content is! Map) continue;
      final state = content['state'];
      if (!includeInactive && state != 0) continue;
      final courseMap = content['course'];
      if (courseMap is! Map) continue;
      final dataList = courseMap['data'];
      if (dataList is! List || dataList.isEmpty || dataList.first is! Map) {
        continue;
      }
      final courseData = dataList.first as Map;
      result.add(
        HelperCourse(
          courseId: (courseData['id'] ?? '').toString(),
          classId: (content['id'] ?? '').toString(),
          cpi: (content['cpi'] ?? '').toString(),
          name: (courseData['name'] ?? '未知课程').toString(),
          teacher: (courseData['teacherfactor'] ?? '').toString(),
          image: (courseData['imageurl'] ?? '').toString(),
          note: (content['name'] ?? '').toString(),
          platform: HelperPlatform.chaoxing,
        ),
      );
    }
    return result;
  }

  /// 拉取学习通课程活动列表
  Future<List<HelperActivity>> activities(
    HelperAccount account, {
    required String courseId,
    required String classId,
    String cpi = '',
  }) async {
    final dio = await _dioForAccount(account);

    var joinClassTime = '';
    if (cpi.isNotEmpty) {
      final joinResp = await dio.get<dynamic>(
        'https://mooc1-api.chaoxing.com/gas/clazzperson',
        queryParameters: {
          'courseid': courseId,
          'clazzid': classId,
          'userid': account.uid,
          'personid': cpi,
          'view': 'json',
          'fields': 'clazzid,popupagreement,personid,clazzname,createtime',
        },
      );
      final joinMap = _asJsonMap(joinResp.data);
      final dataList = joinMap?['data'];
      if (dataList is List && dataList.isNotEmpty && dataList.first is Map) {
        joinClassTime = (dataList.first as Map)['createtime']?.toString() ?? '';
      }
    }

    final taskParams = <String, String>{
      'courseId': courseId,
      'classId': classId,
      'uid': account.uid,
      'cpi': cpi,
      'joinclasstime': joinClassTime,
    };
    taskParams.addAll(EncryptionUtil.getEncParams(Map.of(taskParams)));

    final results = await Future.wait([
      dio.get<dynamic>(
        'https://mobilelearn.chaoxing.com/ppt/activeAPI/taskactivelist',
        queryParameters: taskParams,
      ),
      dio.get<dynamic>(
        'https://mobilelearn.chaoxing.com/v2/apis/active/student/activelist',
        queryParameters: {
          'fid': '0',
          'courseId': courseId,
          'classId': classId,
          'showNotStartedActive': '0',
          '_': DateTime.now().millisecondsSinceEpoch.toString(),
        },
      ),
    ]);

    final taskData = _asJsonMap(results[0].data);
    final webData = _asJsonMap(results[1].data);
    final activeList = taskData?['activeList'];
    if (activeList is! List) return const [];

    final webList = webData?['data'] is Map
        ? (webData!['data'] as Map)['activeList']
        : null;
    final webMap = <String, Map>{
      if (webList is List)
        for (final item in webList.whereType<Map>())
          item['id'].toString(): item,
    };

    const signTypeNames = {
      0: 'normal',
      2: 'qrCode',
      3: 'pattern',
      4: 'location',
      5: 'code',
    };

    final output = <HelperActivity>[];
    for (final item in activeList.whereType<Map>()) {
      final id = (item['id'] ?? '').toString();
      final type = item['activeType'] is int
          ? item['activeType'] as int
          : int.tryParse(item['activeType']?.toString() ?? '0') ?? 0;
      final status = item['status'] == 1;
      var desc = (item['nameTwo'] ?? '').toString();
      String? signType;

      final webItem = webMap[id];
      if (webItem != null) {
        if (status && desc.isEmpty) {
          desc = (webItem['nameFour'] ?? '').toString();
        }
        final otherId = int.tryParse(webItem['otherId']?.toString() ?? '');
        if (otherId != null) {
          signType = signTypeNames[otherId];
        }
      }

      output.add(
        HelperActivity(
          id: id,
          type: type,
          name: (item['nameOne'] ?? '').toString(),
          description: desc,
          url: (item['url'] ?? '').toString(),
          status: status,
          attendNum: (item['attendNum'] as int?) ?? 0,
          startTime: (item['startTime'] as int?) ?? 0,
          signType: signType,
        ),
      );
    }
    return output;
  }

  /// 解析学习通签到二维码 URL 并为指定账号列表完成签到
  Future<QrSignResult> signInByQrUrl(
    String qrUrl, {
    List<HelperAccount>? accounts,
  }) async {
    final uri = Uri.parse(qrUrl.trim());
    final activeId = uri.queryParameters['id'] ?? '';
    if (activeId.isEmpty) {
      throw ArgumentError('学习通签到链接缺少 id 参数');
    }

    final targetAccounts =
        accounts ?? await store.accountsFor(HelperPlatform.chaoxing);
    if (targetAccounts.isEmpty) {
      return QrSignResult(
        platform: HelperPlatform.chaoxing,
        url: qrUrl,
        activeId: activeId,
        results: const [],
      );
    }

    final probeDio = await _dioForAccount(targetAccounts.first);
    final redirectResp = await probeDio.get<dynamic>(
      qrUrl,
      options: Options(
        followRedirects: false,
        responseType: ResponseType.plain,
        validateStatus: (status) => status != null && status < 400,
      ),
    );
    final locationUrl = redirectResp.headers.value('location') ?? '';
    final locationUri = Uri.tryParse(locationUrl);
    final classId = locationUri?.queryParameters['classId'] ?? '';
    final rcode = Uri.decodeComponent(
      locationUri?.queryParameters['rcode'] ?? '',
    );
    final encMatch = RegExp(r'enc=([^&\s]+)').firstMatch(rcode);
    final enc = encMatch?.group(1) ?? uri.queryParameters['enc'] ?? '';

    if (enc.isEmpty) {
      return QrSignResult(
        platform: HelperPlatform.chaoxing,
        url: qrUrl,
        activeId: activeId,
        results: targetAccounts
            .map(
              (a) => AccountSignResult(
                uid: a.uid,
                name: a.name,
                success: false,
                message: '未解析到签到 enc 参数',
              ),
            )
            .toList(),
      );
    }

    final results = await Future.wait(
      targetAccounts.map((account) async {
        try {
          final dio = await _dioForAccount(account);
          final formData = {
            'enc': enc,
            'name': account.name,
            'activeId': activeId,
            'uid': account.uid,
            'clientip': '',
            'location': '',
            'latitude': '-1',
            'longitude': '-1',
            'fid': '0',
            'appType': '15',
            'deviceCode': EncryptionUtil.getDeviceCode(),
            'vpProbability': '',
            'vpStrategy': '',
            'currentFaceId': '',
            'ifCFP': '0',
            'courseId': '',
            'faceEnc': '',
            if (classId.isNotEmpty) 'classId': classId,
          };

          var resp = await dio.post<dynamic>(
            'https://mobilelearn.chaoxing.com/pptSign/stuSignajax',
            data: formData,
            options: Options(
              headers: {'Referer': qrUrl},
              responseType: ResponseType.plain,
            ),
          );
          var raw = resp.data?.toString().trim() ?? '';
          if (raw.startsWith('validate')) {
            final enc2 = raw.contains('_') ? raw.split('_').skip(1).join('_') : '';
            final validate = await HeadlessCaptchaSolver(dio).solve(
              referer: qrUrl,
            );
            if (validate != null && validate.isNotEmpty) {
              final retryForm = Map<String, dynamic>.from(formData)
                ..['validate'] = validate
                ..['enc2'] = enc2;
              resp = await dio.post<dynamic>(
                'https://mobilelearn.chaoxing.com/pptSign/stuSignajax',
                data: retryForm,
                options: Options(
                  headers: {'Referer': qrUrl},
                  responseType: ResponseType.plain,
                ),
              );
              raw = resp.data?.toString().trim() ?? '';
            }
          }
          final ok = raw == 'success' || raw.contains('已签到');
          final msg = switch (raw) {
            'success' => '签到成功',
            _ when raw.startsWith('validate') => '需要滑动验证码（自动识别未通过）',
            _ => raw.isEmpty ? '签到返回空响应' : raw,
          };
          return AccountSignResult(
            uid: account.uid,
            name: account.name,
            success: ok,
            message: msg,
            raw: raw,
          );
        } catch (e) {
          return AccountSignResult(
            uid: account.uid,
            name: account.name,
            success: false,
            message: '签到请求失败: $e',
          );
        }
      }),
    );

    return QrSignResult(
      platform: HelperPlatform.chaoxing,
      url: qrUrl,
      activeId: activeId,
      results: results,
    );
  }

  /// 扫描课程下未结束的随堂练习，优先使用已有答案或调用 ClassroomAnswer 生成答案
  Future<List<AutoAnswerEvent>> autoAnswerCourseQuizzes(
    HelperAccount account, {
    required String courseId,
    required String classId,
    String cpi = '',
    String apiKey = '',
    bool autoSubmit = false,
    ClassroomAnswer? answerClient,
  }) async {
    final dio = await _dioForAccount(account);
    final acts = await activities(
      account,
      courseId: courseId,
      classId: classId,
      cpi: cpi,
    );
    final activeQuizzes = acts
        .where((a) => a.type == 42 && a.status && a.url.isNotEmpty)
        .toList();

    final events = <AutoAnswerEvent>[];
    final llm = answerClient ?? (apiKey.trim().isNotEmpty ? ClassroomAnswer() : null);
    final shouldCloseLlm = answerClient == null && llm != null;

    try {
      for (final quiz in activeQuizzes) {
        final pageResp = await dio.get<dynamic>(
          quiz.url,
          options: Options(responseType: ResponseType.plain),
        );
        final htmlText = pageResp.data?.toString() ?? '';
        final match = RegExp(
          r'(?:questionList|quizList)\s*=\s*(\[.*?\]);',
        ).firstMatch(htmlText);
        if (match == null) continue;

        final decoded = jsonDecode(match.group(1)!);
        if (decoded is! List || decoded.isEmpty) continue;

        final quizList = decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        if (quizList.every((q) => q['studentAnswer'] != null)) {
          continue;
        }

        final quizEvents = <AutoAnswerEvent>[];
        for (final q in quizList) {
          q['personAnswer'] ??= <String, dynamic>{};
          final qId = (q['id'] ?? quiz.id).toString();
          final qType = q['type'] as int? ?? 0;
          final qTitle = classroomPlainText(q['content'] ?? q['title'] ?? '');
          var filled = _tryFillBuiltinAnswer(q, qType);

          if (filled.isEmpty && llm != null && apiKey.trim().isNotEmpty) {
            final prompt = _formatChaoxingQuestion(q, qTitle);
            final aiRaw = await llm.generate(apiKey: apiKey, input: prompt);
            filled = _applyAiAnswer(q, qType, aiRaw);
          }

          quizEvents.add(
            AutoAnswerEvent(
              problemId: qId,
              question: qTitle.isEmpty ? quiz.name : qTitle,
              answer: filled,
              submitted: false,
              message: filled.isEmpty ? '未生成有效答案' : '已生成答案草稿',
            ),
          );
        }

        if (autoSubmit && quizEvents.every((e) => e.answer.isNotEmpty)) {
          final statusResp = await dio.post<dynamic>(
            'https://mobilelearn.chaoxing.com/pptTestPaperStu/checkActiveStatus',
            data: {
              'classId': classId,
              'activePrimaryId': quiz.id,
              'appType': '15',
            },
          );
          final statusMap = _asJsonMap(statusResp.data);
          final isOpen = statusMap == null || statusMap['status'] == 1;

          if (isOpen) {
            final submitResp = await dio.post<dynamic>(
              'https://mobilelearn.chaoxing.com/v2/apis/studentQuestion/doQuestionAnswering',
              queryParameters: {
                'activeId': quiz.id,
                'courseId': courseId,
                'classId': classId,
                'DB_STRATEGY': 'PRIMARY_KEY',
                'STRATEGY_PARA': 'activeId',
              },
              data: jsonEncode(quizList),
              options: Options(headers: {'Content-Type': 'application/json'}),
            );
            final submitMap = _asJsonMap(submitResp.data);
            final ok = submitMap?['result'] == 1;
            final msg = ok
                ? '提交成功'
                : (submitMap?['errorMsg']?.toString() ?? '提交失败');
            for (final ev in quizEvents) {
              events.add(
                AutoAnswerEvent(
                  problemId: ev.problemId,
                  question: ev.question,
                  answer: ev.answer,
                  submitted: ok,
                  message: msg,
                  time: ev.time,
                ),
              );
            }
            continue;
          }
        }

        events.addAll(quizEvents);
      }
    } finally {
      if (shouldCloseLlm) llm.close();
    }

    return events;
  }

  String _tryFillBuiltinAnswer(Map<String, dynamic> q, int qType) {
    final answers = q['answer'];
    if (answers is! List || answers.isEmpty) return '';
    final personAnswer = q['personAnswer'] as Map<String, dynamic>;

    if (qType == 0 || qType == 3 || qType == 16) {
      final correct = answers
          .whereType<Map>()
          .where((o) => o['isanswer'] == true)
          .firstOrNull;
      if (correct == null) return '';
      final name = (correct['name'] ?? '').toString();
      personAnswer['myoption'] = name;
      return name;
    }
    if (qType == 1) {
      final corrects = answers
          .whereType<Map>()
          .where((o) => o['isanswer'] == true)
          .map((o) => (o['name'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toList();
      if (corrects.isEmpty) return '';
      final joined = corrects.join('');
      personAnswer['myoption'] = joined;
      return joined;
    }
    if (qType == 2 || qType == 9 || qType == 10) {
      final blanks = answers
          .whereType<Map>()
          .map((o) => {'content': (o['content'] ?? '').toString()})
          .toList();
      if (blanks.every((b) => (b['content'] ?? '').isEmpty)) return '';
      personAnswer['blankAnswer'] = blanks;
      return blanks.map((b) => b['content']).join(' | ');
    }
    return '';
  }

  String _formatChaoxingQuestion(Map<String, dynamic> q, String title) {
    final buf = StringBuffer(title);
    final options = q['answer'];
    if (options is List) {
      for (final opt in options.whereType<Map>()) {
        final name = (opt['name'] ?? '').toString();
        final content = classroomPlainText(opt['content'] ?? '');
        if (name.isNotEmpty || content.isNotEmpty) {
          buf.writeln();
          buf.write('$name. $content');
        }
      }
    }
    return buf.toString();
  }

  String _applyAiAnswer(Map<String, dynamic> q, int qType, String aiText) {
    final personAnswer = q['personAnswer'] as Map<String, dynamic>;
    if (qType == 0 || qType == 3 || qType == 16) {
      final m = RegExp(r'\b([A-H])\b').firstMatch(aiText.toUpperCase());
      final ans = m?.group(1) ?? '';
      if (ans.isNotEmpty) personAnswer['myoption'] = ans;
      return ans;
    }
    if (qType == 1) {
      final letters = RegExp(r'\b([A-H]+)\b')
          .allMatches(aiText.toUpperCase())
          .map((m) => m.group(1)!)
          .join('');
      final unique = letters.split('').toSet().toList()..sort();
      final ans = unique.join('');
      if (ans.isNotEmpty) personAnswer['myoption'] = ans;
      return ans;
    }
    personAnswer['content'] = aiText;
    return aiText;
  }

  static String _signTypeNameFromOtherId(int otherId) => switch (otherId) {
    2 => 'qrCode',
    3 => 'pattern',
    4 => 'location',
    5 => 'code',
    _ => 'normal',
  };

  /// 查询签到活动元数据（签到类型、验证码开关、人脸开关、指定地点）
  Future<ChaoxingActiveDetail?> activeDetail(
    HelperAccount account,
    String activeId,
  ) async {
    final dio = await _dioForAccount(account);
    final resp = await dio.get<dynamic>(
      'https://mobilelearn.chaoxing.com/v2/apis/active/getPPTActiveInfo',
      queryParameters: {'activeId': activeId},
    );
    final body = _asJsonMap(resp.data);
    if (body?['result'] != 1) return null;
    final data = _asJsonMap(body?['data']);
    if (data == null) return null;

    final otherId = int.tryParse('${data['otherId'] ?? 0}') ?? 0;
    return ChaoxingActiveDetail(
      activeId: activeId,
      otherId: otherId,
      signType: _signTypeNameFromOtherId(otherId),
      needCaptcha: data['showVCode'] == 1,
      needFace: data['openCheckFaceFlag'] == 1,
      needPhoto: data['ifphoto'] == 1,
      locationText: (data['locationText'] ?? '').toString().trim(),
      locationRange: (data['locationRange'] ?? '').toString().trim(),
      endTimeMs: int.tryParse('${data['endtime'] ?? data['endTime'] ?? ''}'),
    );
  }

  /// 查询当前账号在某个签到活动上的服务端参与状态
  Future<int?> attendStatus(HelperAccount account, String activeId) async {
    final dio = await _dioForAccount(account);
    final resp = await dio.get<dynamic>(
      'https://mobilelearn.chaoxing.com/v2/apis/sign/getAttendInfo',
      queryParameters: {'activeId': activeId, 'moreClassAttendEnc': ''},
    );
    final body = _asJsonMap(resp.data);
    final data = _asJsonMap(body?['data']);
    if (data == null) return null;
    return int.tryParse('${data['status'] ?? ''}');
  }

  String _buildLocationResultJson(
    HelperAccount account,
    String address,
    double lat,
    double lng,
  ) {
    final ts = DateTime.now().millisecondsSinceEpoch.toString();
    final cxcid = (account.deviceInfo?['cid'] ?? '').toString();
    final sc = (account.deviceInfo?['sc'] ?? '').toString();
    final signConfig = {
      'data': '{"latitude":$lat,"longitude":$lng,"address":"$address"}',
      'cxtime': ts,
      'cxcid': cxcid,
    };
    final keys = signConfig.keys.toList()..sort();
    final buf = StringBuffer();
    for (final k in keys) {
      buf.write('$k${signConfig[k]}');
    }
    buf.write(sc);
    final signToken = EncryptionUtil.md5Hash(buf.toString());
    return jsonEncode({
      'result': 1,
      'latitude': lat,
      'longitude': lng,
      'mockData': {'strategy': 0, 'probability': -1},
      'locType': 161,
      'address': address,
      'signConfig': {
        'signToken': signToken,
        'cxcid': cxcid,
        'cxtime': ts,
      },
    });
  }

  /// 统一无头学习通签到编排（支持普通 / 位置 / 手势 / 签到码 / 二维码）：
  /// 集成：位置记忆+主次地点回退+可选三角定位、滑块白化模型静默识别、本机人脸底图+环境异常去人脸兜底。
  Future<ChaoxingSignOutcome> signActivity(
    HelperAccount account, {
    required String activeId,
    String courseId = '',
    String activeUrl = '',
    String? knownSignType,
    String signCode = '',
    String qrEnc = '',
    GeoPoint? preferredLocation,
    GeoPoint? primaryLocation,
    GeoPoint? secondaryLocation,
    bool triangulationEnabled = false,
    bool isAutoTrigger = false,
    Map<String, DateTime>? probeCooldowns,
    GeoService? geoService,
    String txMapKey = '',
    String amapKey = '',
    String localFacePath = '',
    String photoPath = '',
  }) async {
    final dio = await _dioForAccount(account);
    final detail = await activeDetail(account, activeId);
    final attend = await attendStatus(account, activeId);

    if (attend == 1 || attend == 2) {
      return const ChaoxingSignOutcome(
        ok: true,
        status: 'already',
        detail: '服务器已记录签到',
      );
    }
    if (attend == 11) {
      return const ChaoxingSignOutcome(
        ok: false,
        status: 'ended',
        detail: '签到已过期',
      );
    }

    final signType = detail?.signType ?? knownSignType ?? 'normal';
    if (signType == 'pattern' && signCode.trim().isEmpty) {
      return const ChaoxingSignOutcome(
        ok: false,
        status: 'need_action',
        detail: '需要手势图案',
        needs: ['手势'],
      );
    }
    if (signType == 'code' && signCode.trim().isEmpty) {
      return const ChaoxingSignOutcome(
        ok: false,
        status: 'need_action',
        detail: '需要签到码',
        needs: ['签到码'],
      );
    }
    if (signType == 'qrCode' && qrEnc.trim().isEmpty) {
      return const ChaoxingSignOutcome(
        ok: false,
        status: 'need_action',
        detail: '需要现场扫描或截取二维码',
        needs: ['二维码'],
      );
    }

    final needPhoto = detail?.needPhoto ?? false;
    var objectId = '';
    if (needPhoto) {
      final src = photoPath.trim().isNotEmpty ? photoPath.trim() : localFacePath;
      if (src.isEmpty) {
        return const ChaoxingSignOutcome(
          ok: false,
          status: 'need_action',
          detail: '需要现场拍照或设置照片',
          needs: ['照片'],
        );
      }
      objectId = (await ChaoxingFaceService.uploadImage(dio, account.uid, src)) ?? '';
      if (objectId.isEmpty) {
        return const ChaoxingSignOutcome(
          ok: false,
          status: 'need_action',
          detail: '上传签到照片失败，请人工处理',
          needs: ['照片'],
        );
      }
    }

    var faceId = '';
    var faceEnc = '';
    if (detail?.needFace == true) {
      faceId = (await ChaoxingFaceService.getFaceId(
            dio,
            account.uid,
            localFacePath: localFacePath,
          )) ??
          '';
      if (faceId.isNotEmpty) {
        final cid = (account.deviceInfo?['cid'] ?? '').toString();
        final sc = (account.deviceInfo?['sc'] ?? '').toString();
        faceEnc = (await ChaoxingFaceService.getFaceEnc(
              dio,
              activeId: activeId,
              faceId: faceId,
              cid: cid,
              sc: sc,
            )) ??
            '';
      }
      if (faceId.isEmpty || faceEnc.isEmpty) {
        return const ChaoxingSignOutcome(
          ok: false,
          status: 'need_action',
          detail: '需要人脸核验（请设置本机人脸底图或手动人脸签到）',
          needs: ['人脸'],
        );
      }
    }

    final referer = activeUrl.isNotEmpty
        ? activeUrl
        : 'https://mobilelearn.chaoxing.com/widget/sign/e?id=$activeId';

    var validate = '';
    if (detail?.needCaptcha == true && signType != 'qrCode') {
      validate = (await HeadlessCaptchaSolver(dio).solve(referer: referer)) ?? '';
      if (validate.isEmpty) {
        return const ChaoxingSignOutcome(
          ok: false,
          status: 'need_action',
          detail: '滑块验证码自动识别失败，需要人工验证',
          needs: ['验证码'],
        );
      }
    }

    var currentFaceId = faceId;
    var currentFaceEnc = faceEnc;
    var currentValidate = validate;
    var currentEnc2 = '';

    Future<String?> postSign({
      double? lat,
      double? lng,
      String address = '',
    }) async {
      final base = <String, dynamic>{
        'activeId': activeId,
        'courseId': courseId,
        'uid': account.uid,
        'clientip': '',
        'latitude': lat != null ? lat.toStringAsFixed(6) : '-1',
        'longitude': lng != null ? lng.toStringAsFixed(6) : '-1',
        'appType': '15',
        'fid': '0',
        'name': account.name,
        'deviceCode': EncryptionUtil.getDeviceCode(),
        if (currentValidate.isNotEmpty) 'validate': currentValidate,
        if (currentEnc2.isNotEmpty) 'enc2': currentEnc2,
      };

      if (signType == 'normal' &&
          objectId.isEmpty &&
          lat == null &&
          currentFaceId.isEmpty) {
        final resp = await dio.get<dynamic>(
          'https://mobilelearn.chaoxing.com/pptSign/stuSignajax',
          queryParameters: base.map((k, v) => MapEntry(k, '$v')),
          options: Options(
            headers: {'Referer': referer},
            responseType: ResponseType.plain,
          ),
        );
        return resp.data?.toString().trim();
      }

      if (objectId.isNotEmpty) base['objectId'] = objectId;
      if (signCode.isNotEmpty) base['signCode'] = signCode;
      if (signType == 'qrCode' && qrEnc.isNotEmpty) base['enc'] = qrEnc;
      if (lat != null && lng != null) {
        base['address'] = address;
        base['ifTiJiao'] = '1';
        base['vpProbability'] = '-1';
        base['vpStrategy'] = '';
        base['locationResult'] =
            _buildLocationResultJson(account, address, lat, lng);
      }
      if (currentFaceId.isNotEmpty && currentFaceEnc.isNotEmpty) {
        base['currentFaceId'] = currentFaceId;
        base['ifCFP'] = '1';
        base['faceEnc'] = currentFaceEnc;
      }

      final resp = await dio.post<dynamic>(
        'https://mobilelearn.chaoxing.com/pptSign/stuSignajax',
        data: base,
        options: Options(
          headers: {'Referer': referer},
          responseType: ResponseType.plain,
        ),
      );
      return resp.data?.toString().trim();
    }

    Future<ChaoxingSignOutcome> runOnce() async {
      if (signType == 'location') {
        final locOutcome = await executeLocationSign(
          courseId: courseId,
          teacherPlace: detail?.locationText ?? '',
          submit: (lat, lng, addr) =>
              postSign(lat: lat, lng: lng, address: addr),
          preferredLocation: preferredLocation,
          primaryLocation: primaryLocation,
          secondaryLocation: secondaryLocation,
          triangulationEnabled: triangulationEnabled,
          isAutoTrigger: isAutoTrigger,
          probeCooldowns: probeCooldowns,
          geoService: geoService,
          txMapKey: txMapKey,
          amapKey: amapKey,
        );
        if (locOutcome.ok) {
          final hasCoords =
              locOutcome.usedLat != null && locOutcome.usedLng != null;
          return ChaoxingSignOutcome(
            ok: true,
            status: 'signed',
            detail: locOutcome.message,
            calibrated: locOutcome.calibrated,
            usedLocation: hasCoords
                ? GeoPoint(
                    address: locOutcome.usedAddress ?? '',
                    lat: locOutcome.usedLat!,
                    lng: locOutcome.usedLng!,
                  )
                : null,
          );
        }
        return _classifyRawSignMessage(locOutcome.message);
      }

      final raw = await postSign();
      return _classifyRawSignMessage(raw ?? '');
    }

    var outcome = await runOnce();

    // 遇到 validate_<enc2>（如二维码开启滑块校验）时自动静默求解并重试一次
    if (!outcome.ok && outcome.needs.contains('验证码')) {
      final enc2Match = RegExp(r'validate_([^\s]+)').firstMatch(outcome.detail);
      if (enc2Match != null) currentEnc2 = enc2Match.group(1)!;
      final solved = await HeadlessCaptchaSolver(dio).solve(referer: referer);
      if (solved != null && solved.isNotEmpty) {
        currentValidate = solved;
        outcome = await runOnce();
      }
    }

    // 带人脸提交仍被判「环境异常」时，清空人脸参数重交一次兜底
    if (!outcome.ok &&
        currentFaceId.isNotEmpty &&
        outcome.detail.contains('环境异常')) {
      currentFaceId = '';
      currentFaceEnc = '';
      outcome = await runOnce();
    }

    return outcome;
  }

  ChaoxingSignOutcome _classifyRawSignMessage(String msg) {
    final s = msg.trim();
    if (isChaoxingSignSuccess(s)) {
      return ChaoxingSignOutcome(
        ok: true,
        status: s == 'success' ? 'signed' : 'already',
        detail: s == 'success' ? '签到成功' : s,
      );
    }
    if (s.startsWith('validate')) {
      return ChaoxingSignOutcome(
        ok: false,
        status: 'need_action',
        detail: s,
        needs: const ['验证码'],
      );
    }
    if (s.contains('需先配置签到坐标') || s.contains('限制位置')) {
      return ChaoxingSignOutcome(
        ok: false,
        status: 'need_action',
        detail: s,
        needs: const ['位置'],
      );
    }
    if (s.contains('已结束') ||
        s.contains('已过截止时间') ||
        s.contains('已关闭') ||
        s.contains('活动不存在') ||
        s == 'success2') {
      return ChaoxingSignOutcome(
        ok: false,
        status: 'ended',
        detail: s.isEmpty ? '签到已结束' : s,
      );
    }
    return ChaoxingSignOutcome(
      ok: false,
      status: 'failed',
      detail: s.isEmpty ? '签到无响应' : s,
    );
  }
}
