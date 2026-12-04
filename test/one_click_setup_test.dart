import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/one_click_setup.dart';
import 'package:hfut_live/ui/one_click_setup_dialog.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show MemoryStorage;

/// 绕过 TestWidgetsFlutterBinding 的 HTTP 拦截，使用真实 HttpClient
class _RealHttp extends HttpOverrides {}

Course _course(
  String id,
  DateTime start, {
  Duration length = const Duration(minutes: 95),
  int status = 1,
  bool recording = false,
  bool withEnd = true,
}) => Course({
  'id': id,
  'courseName': '课程$id',
  'startTime': start.toIso8601String(),
  if (withEnd) 'endTime': start.add(length).toIso8601String(),
  'status': status,
  if (recording) '_recordingResource': true,
});

void main() {
  group('planScanBookings', () {
    final now = DateTime(2026, 12, 4, 9, 0);

    test('挑出窗口内未结束的直播课并按时间排序、提前开始', () {
      final plans = planScanBookings(
        [
          _course('later', now.add(const Duration(days: 1, hours: 1))),
          _course('soon', now.add(const Duration(hours: 1))),
          _course('ended', now.subtract(const Duration(hours: 3))),
          _course('status3', now.add(const Duration(hours: 2)), status: 3),
          _course('rec', now.add(const Duration(hours: 2)), recording: true),
          _course('far', now.add(const Duration(days: 5))),
          _course('soon', now.add(const Duration(hours: 1))),
        ],
        now: now,
        horizonDays: 3,
        leadMinutes: 5,
      );
      expect(plans.map((p) => p.course.id), ['soon', 'later']);
      expect(plans.first.at, now.add(const Duration(minutes: 55)));
      expect(
        plans.first.until,
        now.add(const Duration(hours: 1, minutes: 95)),
      );
    });

    test('正在上课的课次立即开始，无结束时间按 2 小时计', () {
      final plans = planScanBookings(
        [
          _course(
            'ongoing',
            now.subtract(const Duration(minutes: 30)),
            withEnd: false,
          ),
        ],
        now: now,
      );
      expect(plans, hasLength(1));
      expect(plans.single.at, now);
      expect(plans.single.until, now.add(const Duration(minutes: 90)));
    });

    test('窗口最多 7 天', () {
      final plans = planScanBookings(
        [_course('d8', now.add(const Duration(days: 8)))],
        now: now,
        horizonDays: 30,
      );
      expect(plans, isEmpty);
    });
  });

  test('巡检摘要转为可读文本', () {
    expect(OneClickSetupRun.describeTriggerSummary(null), '巡检完成');
    expect(
      OneClickSetupRun.describeTriggerSummary({
        'cx': {'scanned': 4, 'handled': 1},
        'rain': {'skipped': true, 'reason': 'busy'},
      }),
      '巡检完成：学习通 扫描 4 项、处理 1 个签到；雨课堂 正在后台巡检',
    );
  });

  test('合工大校区预设坐标有效', () {
    expect(hfutCampusPresets, isNotEmpty);
    for (final preset in hfutCampusPresets) {
      expect(preset.point.valid, isTrue);
      expect(preset.point.lat, inInclusiveRange(30.5, 32.5));
      expect(preset.point.lng, inInclusiveRange(116.5, 119.5));
    }
  });

  test('autoSignLocal 设置可持久化', () {
    final restored = AppSettings.fromJson(
      AppSettings(autoSignLocal: true).toJson(),
    );
    expect(restored.autoSignLocal, isTrue);
    expect(AppSettings.fromJson({}).autoSignLocal, isFalse);
  });

  group('一键配置向导', () {
    Future<AppController> createApp(WidgetTester tester) async {
      await initializeDateFormatting('zh_CN');
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('hfut-one-click-'),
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
      tester.view.physicalSize = const Size(1100, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(() async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathChannel,
          null,
        );
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        app.autoSign.close();
        app.api.close();
        app.dispose();
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });
      return app;
    }

    testWidgets('未连接中继时默认本机，中继端不可选', (tester) async {
      final app = await createApp(tester);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: OneClickSetupDialog(app: app))),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      expect(find.text('一键配置上课自动签到'), findsOneWidget);
      expect(find.textContaining('尚未连接中继'), findsOneWidget);
      final segmented = tester.widget<SegmentedButton<SetupTarget>>(
        find.byType(SegmentedButton<SetupTarget>),
      );
      expect(segmented.selected, {SetupTarget.local});
      expect(
        segmented.segments
            .firstWhere((s) => s.value == SetupTarget.remote)
            .enabled,
        isFalse,
      );
      expect(find.text('翡翠湖校区'), findsOneWidget);
    });

  });

  group('一键配置执行器', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    late Directory root;
    late AppController app;
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

    setUp(() async {
      await initializeDateFormatting('zh_CN');
      root = await Directory.systemTemp.createTemp('hfut-one-click-run-');
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (_) async => root.path);
      app = AppController(
        MemoryStorage(root),
        AppSettings(downloadDirectory: root.path),
        demo: true,
      );
      await app.initialize();
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, null);
      app.autoSign.close();
      app.api.close();
      app.dispose();
      try {
        await root.delete(recursive: true);
      } catch (_) {}
    });

    test('本机预约扫码会写入定时播放并开启后台识别', () async {
      final now = DateTime.now();
      app.courses = [
        _course('c1', now.add(const Duration(hours: 2))),
        _course('c2', now.add(const Duration(days: 1))),
      ];
      final run = OneClickSetupRun(
        app,
        const OneClickSetupOptions(
          target: SetupTarget.local,
          autoSign: false,
          pushKeepAlive: false,
          horizonDays: 3,
        ),
      );
      addTearDown(run.dispose);
      await run.run();

      expect(run.steps.map((s) => s.id), ['target', 'booking']);
      expect(
        run.steps.map((s) => s.state),
        everyElement(SetupStepState.done),
        reason: run.steps.map((s) => s.detail).join(' | '),
      );
      expect(app.liveSchedule.entries.map((e) => e.course.id), ['c1', 'c2']);
      expect(app.liveSchedule.entries.every((e) => e.scan), isTrue);
      expect(app.settings.autoSignLocal, isFalse);

      // 再次运行不会重复预约
      await run.run();
      expect(run.steps.last.detail, contains('已存在 2 节'));
    });

    test('选择中继端但未连接时整体跳过', () async {
      final run = OneClickSetupRun(
        app,
        const OneClickSetupOptions(target: SetupTarget.remote),
      );
      addTearDown(run.dispose);
      await run.run();
      expect(run.steps.first.state, SetupStepState.failed);
      expect(run.steps.first.detail, contains('尚未连接中继'));
      expect(
        run.steps.skip(1).map((s) => s.state),
        everyElement(SetupStepState.skipped),
      );
    });
  });

  group('P2P 中继健康等待', () {
    test('健康检查先失败后成功时返回 true', () async {
      var hits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        hits++;
        request.response
          ..statusCode = hits < 3 ? 503 : 200
          ..close();
      });
      addTearDown(() => server.close(force: true));
      expect(
        await HttpOverrides.runWithHttpOverrides(
          () => AppController.waitForRelayHealth(server.port),
          _RealHttp(),
        ),
        isTrue,
      );
      expect(hits, 3);
    });

    test('端口一直不可用时超时返回 false', () async {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      expect(
        await HttpOverrides.runWithHttpOverrides(
          () => AppController.waitForRelayHealth(
            port,
            timeout: const Duration(seconds: 2),
          ),
          _RealHttp(),
        ),
        isFalse,
      );
    });
  });

  test('课表墙钟时间按北京时间换算 UTC，与设备时区无关', () {
    expect(
      campusToUtc(DateTime(2026, 12, 4, 15, 48)),
      DateTime.utc(2026, 12, 4, 7, 48),
    );
    final utc = DateTime.utc(2026, 12, 4, 7, 48);
    expect(campusToUtc(utc), utc);
    final now = campusNow();
    final expected = DateTime.now().toUtc().add(campusUtcOffset);
    expect(now.isUtc, isFalse);
    expect(now.hour, expected.hour);
  });
}
