import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/services/classroom_answer.dart';
import 'package:hfut_live/services/classroom_materials.dart';
import 'package:hfut_live/services/live_health.dart';
import 'package:hfut_live/services/live_schedule.dart';
import 'package:hfut_live/services/qr_notifier.dart';
import 'package:hfut_live/services/storage.dart';
import 'package:image/image.dart' as image;
import 'package:zxing2/qrcode.dart';

void main() {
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
    final now = DateTime.now();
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
