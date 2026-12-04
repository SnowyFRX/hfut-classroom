import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/course_helper/api/api_service.dart';
import 'package:hfut_live/course_helper/course_helper_bootstrap.dart';
import 'package:hfut_live/main.dart';
import 'package:hfut_live/models/job.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/models/appearance.dart';
import 'package:hfut_live/ui/course_dialog.dart';
import 'widget_test.dart' show MemoryStorage;

void main() {
  testWidgets(
    'phone layouts, calendars, dialogs and task records remain usable',
    (tester) async {
      await initializeDateFormatting('zh_CN');
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('hfut-phone-'),
      ))!;
      SharedPreferences.setMockInitialValues({});
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        (_) async => root.path,
      );
      final app = AppController(
        MemoryStorage(root),
        AppSettings(downloadDirectory: root.path),
        demo: true,
      );
      await tester.runAsync(app.initialize);
      courseHelperApiInitializer = ApiService.initialize;
      await tester.runAsync(initializeCourseHelper);
      app.jobs.jobs.add(
        MediaJob(
          id: 'mobile-ui',
          title: '信号与系统 · 这是一个比较长的课堂名称',
          course: '信号与系统',
          source: const MediaSource(id: 'fixture', name: '教师画面', url: ''),
          kind: JobKind.transcript,
          status: JobStatus.completed,
          stage: '已完成',
          progress: 1,
          transcript: const Transcript('课堂文字。', [
            TranscriptSegment(0, 1200, '课堂文字。'),
          ]),
        ),
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(() async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathChannel,
          null,
        );
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewInsets();
        app.autoSign.close();
        app.api.close();
        app.dispose();
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });
      await tester.pumpWidget(ClassroomApp(controller: app));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byTooltip('下一周'), findsOneWidget);
      expect(find.text('周历'), findsNothing);
      final date = app.calendarDate;
      await tester.tap(find.byTooltip('下一周'));
      await tester.pumpAndSettle();
      expect(app.calendarDate.difference(date).inDays, 7);
      await tester.tap(find.byTooltip('筛选课程'));
      await tester.pumpAndSettle();
      expect(find.text('筛选课堂'), findsOneWidget);
      await tester.tap(find.text('进行中'));
      await tester.pumpAndSettle();
      expect(app.status, 2);
      await tester.tap(find.text('重置筛选'));
      await tester.tap(find.text('查看结果'));
      await tester.pumpAndSettle();
      for (final size in [
        const Size(320, 740),
        const Size(412, 860),
        const Size(800, 420),
      ]) {
        tester.view.physicalSize = size;
        for (var page = 0; page < 6; page++) {
          app.navigate(page);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$size page $page');
        }
      }
      tester.view.physicalSize = const Size(360, 800);
      tester.view.viewInsets = const FakeViewPadding(bottom: 340);
      for (final page in [0, 2, 3, 4]) {
        app.navigate(page);
        await tester.pumpAndSettle();
        expect(find.byType(NavigationBar), findsNothing);
        expect(tester.takeException(), isNull, reason: 'keyboard page $page');
      }
      tester.view.resetViewInsets();
      app.navigate(0);
      await tester.pumpAndSettle();
      // The full calendar remains available on tablets.
      tester.view.physicalSize = const Size(800, 1000);
      await tester.pumpAndSettle();
      expect(find.text('周历'), findsOneWidget);
      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();

      await app.setAppearance(
        app.appearance.copyWith(
          background: AppBackground.image,
          imagePath: 'missing-fixture.png',
        ),
      );
      app.navigate(4);
      await tester.pumpAndSettle();
      final slider = find.byKey(const ValueKey('wallpaper-opacity'));
      await tester.ensureVisible(slider);
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(tester.getCenter(slider));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      final changed = app.appearance.imageOpacity;
      expect(changed, lessThan(.65));
      // The actual wallpaper changes before the pointer is released.
      expect(
        tester
            .widget<Opacity>(find.byKey(const ValueKey('wallpaper-strength')))
            .opacity,
        changed,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(
        (app.storage as MemoryStorage).json['appearance.json']['imageOpacity'],
        changed,
      );
      app.navigate(0);
      await tester.pumpAndSettle();
      final opening = showCourse(
        tester.element(find.byType(NavigationBar)),
        app,
        app.courses.first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      Navigator.of(tester.element(find.byType(CourseDialog))).pop();
      await tester.pumpAndSettle();
      await opening;
      app.navigate(3);
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看转写'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 50)),
  );
}
