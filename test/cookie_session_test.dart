import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/course_helper/models/user.dart';
import 'package:hfut_live/course_helper/platform.dart';
import 'package:hfut_live/course_helper/push/rain_classroom_push.dart';
import 'package:hfut_live/course_helper/session/account.dart';
import 'package:hfut_live/course_helper/session/cookie.dart';
import 'package:hfut_live/course_helper/utils/storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CapturingRequestHandler extends RequestInterceptorHandler {
  RequestOptions? forwardedOptions;

  @override
  void next(RequestOptions requestOptions) {
    forwardedOptions = requestOptions;
  }
}

class _CapturingResponseHandler extends ResponseInterceptorHandler {
  Response? forwardedResponse;

  @override
  void next(Response response) {
    forwardedResponse = response;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const cxUid = 'cx_user_1';
  const rcUid = 'rc_user_1';
  const rcUidOther = 'rc_user_2';

  setUpAll(() {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      return Directory.systemTemp.path;
    });
  });

  setUp(() async {
    await CookieManager.resetForTest();
    CookieManager.accountsRefresher = null;
    RainClassroomPushService().resetForTest();
  });

  test('domainUriForPlatform returns expected URIs for each platform', () {
    expect(
      CookieManager.domainUriForPlatform(PlatformType.chaoxing).toString(),
      'https://.chaoxing.com',
    );
    expect(
      CookieManager.domainUriForPlatform(
        PlatformType.rainClassroom,
        server: RainClassroomServerType.changjiang,
      ).toString(),
      'https://changjiang.yuketang.cn',
    );
    expect(
      CookieManager.domainUriForPlatform(
        PlatformType.rainClassroom,
        server: RainClassroomServerType.pro,
      ).toString(),
      'https://pro.yuketang.cn',
    );
  });

  test(
    'when global platform is chaoxing, preloaded rainClassroom cookies bind to yuketang domain and inject auth headers',
    () async {
      final futureExpires =
          DateTime.now().toUtc().add(const Duration(days: 7)).toIso8601String();
      final expiredTime = DateTime.now()
          .toUtc()
          .subtract(const Duration(days: 1))
          .toIso8601String();

      SharedPreferences.setMockInitialValues({
        'current_platform': 'chaoxing',
        'current_server': 'yuketang',
        'chaoxing_current_session': cxUid,
        'rainclassroom_current_session': rcUid,
        'chaoxing_accounts': json.encode([
          User(
            name: '学习通同学',
            avatar: '',
            phone: '13800000001',
            uid: cxUid,
            school: 'HFUT',
            platform: 'chaoxing',
          ).toJson(),
        ]),
        'rainclassroom_accounts': json.encode([
          User(
            name: '雨课堂同学',
            avatar: '',
            phone: '13800000002',
            uid: rcUid,
            school: 'HFUT',
            platform: 'rainClassroom',
          ).toJson(),
        ]),
        'cookies_$rcUid': json.encode([
          {
            'name': 'sessionid',
            'value': 'rc_session_abc',
            'domain': null,
            'path': '/',
            'secure': true,
            'httpOnly': true,
            'expires': futureExpires,
            'originHost': 'changjiang.yuketang.cn',
          },
          {
            'name': 'csrftoken',
            'value': 'rc_csrf_xyz',
            'domain': null,
            'path': '/',
            'secure': false,
            'httpOnly': false,
            'expires': futureExpires,
            'originHost': 'changjiang.yuketang.cn',
          },
          {
            'name': 'stale_cookie',
            'value': 'should_not_load',
            'domain': null,
            'path': '/',
            'secure': false,
            'httpOnly': false,
            'expires': expiredTime,
            'originHost': 'changjiang.yuketang.cn',
          },
        ]),
      });

      await StorageManager.initialize();
      await PlatformManager().initialize();
      await AccountManager.initialize();
      await CookieManager.initialize();

      expect(PlatformManager().isChaoxing, isTrue);

      final interceptor = CookieInterceptor();
      final options = RequestOptions(
        path: 'https://changjiang.yuketang.cn/v/course_meta/user_info',
        extra: {'userId': rcUid},
      );
      final handler = _CapturingRequestHandler();

      interceptor.onRequest(options, handler);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final forwarded = handler.forwardedOptions;
      expect(forwarded, isNotNull);
      final cookieHeader = forwarded!.headers['Cookie'] as String?;
      expect(cookieHeader, isNotNull);
      expect(cookieHeader, contains('sessionid=rc_session_abc'));
      expect(cookieHeader, contains('csrftoken=rc_csrf_xyz'));
      expect(cookieHeader, isNot(contains('stale_cookie')));
      expect(forwarded.headers['x-csrftoken'], 'rc_csrf_xyz');
      expect(forwarded.headers['x-uid'], rcUid);
      expect(forwarded.headers['sessionid'], 'rc_session_abc');
    },
  );

  test(
    'when global platform is chaoxing, rainClassroom Set-Cookie response merges and persists cookies instead of clearing prefs',
    () async {
      final futureExpires =
          DateTime.now().toUtc().add(const Duration(days: 7)).toIso8601String();

      SharedPreferences.setMockInitialValues({
        'current_platform': 'chaoxing',
        'current_server': 'yuketang',
        'chaoxing_current_session': cxUid,
        'rainclassroom_current_session': rcUid,
        'chaoxing_accounts': json.encode([
          User(
            name: '学习通同学',
            avatar: '',
            phone: '13800000001',
            uid: cxUid,
            school: 'HFUT',
            platform: 'chaoxing',
          ).toJson(),
        ]),
        'rainclassroom_accounts': json.encode([
          User(
            name: '雨课堂同学',
            avatar: '',
            phone: '13800000002',
            uid: rcUid,
            school: 'HFUT',
            platform: 'rainClassroom',
          ).toJson(),
        ]),
        'cookies_$rcUid': json.encode([
          {
            'name': 'sessionid',
            'value': 'rc_session_keep',
            'domain': null,
            'path': '/',
            'secure': true,
            'httpOnly': true,
            'expires': futureExpires,
            'originHost': 'changjiang.yuketang.cn',
          },
          {
            'name': 'csrftoken',
            'value': 'old_csrf',
            'domain': null,
            'path': '/',
            'secure': false,
            'httpOnly': false,
            'expires': futureExpires,
            'originHost': 'changjiang.yuketang.cn',
          },
        ]),
      });

      await StorageManager.initialize();
      await PlatformManager().initialize();
      await AccountManager.initialize();
      await CookieManager.initialize();

      expect(PlatformManager().isChaoxing, isTrue);

      final interceptor = CookieInterceptor();
      final reqOptions = RequestOptions(
        path: 'https://changjiang.yuketang.cn/v/course_meta/user_info',
        extra: {'userId': rcUid},
      );
      final response = Response(
        requestOptions: reqOptions,
        statusCode: 200,
        headers: Headers.fromMap({
          'set-cookie': [
            'csrftoken=new_csrf_789; Path=/; Max-Age=604800',
          ],
        }),
      );
      final respHandler = _CapturingResponseHandler();

      interceptor.onResponse(response, respHandler);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(respHandler.forwardedResponse, isNotNull);

      final savedJson = StorageManager.prefs.getString('cookies_$rcUid');
      expect(savedJson, isNotNull);
      final savedList =
          (json.decode(savedJson!) as List<dynamic>).cast<Map<String, dynamic>>();
      expect(savedList, isNotEmpty);

      final byName = {
        for (final item in savedList) item['name'] as String: item,
      };
      expect(byName['sessionid']?['value'], 'rc_session_keep');
      expect(byName['csrftoken']?['value'], 'new_csrf_789');
      expect(byName['csrftoken']?['expires'], isNotNull);
      expect(byName['csrftoken']?['originHost'], 'changjiang.yuketang.cn');
    },
  );

  test(
    'RainClassroomPushService keep-alive marks expired rc account invalid without overwriting other accounts',
    () async {
      SharedPreferences.setMockInitialValues({
        'current_platform': 'chaoxing',
        'rainclassroom_current_session': rcUid,
        'rainclassroom_accounts': json.encode([
          User(
            name: '雨课堂1',
            avatar: '',
            phone: '13800000002',
            uid: rcUid,
            school: 'HFUT',
            platform: 'rainClassroom',
            status: true,
          ).toJson(),
          User(
            name: '雨课堂2',
            avatar: '',
            phone: '13800000003',
            uid: rcUidOther,
            school: 'HFUT',
            platform: 'rainClassroom',
            status: true,
          ).toJson(),
        ]),
      });

      await StorageManager.initialize();
      await PlatformManager().initialize();
      await AccountManager.initialize();

      final pushService = RainClassroomPushService();
      pushService.sessionKeepAliveChecker = (_) async => null;

      await pushService.keepAliveOnceForTest();

      final updatedJson =
          StorageManager.prefs.getString('rainclassroom_accounts');
      expect(updatedJson, isNotNull);
      final updatedList = (json.decode(updatedJson!) as List<dynamic>)
          .map((e) => User.fromJson(e as Map<String, dynamic>))
          .toList();

      final user1 = updatedList.firstWhere((u) => u.uid == rcUid);
      final user2 = updatedList.firstWhere((u) => u.uid == rcUidOther);
      expect(user1.status, isFalse);
      expect(user2.status, isTrue);
    },
  );
}
