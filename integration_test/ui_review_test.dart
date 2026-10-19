import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:window_manager/window_manager.dart';
import 'package:hfut_live/main.dart' as application;
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/job.dart';
import 'package:hfut_live/models/appearance.dart';
import 'package:hfut_live/ui/calendar_page.dart';

Future<void> main([List<String> args = const []]) async {
  if (args.isNotEmpty && args.first == 'multi_window') {
    await application.main(args);
    return;
  }
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'review desktop pages in both modes and verify embedded playback controls',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('hfut-ui-review-');
      await File('${root.path}/settings.json').writeAsString(
        jsonEncode({'downloadDirectory': '${root.path}/downloads'}),
      );
      await application.main(['--demo', '--data-dir', root.path]);
      await tester.pumpAndSettle();
      await windowManager.setSize(const Size(1240, 850));
      final app = tester
          .widget<application.ClassroomApp>(
            find.byType(application.ClassroomApp),
          )
          .controller;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 1280, 850),
        Paint()..color = const Color(0xffa5b6ae),
      );
      canvas.drawCircle(
        const Offset(1080, 220),
        380,
        Paint()..color = const Color(0xffbe9e83),
      );
      canvas.drawCircle(
        const Offset(380, 780),
        420,
        Paint()..color = const Color(0xff809ba9),
      );
      final picture = recorder.endRecording();
      final wallpaper = await picture.toImage(1280, 850);
      final wallpaperBytes = await wallpaper.toByteData(
        format: ui.ImageByteFormat.png,
      );
      final wallpaperPath = '${root.path}/wallpaper.png';
      await File(
        wallpaperPath,
      ).writeAsBytes(wallpaperBytes!.buffer.asUint8List());
      wallpaper.dispose();
      picture.dispose();
      await app.setAppearance(
        app.appearance.copyWith(
          background: AppBackground.image,
          imagePath: wallpaperPath,
          imageOpacity: .9,
          panelOpacity: .78,
        ),
      );
      for (var i = 0; i < 3; i++) {
        app.jobs.jobs.add(
          MediaJob(
            id: 'ui-$i',
            title: [
              '计算机网络 · 10 月 15 日',
              '高等数学 · 10 月 14 日',
              '大学物理 · 10 月 13 日',
            ][i],
            course: '示例课程',
            source: const MediaSource(id: 'fixture', name: '教师画面', url: ''),
            kind: JobKind.transcript,
            status: i == 1 ? JobStatus.failed : JobStatus.completed,
            stage: i == 1 ? '识别失败' : '已完成',
            progress: 1,
            error: i == 1 ? '示例：网络中断后可点击重试。' : '',
            transcript: i == 1
                ? null
                : const Transcript('这是用于检查文字阅读界面的示例课堂内容。', [
                    TranscriptSegment(0, 1000, '示例课堂内容。'),
                  ]),
          ),
        );
      }
      final output = Directory('${Directory.current.path}/artifacts/ui_review');
      await output.create(recursive: true);
      Future<void> capture(String name) async {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await tester.pump();
        final frame = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('app-preview')),
        );
        final image = await frame.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '${output.path}/$name.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
        expect(tester.takeException(), isNull);
      }

      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        await app.setAppearance(app.appearance.copyWith(mode: mode));
        for (var page = 0; page < 5; page++) {
          app.navigate(page);
          await tester.pumpAndSettle();
          await capture('${mode.name}-$page');
        }
      }
      final navigationTimings = <ui.FrameTiming>[];
      void collectNavigation(List<ui.FrameTiming> batch) =>
          navigationTimings.addAll(batch);
      WidgetsBinding.instance.addTimingsCallback(collectNavigation);
      for (final page in [0, 4, 1, 3, 2, 0]) {
        app.navigate(page);
        await tester.pumpAndSettle();
      }
      // Interrupt a transition repeatedly, as when rapidly clicking the sidebar.
      for (final page in [4, 2, 1, 0]) {
        app.navigate(page);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 35));
      }
      await tester.pumpAndSettle();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      WidgetsBinding.instance.removeTimingsCallback(collectNavigation);
      expect(tester.takeException(), isNull);
      expect(find.text('周历'), findsOneWidget);
      final fixture = '${Directory.current.path}/artifacts/player_fixture.mp4';
      expect(await File(fixture).exists(), isTrue);
      await app.setAppearance(app.appearance.copyWith(mode: ThemeMode.light));
      final opening = app.play(app.courses.first, [
        MediaSource(id: 'ui-player', name: '课堂回放', url: fixture),
      ]);
      var ready = false;
      unawaited(opening.then((_) => ready = true));
      for (var i = 0; i < 100 && !ready; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await opening.timeout(const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(seconds: 1));
      await app.playback.pauseAll();
      await capture('light-player');
      await app.playback.clear();
      await windowManager.setSize(const Size(920, 720));
      for (var page = 0; page < 5; page++) {
        app.navigate(page);
        await tester.pumpAndSettle();
        await capture('compact-$page');
      }
      debugPrint('UI review screenshots saved: ${output.path}');
      await windowManager.setSize(const Size(1240, 850));
      final week = DateTime.now().subtract(
        Duration(days: DateTime.now().weekday - 1),
      );
      final monday = DateTime(week.year, week.month, week.day);
      app.courses = List.generate(180, (i) {
        final start = monday.add(
          Duration(days: i % 7, minutes: 8 * 60 + (i ~/ 7 % 8) * 90),
        );
        return Course({
          'id': 'stress-$i',
          'courseName': '课程 ${i % 12 + 1}',
          'teacherName': '教师',
          'classroomName': '教室 ${i % 8 + 1}',
          'startTime': start.toIso8601String(),
          'endTime': start.add(const Duration(minutes: 80)).toIso8601String(),
          'status': 3,
        });
      });
      app.selectDate(monday);
      app.navigate(0);
      await tester.pumpAndSettle();
      final timings = <ui.FrameTiming>[];
      void collect(List<ui.FrameTiming> batch) => timings.addAll(batch);
      WidgetsBinding.instance.addTimingsCallback(collect);
      final scroll = find
          .descendant(
            of: find.byType(CalendarPage),
            matching: find.byType(SingleChildScrollView),
          )
          .first;
      for (var i = 0; i < 6; i++) {
        await tester.fling(scroll, Offset(0, i.isEven ? -550 : 550), 1400);
        await tester.pumpAndSettle();
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
      WidgetsBinding.instance.removeTimingsCallback(collect);
      double percentile(List<double> values) {
        values.sort();
        return values.isEmpty ? 0 : values[((values.length - 1) * .95).round()];
      }

      final report = {
        'courses': 180,
        'frames': timings.length,
        'buildP95Ms': percentile(
          timings.map((t) => t.buildDuration.inMicroseconds / 1000).toList(),
        ),
        'rasterP95Ms': percentile(
          timings.map((t) => t.rasterDuration.inMicroseconds / 1000).toList(),
        ),
        'navigationFrames': navigationTimings.length,
        'navigationBuildP95Ms': percentile(
          navigationTimings
              .map((t) => t.buildDuration.inMicroseconds / 1000)
              .toList(),
        ),
        'navigationRasterP95Ms': percentile(
          navigationTimings
              .map((t) => t.rasterDuration.inMicroseconds / 1000)
              .toList(),
        ),
      };
      await File(
        '${output.path}/performance.json',
      ).writeAsString(jsonEncode(report));
      debugPrint('UI scrolling performance: ${jsonEncode(report)}');
      await app.shutdown();
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
