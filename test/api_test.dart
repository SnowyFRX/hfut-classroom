import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/hfut_api.dart';

void main() {
  test(
    'restoring business session restores required cookies as well as token',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final origin = 'http://127.0.0.1:${server.port}';
      server.listen((request) async {
        expect(request.uri.path, '/api/login/info');
        expect(request.headers.value('Token'), 'saved-token');
        expect(
          request.cookies.where((c) => c.name == 'JSESSIONID').single.value,
          'saved-token',
        );
        expect(
          request.cookies.where((c) => c.name == 'Token').single.value,
          'saved-token',
        );
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'success': true,
            'data': {'name': 'Fixture'},
          }),
        );
        await request.response.close();
      });
      final api = HfutApi(AppSettings(liveBase: origin));
      try {
        await api.restoreToken('saved-token');
        expect(api.authenticated, isTrue);
      } finally {
        api.close();
        await server.close(force: true);
      }
    },
  );
  test(
    'normal CAS flow encrypts password, exchanges business token and fetches every page',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final origin = 'http://127.0.0.1:${server.port}';
      final pages = <int>[];
      String receivedPassword = '';
      final subscription = server.listen((request) async {
        final response = request.response;
        dynamic result;
        switch (request.uri.path) {
          case '/cas/login':
            if (request.method == 'GET') {
              response.headers.contentType = ContentType.html;
              response.write(
                '<form><input type="hidden" name="execution" value="test-execution"></form>',
              );
            } else {
              final form = Uri.splitQueryString(
                await utf8.decoder.bind(request).join(),
              );
              receivedPassword = form['password'] ?? '';
              expect(form.containsKey('capcha'), isFalse);
              response.statusCode = 302;
              response.headers.set(
                'location',
                '$origin/sso?token=landing-token',
              );
            }
          case '/cas/checkInitParams':
            response.headers.add(
              'set-cookie',
              'LOGIN_FLAVORING=0123456789abcdef; Path=/cas',
            );
            result = {'vercode': true, 'dynamicVercode': false};
          case '/cas/vercode':
            response.add(
              base64Decode(
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jYxkAAAAASUVORK5CYII=',
              ),
            );
          case '/cas/policy/checkUserIdenty':
            expect(request.uri.queryParameters.containsKey('capcha'), isFalse);
            result = {
              'code': 1,
              'data': {'username': 'test-user'},
            };
          case '/sso':
            response.headers.contentType = ContentType.html;
            response.write('<html>SSO</html>');
          case '/api/login':
            expect(request.headers.value('Token'), 'landing-token');
            result = {
              'success': true,
              'data': {
                'token': 'business-token',
                'userInfo': {'name': 'Test'},
              },
            };
          case '/api/c/live/list':
            expect(request.headers.value('Token'), 'business-token');
            final body =
                jsonDecode(await utf8.decoder.bind(request).join()) as Map;
            final page = body['pageNo'] as int;
            pages.add(page);
            result = {
              'success': true,
              'data': {
                'count': 125,
                'list': List.generate(
                  page == 1 ? 120 : 5,
                  (i) => {
                    'id': '${(page - 1) * 120 + i}',
                    'name': '测试课程',
                    'status': 3,
                  },
                ),
              },
            };
          default:
            response.statusCode = 404;
        }
        if (result != null) {
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode(result));
        }
        await response.close();
      });
      final api = HfutApi(
        AppSettings(
          casBase: origin,
          liveBase: origin,
          ssoService: '$origin/sso',
        ),
      );
      addTearDown(() async {
        api.close();
        await subscription.cancel();
        await server.close(force: true);
      });
      await api.prepareLogin();
      // CLI commands run in separate processes: preserve hidden fields and CAS
      // salt/cookies in an encrypted snapshot, then restore into a fresh client.
      final snapshot = await api.exportLoginChallenge();
      final restored = HfutApi(
        AppSettings(
          casBase: origin,
          liveBase: origin,
          ssoService: '$origin/sso',
        ),
      );
      await restored.importLoginChallenge(snapshot);
      await restored.login('test-user', 'test-password');
      expect(restored.authenticated, isTrue);
      expect(restored.mediaHeaders(origin)['Token'], 'business-token');
      expect(
        restored.mediaHeaders(origin.replaceFirst('http:', 'https:')),
        isEmpty,
      );
      restored.close();
      await api.login('test-user', 'test123');
      expect(receivedPassword, 'wimqsozORw4JqtZqxZ+NkQ==');
      expect(api.authenticated, isTrue);
      expect(await api.courses(), hasLength(125));
      expect(pages, [1, 2]);
      expect(api.mediaHeaders('http://different.example/video.mp4'), isEmpty);
    },
  );
  test(
    'business error must not be reported as an empty successful course list',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({'success': false, 'code': 401, 'msg': '会话失效'}),
        );
        await request.response.close();
      });
      final api = HfutApi(
        AppSettings(liveBase: 'http://127.0.0.1:${server.port}'),
      );
      addTearDown(() async {
        api.close();
        await subscription.cancel();
        await server.close(force: true);
      });
      await expectLater(
        api.courses(),
        throwsA(
          isA<ApiException>().having((e) => e.needsLogin, 'needsLogin', isTrue),
        ),
      );
    },
  );
}
