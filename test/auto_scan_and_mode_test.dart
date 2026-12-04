import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/course_helper/api/api_service.dart';
import 'package:hfut_live/course_helper/course_helper_bootstrap.dart';
import 'package:hfut_live/course_helper/pages/auto_scan_page.dart';
import 'package:hfut_live/main.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/relay_push.dart';
import 'package:hfut_live/ui/relay_push_section.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show MemoryStorage;

void main() {
  Future<(AppController, Directory)> createTestApp(WidgetTester tester) async {
    await initializeDateFormatting('zh_CN');
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('hfut-auto-scan-'),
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
    tester.view.physicalSize = const Size(1100, 820);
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
    return (app, root);
  }

  testWidgets('课程助手扫签到分段渲染与策略开关切换', (tester) async {
    final (app, _) = await createTestApp(tester);

    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();

    // 默认状态栏显示直连标签
    expect(find.text('直连'), findsOneWidget);

    // 切换到课程助手
    await tester.tap(find.text('课程助手'));
    await tester.pumpAndSettle();

    expect(find.text('课程'), findsWidgets);
    expect(find.text('账号'), findsWidgets);
    expect(find.text('扫签到'), findsOneWidget);

    // 切换到「扫签到」分段
    await tester.tap(find.text('扫签到'));
    await tester.pumpAndSettle();

    expect(find.byType(AutoScanPage), findsOneWidget);
    expect(find.text('实时 PPT 二维码检测'), findsOneWidget);
    expect(find.text('开始本页实时检测（每秒 1 帧）'), findsOneWidget);
    expect(find.text('自动签到策略'), findsOneWidget);
    expect(find.text('定时进入直播并自动扫签到'), findsOneWidget);
    expect(find.text('签到记录'), findsOneWidget);

    // 验证「识别到签到码后自动提交」开关可切换且绑定全局控制器
    final autoSwitch = find.widgetWithText(SwitchListTile, '识别到签到码后自动提交');
    expect(tester.widget<SwitchListTile>(autoSwitch).value, isTrue);
    await tester.tap(autoSwitch);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(autoSwitch).value, isFalse);
    expect(app.autoSign.autoSign, isFalse);

    // 验证「签到账号范围」切换
    await tester.tap(find.text('全部已登录账号'));
    await tester.pumpAndSettle();
    final scopeWidget = tester.widget<SegmentedButton<bool>>(
      find.byType(SegmentedButton<bool>),
    );
    expect(scopeWidget.selected, {true});
    expect(app.autoSign.allAccounts, isTrue);

    // 验证「后台持续检测直播 PPT（每 2 秒截一帧）」开关联动 pptScanner.background
    final bgSwitch = find.widgetWithText(
      SwitchListTile,
      '后台持续检测直播 PPT（每 2 秒截一帧）',
    );
    expect(app.pptScanner.background, isFalse);
    await tester.tap(bgSwitch);
    await tester.pumpAndSettle();
    expect(app.pptScanner.background, isTrue);

    // 切离「扫签到」页到设置页并切回，验证全局状态与开关保持不变且设置页显示「PPT 扫签到」
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('PPT 扫签到'),
      250,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('PPT 扫签到'), findsOneWidget);
    expect(find.text('飞书 App ID'), findsNothing);

    await tester.tap(find.text('课程助手'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('扫签到'));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, '识别到签到码后自动提交'),
          )
          .value,
      isFalse,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, '后台持续检测直播 PPT（每 2 秒截一帧）'),
          )
          .value,
      isTrue,
    );
    await tester.tap(
      find.widgetWithText(SwitchListTile, '后台持续检测直播 PPT（每 2 秒截一帧）'),
    );
    await tester.pumpAndSettle();
    expect(app.pptScanner.background, isFalse);
  });

  test('旧配置 JSON 含飞书字段时可正常兼容反序列化', () {
    final settings = AppSettings.fromJson({
      'qrAuto': true,
      'qrInterval': 15,
      'qrCooldown': 240,
      'feishuAppId': 'cli_legacy',
      'feishuOpenId': 'ou_legacy',
    });
    expect(settings.qrCooldown, 240);
    expect(settings.toJson().containsKey('feishuAppId'), isFalse);
    expect(settings.toJson().containsKey('qrAuto'), isFalse);
  });

  testWidgets('设置页直连、Linux 中继代理与外网映射模式切换', (tester) async {
    final (app, _) = await createTestApp(tester);

    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('校园网直连'),
      250,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();

    expect(find.text('校园网直连'), findsOneWidget);
    expect(find.text('公网 HTTPS (frp)'), findsOneWidget);
    expect(find.text('P2P 打洞 (EasyTier)'), findsOneWidget);
    expect(find.text('外网映射（兼容）'), findsOneWidget);

    // 切换到 公网 HTTPS (frp)
    await tester.tap(find.text('公网 HTTPS (frp)'));
    await tester.pumpAndSettle();
    expect(find.text('中继 HTTPS 地址'), findsOneWidget);
    expect(find.text('扫码配对'), findsOneWidget);
    expect(find.text('中继控制面板'), findsOneWidget);

    // 填写中继地址并保存
    await tester.enterText(
      find.widgetWithText(TextField, '中继 HTTPS 地址'),
      'https://relay.example.com:8443',
    );
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    expect(app.settings.usingRelay, isTrue);
    expect(app.settings.relayBase, 'https://relay.example.com:8443');
    expect(app.settings.external, isFalse);
    expect(find.text('中继代理'), findsOneWidget);

    // 切换到外网映射（兼容）并保存
    await tester.tap(find.text('外网映射（兼容）'));
    await tester.pumpAndSettle();
    expect(find.text('外网代理主机（不含协议和端口）'), findsOneWidget);
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    expect(app.settings.usingRelay, isFalse);
    expect(app.settings.external, isTrue);
    expect(find.text('外网映射'), findsOneWidget);

    // 切回校园网直连并保存
    await tester.tap(find.text('校园网直连'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    expect(app.settings.usingRelay, isFalse);
    expect(app.settings.external, isFalse);
    expect(find.text('直连'), findsOneWidget);

    // 滚动到中继消息推送区块，验证开关与分类切换
    await tester.scrollUntilVisible(
      find.byType(RelayPushSection),
      250,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();

    expect(find.text('中继消息推送'), findsOneWidget);
    expect(find.byType(RelayPushSection), findsOneWidget);

    final pushSwitch = find.descendant(
      of: find.byType(RelayPushSection),
      matching: find.byType(SwitchListTile),
    );
    expect(app.relayPush.prefs.enabled, isFalse);
    await tester.tap(pushSwitch);
    await tester.pumpAndSettle();
    expect(app.relayPush.prefs.enabled, isTrue);

    final qrLabel = RelayPushCategory.labelOf(RelayPushCategory.qrSign);
    final qrChip = find.widgetWithText(FilterChip, qrLabel);
    expect(app.relayPush.prefs.categories, contains(RelayPushCategory.qrSign));
    await tester.tap(qrChip);
    await tester.pumpAndSettle();
    expect(
      app.relayPush.prefs.categories,
      isNot(contains(RelayPushCategory.qrSign)),
    );
  });
}
