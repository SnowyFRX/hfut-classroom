import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:hfut_live/models/course.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

/// Runs the compiled executable and its detached workers against local media and
/// a private mock server. It never reads the desktop profile or calls paid ASR.
Future<void> main(List<String> arguments) async {
  if (arguments.length != 3) {
    throw ArgumentError('verify_cli.dart <cli.exe> <fixture.mp4> <output-dir>');
  }
  final executable = p.absolute(arguments[0]);
  final fixture = File(p.absolute(arguments[1]));
  final root = Directory(
    p.join(
      p.absolute(arguments[2]),
      'run-${DateTime.now().microsecondsSinceEpoch}',
    ),
  );
  await root.create(recursive: true);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final origin = 'http://127.0.0.1:${server.port}';
  final checked = <String>[];
  void check(bool condition, String message) {
    if (!condition) throw StateError(message);
  }

  final tokensSeen = <String>[];
  var casCompleted = false;
  var slow = false;
  final subscription = server.listen((request) async {
    final response = request.response;
    try {
      dynamic data;
      final path = request.uri.path;
      if (path == '/cas/login') {
        if (request.method == 'GET') {
          response.headers.contentType = ContentType.html;
          response.write(
            '<form><input type="hidden" name="execution" value="fixture-execution"></form>',
          );
        } else {
          final form = Uri.splitQueryString(
            await utf8.decoder.bind(request).join(),
          );
          check(
            form['execution'] == 'fixture-execution',
            'CAS hidden fields did not survive process boundary',
          );
          check(form['capcha'] == '1234', 'CAS captcha missing');
          check(
            form['password'] != 'fixture-password',
            'CAS plaintext password was sent',
          );
          casCompleted = true;
          response.statusCode = 302;
          response.headers.set(
            'location',
            '$origin/sso?token=fixture-landing-token',
          );
        }
      } else if (path == '/cas/checkInitParams') {
        response.headers.add(
          'set-cookie',
          'LOGIN_FLAVORING=0123456789abcdef; Path=/cas',
        );
        data = {'vercode': true, 'dynamicVercode': false};
      } else if (path == '/cas/vercode') {
        response.headers.contentType = ContentType('image', 'png');
        response.add(image.encodePng(image.Image(width: 2, height: 2)));
      } else if (path == '/cas/policy/checkUserIdenty') {
        check(
          request.cookies.any((c) => c.name == 'LOGIN_FLAVORING'),
          'CAS cookies not restored',
        );
        data = {
          'code': 1,
          'data': {'username': 'fixture-user'},
        };
      } else if (path == '/sso') {
        response.write('<html>Fixture</html>');
      } else if (path == '/api/login') {
        data = {
          'success': true,
          'data': {
            'token': 'fixture-business-token',
            'userInfo': {'name': 'Fixture'},
          },
        };
      } else if (path.startsWith('/api/')) {
        check(
          request.headers.value('Token') == 'fixture-business-token',
          'business token missing',
        );
        tokensSeen.add(request.headers.value('Token')!);
        final now = DateTime.now();
        final start = DateTime(now.year, now.month, now.day, 8);
        data = {
          'success': true,
          'data': switch (path) {
            '/api/login/info' => {'name': 'Fixture'},
            '/api/c/live/list' => {
              'count': 2,
              'list': [
                {
                  'id': 'lesson-1',
                  'name': '高等数学-老师',
                  'teacherName': '老师',
                  'status': 3,
                  'resourceId': 'replay-1',
                  'startTime': start.toIso8601String(),
                  'endTime': start
                      .add(const Duration(hours: 2))
                      .toIso8601String(),
                },
                {
                  'id': 'lesson-2',
                  'name': '未来课程',
                  'status': 1,
                  'startTime': start
                      .add(const Duration(days: 1))
                      .toIso8601String(),
                },
              ],
            },
            '/api/c/live/course/list' => {'count': 0, 'list': []},
            '/api/c/live/detail' => {
              'id': 'lesson-1',
              'resource': {
                'fileList': [
                  {
                    'sceneName': 'PPT课件',
                    'httpPath':
                        '$origin/${slow ? 'slow' : 'media'}.mp4?signature=never-print-this',
                  },
                  {
                    'id': 'teacher',
                    'sceneName': '老师',
                    'httpPath': '$origin/media.mp4?signature=never-print-this',
                  },
                ],
              },
            },
            _ => <String, dynamic>{},
          },
        };
      } else if (path == '/media.mp4' || path == '/slow.mp4') {
        check(
          request.headers.value('Token') == 'fixture-business-token',
          'media credential missing',
        );
        if (path == '/slow.mp4') {
          await Future<void>.delayed(const Duration(seconds: 5));
        }
        final size = await fixture.length();
        var start = 0;
        var end = size - 1;
        final range = request.headers.value('range');
        if (range != null) {
          final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range);
          if (match != null) {
            start = int.parse(match[1]!);
            if (match[2]!.isNotEmpty) end = min(end, int.parse(match[2]!));
            response.statusCode = 206;
            response.headers.set('content-range', 'bytes $start-$end/$size');
          }
        }
        response.headers.set('accept-ranges', 'bytes');
        response.headers.contentType = ContentType('video', 'mp4');
        response.contentLength = end - start + 1;
        await response.addStream(fixture.openRead(start, end + 1));
      } else {
        response.statusCode = 404;
      }
      if (data != null) {
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode(data));
      }
      await response.close();
    } catch (error) {
      stderr.writeln('Mock server failure: $error');
      try {
        await response.close();
      } catch (_) {}
    }
  });
  Future<Map<String, dynamic>> invoke(
    List<String> args, {
    int expected = 0,
    String? input,
    Map<String, String> environment = const {},
  }) async {
    final process = await Process.start(
      executable,
      [...args, '--data-dir', root.path, '--json'],
      environment: {'HFUT_TOKEN': '', 'DASHSCOPE_API_KEY': '', ...environment},
    );
    final out = process.stdout.transform(utf8.decoder).join();
    final err = process.stderr.transform(utf8.decoder).join();
    if (input != null) process.stdin.write(input);
    await process.stdin.close();
    final code = await process.exitCode.timeout(const Duration(seconds: 50));
    final text = await out;
    check(
      code == expected,
      '${args.take(2).join(' ')} exit $code instead of $expected: $text ${await err}',
    );
    final result = jsonMap(jsonDecode(text));
    check(
      !text.contains('never-print-this') &&
          !text.contains('fixture-password') &&
          !text.contains('fixture-business-token'),
      'secret leaked in CLI JSON',
    );
    return result;
  }

  Map<String, dynamic> data(Map<String, dynamic> response) =>
      jsonMap(response['data']);
  try {
    await File(p.join(root.path, 'settings.json')).writeAsString(
      jsonEncode({
        'liveBase': origin,
        'casBase': origin,
        'ssoService': '$origin/sso',
      }),
    );
    check(
      data(await invoke(['auth', 'status']))['authenticated'] == false,
      'empty auth status',
    );
    final challenge = data(await invoke(['auth', 'challenge']));
    check(
      challenge['needsCaptcha'] == true &&
          await File('${challenge['image']}').exists(),
      'captcha not materialized',
    );
    await invoke([
      'auth',
      'login',
      '--username',
      'fixture-user',
      '--challenge-id',
      '${challenge['challengeId']}',
      '--captcha',
      '1234',
      '--password-stdin',
    ], input: 'fixture-password');
    check(casCompleted, 'CAS login did not finish');
    check(
      data(await invoke(['auth', 'status']))['authenticated'] == true,
      'session not restored across processes',
    );
    checked.add(
      'CAS captcha, encrypted challenge across commands, session reuse',
    );
    final sessions = data(
      await invoke(['sessions', 'list', '--date', 'today', '--course', '高等数学']),
    );
    check(
      jsonList(sessions['sessions']).single['id'] == 'lesson-1',
      'course/date filter',
    );
    check(
      data(
            await invoke([
              'sessions',
              'list',
              '--cached',
              '--status',
              'scheduled',
            ]),
          )['total'] ==
          1,
      'future session/cache',
    );
    final recordings = data(
      await invoke(['recordings', 'list', '--session-id', 'lesson-1']),
    );
    final ppt = jsonList(recordings['sources']).first;
    check(
      '${ppt['id']}'.startsWith('source:'),
      'URL fallback ID was not made opaque',
    );
    checked.add('course filters, future calendar, opaque replay source IDs');
    final args = [
      'frames',
      'capture',
      '--file',
      fixture.path,
      '--at',
      '1.234,4.1',
      '--width',
      '320',
      '--wait',
    ];
    final results = await Future.wait([invoke(args), invoke(args)]);
    final first = data(results.first);
    check(
      first['id'] == data(results.last)['id'] && first['state'] == 'succeeded',
      'concurrent idempotent frame jobs',
    );
    final frames = jsonList(jsonMap(first['result'])['frames']);
    check(frames.length == 2, 'frame count');
    for (final frame in frames) {
      final decoded = image.decodeImage(
        await File('${frame['path']}').readAsBytes(),
      );
      check(decoded != null && decoded.width == 320, 'PNG size/decoding');
      check(
        number(frame['actualMs']) >= number(frame['requestedMs']) &&
            number(frame['actualMs']) - number(frame['requestedMs']) < 100,
        'accurate seek timestamp',
      );
    }
    checked.add(
      'compiled detached workers, concurrent deduplication, PNG decode, accurate seek timestamps',
    );
    await File('${frames.first['path']}').delete();
    await invoke(args, expected: 4);
    final restored = data(
      await invoke(['jobs', 'retry', '--job-id', '${first['id']}', '--wait']),
    );
    check(
      restored['state'] == 'succeeded' &&
          await File('${frames.first['path']}').exists(),
      'missing artifact recovery',
    );
    checked.add('missing cached artifact detection and regeneration');
    final remote = data(
      await invoke([
        'frames',
        'capture',
        '--session-id',
        'lesson-1',
        '--source-id',
        '${ppt['id']}',
        '--from',
        '1',
        '--to',
        '2',
        '--every',
        '0.5',
        '--format',
        'jpg',
        '--wait',
      ]),
    );
    check(
      remote['state'] == 'succeeded' &&
          jsonList(jsonMap(remote['result'])['frames']).length == 3,
      'authenticated JPEG replay sampling',
    );
    checked.add(
      'authenticated replay with HTTP Range, source selection, range JPEG sampling',
    );
    await invoke([
      'frames',
      'capture',
      '--file',
      fixture.path,
      '--at',
      '99999',
      '--wait',
    ], expected: 7);
    await invoke([
      'frames',
      'capture',
      '--file',
      fixture.path,
      '--at',
      'NaN',
    ], expected: 2);
    await invoke([
      'frames',
      'capture',
      '--file',
      fixture.path,
      '--from',
      '0',
      '--to',
      '9999',
      '--every',
      '0.001',
    ], expected: 2);
    final audio = data(
      await invoke([
        'recordings',
        'download',
        '--session-id',
        'lesson-1',
        '--kind',
        'audio',
        '--wait',
      ]),
    );
    check(
      audio['state'] == 'succeeded' &&
          await File('${jsonMap(audio['result'])['audio']}').exists(),
      'audio export',
    );
    final video = data(
      await invoke([
        'recordings',
        'download',
        '--session-id',
        'lesson-1',
        '--kind',
        'video',
        '--wait',
      ]),
    );
    check(
      video['state'] == 'succeeded' &&
          await File('${jsonMap(video['result'])['video']}').exists(),
      'video export',
    );
    checked.add('invalid input and bounds, audio/video export');
    slow = true;
    final pending = data(
      await invoke([
        'frames',
        'capture',
        '--session-id',
        'lesson-1',
        '--at',
        '3',
        '--request-id',
        'cancel-check',
        '--wait',
        '--timeout',
        '1',
      ]),
    );
    check(
      pending['waitTimedOut'] == true,
      'wait did not return pending job on timeout',
    );
    await invoke(['jobs', 'cancel', '--job-id', '${pending['id']}']);
    final cancelled = data(
      await invoke([
        'jobs',
        'wait',
        '--job-id',
        '${pending['id']}',
        '--timeout',
        '20',
      ], expected: 7),
    );
    check(cancelled['state'] == 'cancelled', 'cancel not observed');
    slow = false;
    final retry = data(
      await invoke(['jobs', 'retry', '--job-id', '${pending['id']}', '--wait']),
    );
    check(
      retry['state'] == 'succeeded' && retry['attempt'] == 2,
      'retry failed',
    );
    await invoke([
      'frames',
      'capture',
      '--session-id',
      'lesson-1',
      '--at',
      '4',
      '--request-id',
      'cancel-check',
    ], expected: 2);
    checked.add('cancellation, persisted retry, request-id conflict');
    final uncertainId = List.filled(32, 'a').join();
    await File(
      p.join(root.path, 'agent', 'jobs', '$uncertainId.json'),
    ).writeAsString(
      jsonEncode({
        'id': uncertainId,
        'kind': 'transcript',
        'state': 'failed',
        'submissionStarted': true,
        'updatedAt': DateTime.now().toIso8601String(),
      }),
    );
    final guarded = await invoke([
      'jobs',
      'retry',
      '--job-id',
      uncertainId,
    ], expected: 3);
    check(
      jsonMap(guarded['error'])['code'] == 'submission_unknown',
      'unknown paid submission retried automatically',
    );
    checked.add('unknown paid ASR submission requires explicit resubmit');
    final transcript = File(p.join(root.path, 'fixture-transcript.json'));
    await transcript.writeAsString(
      jsonEncode({
        'text': '定义。导数。练习。',
        'segments': [
          for (var i = 0; i < 3; i++)
            {
              'startMs': i * 1000,
              'endMs': (i + 1) * 1000,
              'text': ['定义。', '导数。', '练习。'][i],
            },
        ],
      }),
    );
    final chunk = data(
      await invoke([
        'transcript',
        'read',
        '--file',
        transcript.path,
        '--chunk',
        '2',
        '--chunk-size',
        '1',
      ]),
    );
    check(chunk['text'] == '导数。' && chunk['chunks'] == 3, 'transcript chunks');
    final search = data(
      await invoke([
        'transcript',
        'search',
        '--file',
        transcript.path,
        '--query',
        '导数',
        '--context',
        '1',
      ]),
    );
    check(
      jsonList(search['matches']).single['context'].length == 3,
      'transcript context',
    );
    final summary = data(
      await invoke([
        'summary',
        'save',
        '--session-id',
        'lesson-1',
        '--input',
        '-',
        '--title',
        '数学',
      ], input: '# 数学\n[00:00:01] 导数。'),
    );
    check(
      data(
            await invoke([
              'summary',
              'show',
              '--summary-id',
              '${summary['id']}',
            ]),
          )['text'] ==
          '# 数学\n[00:00:01] 导数。',
      'summary round trip',
    );
    check(
      data(await invoke(['summary', 'list', '--query', '导数']))['total'] == 1,
      'summary search',
    );
    await invoke(['jobs', 'status', '--job-id', '../settings'], expected: 2);
    checked.add(
      'chunked transcripts, keyword context, summary archive/search, path traversal rejection',
    );
    check(tokensSeen.isNotEmpty, 'mock API was never exercised');
    await invoke(['auth', 'logout']);
    checked.add('local logout');
    final report = {'passed': checked, 'profile': root.path};
    await File(
      p.join(root.path, 'verification.json'),
    ).writeAsString(const JsonEncoder.withIndent('  ').convert(report));
    stdout.writeln(jsonEncode(report));
  } finally {
    await subscription.cancel();
    await server.close(force: true);
  }
}
