import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/services/classroom_answer.dart';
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

  test('agent posts only question and choices from imported quiz data', () async {
    final client = Dio();
    client.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          expect(options.uri.toString(), ClassroomAnswer.endpoint);
          final body = jsonEncode(options.data);
          expect(body, contains('互为逆运算'));
          expect(body, contains('A. 求导'));
          expect(body, isNot(contains('fixture-answer-key')));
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
    final result = await agent.generate(
      apiKey: 'local-test-key',
      input:
          '{"body":"<p>互为逆运算</p>","options":[{"key":"A","value":"求导"}],"answers":["fixture-answer-key"]}',
    );
    expect(result, '建议选 A。');
  });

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
