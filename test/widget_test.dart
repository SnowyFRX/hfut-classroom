import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/main.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/models/live_playback.dart';
import 'package:hfut_live/models/appearance.dart';
import 'package:hfut_live/services/storage.dart';
import 'package:hfut_live/ui/course_visibility.dart';

class MemoryStorage extends AppStorage {
  final Map<String, String> secrets = {};
  final Map<String, dynamic> json = {};
  MemoryStorage(super.root);
  @override
  Future<T> exclusive<T>(String name, Future<T> Function() operation) =>
      operation();
  @override
  Future<dynamic> readJson(String filename) async => json[filename];
  @override
  Future<void> writeJson(String filename, dynamic data) async {
    json[filename] = data;
  }

  @override
  Future<String> secret(String key) async => secrets[key] ?? '';
  @override
  Future<void> setSecret(String key, String value) async {
    secrets[key] = value;
  }
}

void main() {
  testWidgets(
    'calendar, library and settings remain usable at desktop minimum size',
    (tester) async {
      await initializeDateFormatting('zh_CN');
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('hfut-widget-'),
      ))!;
      final app = AppController(
        MemoryStorage(root),
        AppSettings(downloadDirectory: root.path),
        demo: true,
      );
      await tester.runAsync(app.initialize);
      tester.view.physicalSize = const Size(1000, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        app.qr.close();
        app.api.close();
        app.dispose();
        await root.delete(recursive: true);
      });
      await tester.pumpWidget(ClassroomApp(controller: app));
      await tester.pumpAndSettle();
      expect(find.text('课程日历'), findsWidgets);
      expect(find.text('工大课堂直播姬'), findsOneWidget);
      expect(find.text('工大课堂'), findsNothing);
      expect(find.text('保存设置'), findsNothing);
      final statusBar = find.byKey(const ValueKey('app-status-bar'));
      expect(statusBar, findsOneWidget);
      expect(tester.getSize(statusBar).width, 1000);
      expect(find.text('${app.filteredCourses.length} 条记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('课程助手'));
      await tester.pumpAndSettle();
      expect(find.text('学习通'), findsOneWidget);
      expect(find.text('雨课堂'), findsOneWidget);
      await tester.tap(find.text('学习通'));
      await tester.pump();
      expect(find.textContaining('i.chaoxing.com'), findsOneWidget);
      expect(find.byTooltip('返回平台列表'), findsOneWidget);
      expect(find.text('扫码与定时'), findsOneWidget);
      await tester.tap(find.byTooltip('返回平台列表'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存课程链接'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, '名称'), '我的课');
      await tester.enterText(
        find.widgetWithText(TextField, '官方课程或活动链接'),
        'https://www.yuketang.cn/v2/web/index',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('我的课'), findsOneWidget);
      await tester.tap(find.text('扫码与定时'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('直播 PPT 扫码'));
      await tester.pumpAndSettle();
      expect(find.textContaining('播放 PPT 并扫码'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('课件与答题'));
      await tester.pumpAndSettle();
      expect(find.text('导入雨课堂课件 JSON'), findsOneWidget);
      await tester.tap(find.text('课堂答题'));
      await tester.pumpAndSettle();
      expect(find.text('导入课程助手题目'), findsOneWidget);
      expect(find.text('截取当前 PPT'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      app.navigate(0);
      await tester.pumpAndSettle();
      await tester.tap(find.text('月历'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      app.navigate(1);
      await tester.pumpAndSettle();
      await tester.tap(find.text('直播：低延时'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('均衡'));
      await tester.pumpAndSettle();
      expect(app.settings.liveStrategy, LivePlaybackStrategy.balanced);
      expect(app.playback.liveStrategy, LivePlaybackStrategy.balanced);
      expect(find.text('直播：均衡'), findsOneWidget);
      expect(tester.takeException(), isNull);
      app.navigate(2);
      await tester.pumpAndSettle();
      expect(find.text('回放资料库'), findsWidgets);
      final beforeHide = app.visibleCourses.length;
      await tester.tap(find.byTooltip('隐藏或恢复课程').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('隐藏整门课程（同名同教师）'));
      await tester.pumpAndSettle();
      expect(app.visibleCourses.length, lessThan(beforeHide));
      expect(app.courseVisibility.rules, hasLength(1));
      await tester.tap(find.text('隐藏管理（1）'));
      await tester.pumpAndSettle();
      expect(find.text('隐藏课程管理'), findsOneWidget);
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(app.showHiddenCourses, isTrue);
      expect(app.visibleCourses.length, beforeHide);
      await tester.tap(find.text('恢复显示'));
      await tester.pumpAndSettle();
      expect(find.text('还没有隐藏课程'), findsOneWidget);
      expect(app.courseVisibility.rules, isEmpty);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      app.setShowHiddenCourses(false);
      app.navigate(0);
      await tester.pumpAndSettle();
      expect(find.text('隐藏管理（0）'), findsOneWidget);
      await tester.tap(find.text('周历'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byType(CourseVisibilityTarget).first,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('仅隐藏本次课'));
      await tester.pumpAndSettle();
      expect(app.hiddenCourseCount, 1);
      expect(app.visibleCourses.length, beforeHide - 1);
      await tester.tap(find.text('隐藏管理（1）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部恢复'));
      await tester.pumpAndSettle();
      expect(app.visibleCourses.length, beforeHide);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      app.navigate(3);
      await tester.pumpAndSettle();
      expect(find.text('导入本地媒体'), findsOneWidget);
      app.navigate(4);
      await tester.pumpAndSettle();
      expect(find.text('保存设置'), findsOneWidget);
      expect(find.text('跟随系统'), findsOneWidget);
      await tester.tap(find.text('暗色'));
      await tester.pumpAndSettle();
      expect(app.appearance.mode, ThemeMode.dark);
      expect(
        Theme.of(tester.element(find.byType(Scaffold).first)).brightness,
        Brightness.dark,
      );
      await tester.tap(find.widgetWithText(ChoiceChip, '陶土'));
      await tester.pumpAndSettle();
      expect(app.appearance.accent, AppAccent.clay);
      await tester.tap(find.text('自定义主题色'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('color-hex')),
        '#D9305A',
      );
      await tester.tap(find.text('应用颜色'));
      await tester.pumpAndSettle();
      expect(app.appearance.customAccent, 0xffd9305a);
      for (var page = 0; page < 6; page++) {
        app.navigate(page);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.byTooltip('切换亮色'));
      await tester.pumpAndSettle();
      expect(app.appearance.mode, ThemeMode.light);
      app.navigate(4);
      await tester.pumpAndSettle();
      await tester.tap(find.text('跟随系统'));
      await tester.pumpAndSettle();
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.byType(Scaffold).first)).brightness,
        Brightness.dark,
      );
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.byType(Scaffold).first)).brightness,
        Brightness.light,
      );
      tester.platformDispatcher.clearPlatformBrightnessTestValue();
      app.navigate(0);
      await tester.pumpAndSettle();
      await tester.tap(find.text('日程'));
      await tester.pumpAndSettle();
      final beforeDay = app.calendarDate;
      await tester.tap(find.byTooltip('后一天'));
      await tester.pumpAndSettle();
      expect(app.calendarDate.difference(beforeDay).inDays, 1);
      app.filter(query: '没有这门课程');
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除筛选').first);
      await tester.pumpAndSettle();
      expect(app.query, isEmpty);
      tester.view.physicalSize = const Size(920, 720);
      for (var page = 0; page < 6; page++) {
        app.navigate(page);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
