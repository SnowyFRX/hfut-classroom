// 生成 README 用的界面截图：演示模式 + 独立数据目录，不读取真实账号与课程。
// 运行：flutter test integration_test/readme_screenshots_test.dart -d windows
// 输出：artifacts/readme_screenshots/*.png
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/main.dart' as application;
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/job.dart';
import 'package:integration_test/integration_test.dart';
import 'package:window_manager/window_manager.dart';

Future<void> main([List<String> args = const []]) async {
  if (args.isNotEmpty && args.first == 'multi_window') {
    await application.main(args);
    return;
  }
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('README screenshots', (tester) async {
    final root = await Directory.systemTemp.createTemp('hfut-readme-');
    await File('${root.path}/settings.json').writeAsString(
      jsonEncode({'downloadDirectory': '${root.path}/downloads'}),
    );
    await application.main(['--demo', '--data-dir', root.path]);
    await tester.pumpAndSettle();
    await windowManager.setSize(const Size(1280, 800));
    await tester.pumpAndSettle();
    final app = tester
        .widget<application.ClassroomApp>(find.byType(application.ClassroomApp))
        .controller;

    final output = Directory(
      '${Directory.current.path}/artifacts/readme_screenshots',
    );
    await output.create(recursive: true);
    Future<void> capture(String name) async {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await tester.pump();
      // 截整个窗口（含对话框等浮层），而不只是页面区域
      final view = tester.binding.renderViews.first;
      final layer = view.debugLayer! as OffsetLayer;
      // 根图层已包含设备像素比缩放，按物理像素截取完整窗口
      final physical = view.flutterView.physicalSize;
      final image = await layer.toImage(
        Offset.zero & Size(physical.width, physical.height),
      );
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '${output.path}/$name.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
      debugPrint('README screenshot: $name');
    }

    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> closeDialogs() async {
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      navigator.popUntil((route) => route.isFirst);
      await settle();
    }

    // 下载与转写页的示例任务
    for (var i = 0; i < 3; i++) {
      app.jobs.jobs.add(
        MediaJob(
          id: 'readme-$i',
          title: [
            '信号与系统 · 12 月 10 日',
            '高等数学 · 12 月 9 日',
            '大学物理 · 12 月 8 日',
          ][i],
          course: '示例课程',
          source: const MediaSource(id: 'fixture', name: '教师画面', url: ''),
          kind: i == 2 ? JobKind.video : JobKind.transcript,
          status: i == 1 ? JobStatus.running : JobStatus.completed,
          stage: i == 1 ? '识别中' : '已完成',
          progress: i == 1 ? .62 : 1,
          transcript: i == 0
              ? const Transcript('同学们好，今天我们继续讲傅里叶变换的性质。', [
                  TranscriptSegment(0, 4000, '同学们好，今天我们继续讲傅里叶变换的性质。'),
                ])
              : null,
        ),
      );
    }

    final pages = {
      0: 'calendar',
      1: 'workspace',
      2: 'library',
      3: 'jobs',
      4: 'settings',
      // 5：课程助手会读取本机已保存的学习通／雨课堂账号和课程（不受 --data-dir 隔离），不截图
      6: 'agent',
    };
    for (final entry in pages.entries) {
      app.navigate(entry.key);
      await settle();
      await capture('desktop-${entry.value}');
    }

    // 顶栏「快速配置」：本机 / 中继 / 主机三种模式
    app.navigate(0);
    await settle();
    final quick = find.text('快速配置');
    if (quick.evaluate().isNotEmpty) {
      await tester.tap(quick.first);
      await settle();
      await capture('desktop-quick-setup');
      await closeDialogs();
    }

    // 回放播放（本地示例视频）
    final fixture = File(
      '${Directory.current.path}/artifacts/player_fixture.mp4',
    );
    if (await fixture.exists()) {
      final opening = app.play(app.courses.first, [
        MediaSource(id: 'readme-player', name: '课堂回放', url: fixture.path),
      ]);
      var ready = false;
      unawaited(opening.then((_) => ready = true));
      for (var i = 0; i < 100 && !ready; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await opening.timeout(const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(seconds: 2));
      await app.playback.pauseAll();
      await capture('desktop-player');
      await app.playback.clear();
    }

    // 暗色
    await app.setAppearance(app.appearance.copyWith(mode: ThemeMode.dark));
    app.navigate(0);
    await settle();
    await capture('desktop-calendar-dark');
    await app.setAppearance(app.appearance.copyWith(mode: ThemeMode.light));

    // 手机布局（窄窗口）
    await windowManager.setMinimumSize(const Size(360, 640));
    await windowManager.setSize(const Size(400, 860));
    await settle();
    for (final page in [0, 1, 2]) {
      app.navigate(page);
      await settle();
      await capture('phone-${pages[page]}');
    }
    await windowManager.setSize(const Size(1280, 800));
    await settle();
    debugPrint('README screenshots saved: ${output.path}');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
