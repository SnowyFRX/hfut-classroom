import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/services/campus_time.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/services/classroom_accounts.dart';
import 'package:hfut_live/services/classroom_answer.dart';
import 'package:hfut_live/services/classroom_courses.dart';
import 'package:hfut_live/services/classroom_webview.dart';
import 'package:hfut_live/services/classroom_materials.dart';
import 'package:hfut_live/services/live_health.dart';
import 'package:hfut_live/services/live_schedule.dart';
import 'package:hfut_live/services/qr_notifier.dart';
import 'package:hfut_live/services/storage.dart';
import 'package:image/image.dart' as image;
import 'package:zxing2/qrcode.dart';
import 'package:webview_all/webview_all.dart' show WebResourceError;

void main() {
  test('named browser accounts persist independently per platform', () async {
    final root = await Directory.systemTemp.createTemp(
      'hfut-classroom-accounts-',
    );
    addTearDown(() => root.delete(recursive: true));
    final store = ClassroomAccountStore(AppStorage(root));
    final first = (await store.add(
      CoursePlatform.rain,
      '雨课堂一',
    )).selected(CoursePlatform.rain)!;
    final second = (await store.add(
      CoursePlatform.rain,
      '雨课堂二',
    )).selected(CoursePlatform.rain)!;
    final chaoxing = (await store.add(
      CoursePlatform.chaoxing,
      '学习通一',
    )).selected(CoursePlatform.chaoxing)!;
    expect(first.profileName, isNot(second.profileName));
    await store.select(CoursePlatform.rain, first.id);
    final reopened = ClassroomAccountStore(AppStorage(root));
    final saved = await reopened.load();
    expect(saved.selected(CoursePlatform.rain)?.id, first.id);
    expect(saved.selected(CoursePlatform.chaoxing)?.id, chaoxing.id);
    await expectLater(
      store.select(CoursePlatform.chaoxing, second.id),
      throwsStateError,
    );
    final reset = await reopened.select(CoursePlatform.rain, null);
    expect(reset.selected(CoursePlatform.rain), isNull);
    expect(reset.selected(CoursePlatform.chaoxing)?.id, chaoxing.id);
  });

  test('course lists parse both upstream schemas and reject a login page', () {
    final chaoxing = parsePlatformCourses(CoursePlatform.chaoxing, '''
    {"result":1,"channelList":[
      {"content":{"state":0,"name":"一班","course":{"data":[{"name":"信号与系统","teacherfactor":"张老师"}]}}},
      {"content":{"state":1,"course":{"data":[{"name":"已归档课程"}]}}}
    ]}
    ''');
    expect(chaoxing.single.name, '信号与系统');
    expect(chaoxing.single.classroom, '一班');
    final rain = parsePlatformCourses(
      CoursePlatform.rain,
      jsonEncode(
        '{"code":0,"data":[{"course_name":"程序设计","teacher":{"name":"李老师"}}]}',
      ),
    );
    expect(rain.single.teacher, '李老师');
    expect(
      () => parsePlatformCourses(CoursePlatform.rain, '<html>登录</html>'),
      throwsStateError,
    );
    expect(
      () => platformCourseEndpoint(
        CoursePlatform.rain,
        Uri.parse('https://open.weixin.qq.com/'),
      ),
      throwsStateError,
    );
  });

  test('a cancelled web navigation is distinct from connection failure', () {
    expect(
      classroomNavigationWasCanceled(
        const WebResourceError(
          errorCode: 14,
          description: 'WebErrorStatusOperationCanceled',
        ),
      ),
      isTrue,
    );
    expect(
      classroomNavigationWasCanceled(
        const WebResourceError(
          errorCode: 7,
          description: 'WebErrorStatusTimeout',
        ),
      ),
      isFalse,
    );
  });
  test('frozen playback recovers while deliberate pause is respected', () {
    final health = LiveHealth();
    bool check(
      int time,
      int position, {
      bool playing = true,
      bool ended = false,
    }) => health.stalled(
      now: Duration(seconds: time),
      position: Duration(seconds: position),
      limit: const Duration(seconds: 12),
      requestedPlaying: playing,
      terminal: ended,
    );
    expect(check(0, 2), isFalse);
    expect(check(11, 2), isFalse);
    expect(check(12, 2), isTrue);
    expect(check(30, 2, playing: false, ended: true), isFalse);
    expect(check(31, 2), isFalse);
    expect(check(40, 5), isFalse);
    expect(check(41, 5, ended: true), isTrue);
  });

  test('a cropped dynamic code still decodes after a rotation', () {
    for (final code in ['SESSION-1', 'SESSION-2']) {
      final matrix = Encoder.encode(code, ErrorCorrectionLevel.m).matrix!;
      final frame = image.Image(width: 640, height: 360);
      image.fill(frame, color: image.ColorRgb8(255, 255, 255));
      for (var y = 0; y < matrix.height; y++) {
        for (var x = 0; x < matrix.width; x++) {
          if (matrix.get(x, y) == 1) {
            image.fillRect(
              frame,
              x1: 390 + 5 * x,
              y1: 40 + 5 * y,
              x2: 394 + 5 * x,
              y2: 44 + 5 * y,
              color: image.ColorRgb8(0, 0, 0),
            );
          }
        }
      }
      final hit = decodePptCode(image.encodePng(frame))!;
      expect(hit.text, code);
      expect(decodeQr(hit.preview), code);
      expect(image.decodePng(hit.preview)!.width, lessThan(frame.width));
    }
  });

  const importedDeck = '''
  {"title":"回顾","slides":[
    {"body":"这是课件说明，不是题目","slideId":10},
    {"slideId":11,"problem":{
      "problemId":2,"problemType":1,"body":"<p>互为逆运算</p>",
      "options":[{"key":"A","value":"求导"}],"answers":["fixture-answer-key"]
    }},
    {"slideId":12,"problem":{
      "problemId":3,"problemType":5,"body":"<p>第二题</p><p>说明原理</p>"
    }}
  ]}
  ''';

  test(
    'agent posts only the selected question from an imported deck',
    () async {
      final client = Dio();
      client.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.uri.toString(), ClassroomAnswer.endpoint);
            final body = jsonEncode(options.data);
            expect(body, contains('互为逆运算'));
            expect(body, contains('A. 求导'));
            expect(body, isNot(contains('fixture-answer-key')));
            expect(body, isNot(contains('第二题')));
            handler.resolve(
              Response(
                requestOptions: options,
                data: {
                  'choices': [
                    {
                      'message': {'content': '建议选 A。'},
                    },
                  ],
                },
              ),
            );
          },
        ),
      );
      final agent = ClassroomAnswer(client: client);
      addTearDown(agent.close);
      final questions = courseHelperQuestions(importedDeck);
      expect(questions, ['单选题\n互为逆运算\nA. 求导', '简答题\n第二题\n说明原理']);
      expect(() => classroomQuestion(importedDeck), throwsStateError);
      final result = await agent.generate(
        apiKey: 'local-test-key',
        input: questions.first,
      );
      expect(result, '建议选 A。');
    },
  );

  test(
    'deck retains slide order, notes and questions without embedded markup',
    () {
      final deck = ClassroomDeck.parse('''
    {"data":{"title":"复习课","slides":[
      {"cover":"https://cdn.example.net/image.png",
       "coverAlt":"https://qn-s0.yuketang.cn/class/1.png",
       "shapes":[{"Text":"<p>第一章</p><script>secret()</script>"}],
       "note":"<p>复习</p>"},
      {"problem":{"body":"第二题","options":[{"key":"B","value":"选项"}]}}
    ]}}
    ''');
      expect(deck.title, '复习课');
      expect(deck.slides, hasLength(2));
      expect(deck.slides.first.text, '第一章');
      expect(deck.slides.first.note, '复习');
      expect(deck.slides.first.cover!.host, 'qn-s0.yuketang.cn');
      expect(deck.slides.last.question, '第二题\nB. 选项');
    },
  );

  test('saved classroom links accept official HTTPS origins', () {
    final link = ClassroomLink.parse('复习课', 'https://i.chaoxing.com/')!;
    expect(
      ClassroomLink.fromJson(link.toJson())?.platform,
      CoursePlatform.chaoxing,
    );
    for (final url in [
      'http://i.chaoxing.com/',
      'https://chaoxing.com.example.net/',
      'https://admin@i.chaoxing.com/',
      'https://i.chaoxing.com:8080/',
    ]) {
      expect(ClassroomLink.parse('链接', url), isNull, reason: url);
    }
  });

  test(
    'embedded course portal preserves platform login and stays on HTTPS',
    () {
      bool allows(CoursePlatform platform, String url, {bool main = true}) =>
          platform.allowsPortalNavigation(Uri.parse(url), mainFrame: main);
      expect(
        allows(CoursePlatform.chaoxing, 'https://passport2.chaoxing.com/login'),
        isTrue,
      );
      expect(
        allows(
          CoursePlatform.rain,
          'https://open.weixin.qq.com/connect/qrconnect',
        ),
        isTrue,
      );
      expect(
        allows(CoursePlatform.chaoxing, 'https://cas.hfut.edu.cn/cas/login'),
        isTrue,
      );
      expect(
        allows(CoursePlatform.rain, 'https://open.weixin.qq.com.example.org/'),
        isFalse,
      );
      expect(allows(CoursePlatform.rain, 'weixin://scan'), isFalse);
      expect(allows(CoursePlatform.rain, 'http://www.yuketang.cn/'), isFalse);
      expect(
        allows(CoursePlatform.rain, 'file:///config', main: false),
        isFalse,
      );
    },
  );

  test('appointment survives reopening and runs once when available', () async {
    final root = await Directory.systemTemp.createTemp('hfut-live-schedule-');
    addTearDown(() => root.delete(recursive: true));
    final storage = AppStorage(root);
    // 课堂预约是北京时间墙钟，与设备时区无关
    final now = campusNow();
    final appointment = ScheduledLive(
      Course({'id': 'lesson', 'name': '定时课堂'}),
      now.subtract(const Duration(seconds: 1)),
      now.add(const Duration(hours: 1)),
      const ['ppt'],
      true,
    );
    final saved = LiveSchedule(storage, onStart: (_) async => false);
    await saved.load();
    await saved.add(appointment);
    saved.close();
    var starts = 0;
    final reopened = LiveSchedule(
      storage,
      onStart: (entry) async {
        expect(entry.scan, isTrue);
        expect(entry.sourceIds, ['ppt']);
        return ++starts > 1;
      },
    );
    addTearDown(reopened.close);
    await reopened.load();
    await reopened.check();
    expect(reopened.entries, hasLength(1));
    await reopened.check();
    await reopened.check();
    expect(starts, 2);
    expect(reopened.entries, isEmpty);
    expect(await storage.readJson('scheduled_live.json'), isEmpty);
  });
}
