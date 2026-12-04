import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/course_helper/api/api_service.dart';
import 'package:hfut_live/course_helper/course_helper_bootstrap.dart';
import 'package:hfut_live/main.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/relay/tunnel_models.dart';
import 'package:hfut_live/services/desktop_host_service.dart';
import 'package:hfut_live/ui/desktop_host_section.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show MemoryStorage;

void main() {
  Future<void> pumpUntilIoDone(
    WidgetTester tester, {
    int cycles = 8,
  }) async {
    for (var i = 0; i < cycles; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 35)),
      );
      await tester.pump(const Duration(milliseconds: 35));
    }
  }

  Future<(AppController, Directory)> createTestApp(
    WidgetTester tester, {
    Size size = const Size(1120, 860),
  }) async {
    await initializeDateFormatting('zh_CN');
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('hfut-desktop-host-'),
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
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(() async {
      await tester.runAsync(app.desktopHost.stopHost);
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

  Future<int> freePort() async {
    final sock = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = sock.port;
    await sock.close();
    return port;
  }

  testWidgets('设置页支持 P2P 打洞导入口令、本机中继主机启停及 320px 窄屏零溢出', (tester) async {
    final (app, _) = await createTestApp(tester);
    final port = (await tester.runAsync(freePort))!;

    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    final listScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;

    // 切换到 P2P 打洞并导入口令
    await tester.scrollUntilVisible(
      find.text('P2P 打洞 (EasyTier)'),
      250,
      scrollable: listScrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('P2P 打洞 (EasyTier)'));
    await tester.pumpAndSettle();

    expect(find.text('公网引导节点'), findsOneWidget);
    expect(find.text('P2P 网络名称'), findsOneWidget);

    const share = RelayShareBundle(
      mode: 'p2p',
      p2pPeerUrl: 'tcp://47.104.217.206:11010',
      p2pNetworkName: 'imported-p2p-net',
      p2pNetworkSecret: 'secret-p2p-123',
      p2pTargetVirtualIp: '10.144.144.10',
      p2pTargetPort: 8765,
    );
    await tester.scrollUntilVisible(
      find.text('导入连接口令'),
      -200,
      scrollable: listScrollable,
    );
    await Scrollable.ensureVisible(
      tester.element(find.text('导入连接口令')),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入连接口令'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).last, share.encode());
    await tester.tap(find.text('解析填入'));
    await tester.pumpAndSettle();

    expect(find.text('imported-p2p-net'), findsOneWidget);

    // 滚动到桌面端胖客户端主机区块并启停一次真实内嵌服务
    await tester.scrollUntilVisible(
      find.byType(DesktopHostSection),
      250,
      scrollable: listScrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('本机中继主机（胖客户端模式）'), findsOneWidget);

    final p2pToggle = find.text('启用 EasyTier P2P 打洞发布（--no-tun 免虚拟网卡）');
    await tester.scrollUntilVisible(p2pToggle, 200, scrollable: listScrollable);
    await tester.pumpAndSettle();
    await tester.tap(p2pToggle);
    await tester.pumpAndSettle();

    final portField = find.widgetWithText(
      TextField,
      '本机中继监听端口（1024–65535）',
    );
    await tester.scrollUntilVisible(portField, -120, scrollable: listScrollable);
    await tester.pumpAndSettle();
    await tester.enterText(portField, '$port');

    final genBtn = find.byTooltip('随机生成 64 位管理密钥');
    await tester.scrollUntilVisible(genBtn, 150, scrollable: listScrollable);
    await tester.ensureVisible(genBtn);
    await tester.pumpAndSettle();
    await tester.tap(genBtn);
    await tester.pumpAndSettle();
    ScaffoldMessenger.of(tester.element(genBtn)).clearSnackBars();
    await tester.pumpAndSettle();

    final startBtn = find.text('保存并启动本机主机');
    await tester.scrollUntilVisible(startBtn, 200, scrollable: listScrollable);
    await tester.ensureVisible(startBtn);
    await tester.pumpAndSettle();
    await tester.tap(startBtn);
    await pumpUntilIoDone(tester, cycles: 30);

    final snackTexts = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Text),
          ),
        )
        .map((t) => t.data ?? '')
        .toList();
    expect(
      app.desktopHost.running,
      isTrue,
      reason: 'lastError=${app.desktopHost.lastError}, snacks=$snackTexts',
    );
    expect(app.desktopHost.listeningPort, port);
    expect(find.text('停止本机主机'), findsOneWidget);

    ScaffoldMessenger.of(tester.element(find.text('停止本机主机'))).clearSnackBars();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('停止本机主机'));
    await tester.tap(find.text('停止本机主机'));
    await pumpUntilIoDone(tester, cycles: 20);
    expect(app.desktopHost.running, isFalse);

    // 验证 320px 手机窄屏下不出现 RenderFlex 溢出异常
    tester.view.physicalSize = const Size(320, 720);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机窄屏展开设置折叠项并显示输入框不触发 PageStorage 类型异常', (tester) async {
    final (app, _) = await createTestApp(tester, size: const Size(390, 844));
    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();

    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();

    final listScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;

    final platformSection = find.text('连接学校平台');
    await tester.scrollUntilVisible(
      platformSection,
      200,
      scrollable: listScrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(platformSection);
    await tester.pumpAndSettle();

    final p2pMode = find.text('P2P 打洞 (EasyTier)');
    await tester.scrollUntilVisible(
      p2pMode,
      150,
      scrollable: listScrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(p2pMode);
    await tester.pumpAndSettle();

    expect(find.text('公网引导节点'), findsOneWidget);
    expect(find.byType(DesktopHostSection), findsNothing);

    // 展开中继消息推送折叠项，确保新增引导卡片在手机窄屏不溢出
    final pushSection = find.text('中继消息推送');
    await tester.scrollUntilVisible(
      pushSection,
      200,
      scrollable: listScrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(pushSection);
    await tester.pumpAndSettle();
    expect(find.text('消息推送说明'), findsOneWidget);

    tester.view.physicalSize = const Size(320, 720);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面主机启动后可弹出手机扫码配对二维码并刷新与预览导出口令二维码', (tester) async {
    final (app, _) = await createTestApp(tester);
    final port = (await tester.runAsync(freePort))!;

    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    final listScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;

    await tester.scrollUntilVisible(
      find.byType(DesktopHostSection),
      250,
      scrollable: listScrollable,
    );
    await tester.pumpAndSettle();

    // 未启动时点手机扫码配对应弹出清晰提示
    final mobilePairBtn = find.text('手机扫码配对');
    await tester.scrollUntilVisible(
      mobilePairBtn,
      200,
      scrollable: listScrollable,
    );
    await tester.ensureVisible(mobilePairBtn);
    await tester.pumpAndSettle();
    await tester.tap(mobilePairBtn);
    await tester.pumpAndSettle();
    expect(find.textContaining('保存并启动本机主机'), findsWidgets);
    ScaffoldMessenger.of(tester.element(mobilePairBtn)).clearSnackBars();
    await tester.pumpAndSettle();

    // 配置端口、公网 HTTPS 入口并生成管理密钥后启动主机
    final portField = find.widgetWithText(
      TextField,
      '本机中继监听端口（1024–65535）',
    );
    await tester.scrollUntilVisible(portField, -200, scrollable: listScrollable);
    await tester.pumpAndSettle();
    await tester.enterText(portField, '$port');

    final pubField = find.widgetWithText(
      TextField,
      '公网 HTTPS 入口地址（可选，frp 模式下填写）',
    );
    await tester.enterText(pubField, 'https://pair-ui.example.org');

    final genBtn = find.byTooltip('随机生成 64 位管理密钥');
    await tester.scrollUntilVisible(genBtn, 150, scrollable: listScrollable);
    await tester.ensureVisible(genBtn);
    await tester.pumpAndSettle();
    await tester.tap(genBtn);
    await tester.pumpAndSettle();
    ScaffoldMessenger.of(tester.element(genBtn)).clearSnackBars();
    await tester.pumpAndSettle();

    final startBtn = find.text('保存并启动本机主机');
    await tester.scrollUntilVisible(startBtn, 200, scrollable: listScrollable);
    await tester.ensureVisible(startBtn);
    await tester.pumpAndSettle();
    await tester.tap(startBtn);
    await pumpUntilIoDone(tester, cycles: 30);
    expect(app.desktopHost.running, isTrue);

    ScaffoldMessenger.of(tester.element(find.text('停止本机主机'))).clearSnackBars();
    await tester.pumpAndSettle();

    // 点击导出连接口令应展示二维码图片与口令文本
    await tester.ensureVisible(find.text('导出连接口令'));
    await tester.tap(find.text('导出连接口令'));
    await tester.pumpAndSettle();
    expect(find.text('导出客户端连接口令'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    // 点击手机扫码配对弹出二维码及操作按钮
    await tester.scrollUntilVisible(
      mobilePairBtn,
      -200,
      scrollable: listScrollable,
    );
    await Scrollable.ensureVisible(
      tester.element(mobilePairBtn),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(mobilePairBtn);
    await pumpUntilIoDone(tester, cycles: 15);
    expect(find.text('手机扫码配对本机主机'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    expect(find.text('刷新配对码'), findsOneWidget);
    expect(find.text('复制配对口令'), findsOneWidget);

    await tester.tap(find.text('刷新配对码'));
    await pumpUntilIoDone(tester, cycles: 15);
    expect(find.text('手机扫码配对本机主机'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    ScaffoldMessenger.of(tester.element(mobilePairBtn)).clearSnackBars();
    await tester.pumpAndSettle();

    final stopBtn = find.text('停止本机主机');
    await Scrollable.ensureVisible(
      tester.element(stopBtn),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(stopBtn);
    await pumpUntilIoDone(tester, cycles: 20);
    expect(app.desktopHost.running, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('客户端导入含设备凭证的配对口令后自动保存配置并连接本机中继', (tester) async {
    final savedHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = savedHttpOverrides);

    final hostRoot = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('hfut-pair-target-'),
    ))!;
    final hostStorage = MemoryStorage(hostRoot);
    await tester.runAsync(() async {
      await hostStorage.setSecret(
        DesktopRelayHostService.ownerKeySecret,
        DesktopRelayHostService.generateRandomHex(32),
      );
      await hostStorage.setSecret(
        DesktopRelayHostService.accessKeySecret,
        'gw-auto-pair-key',
      );
    });
    final host = DesktopRelayHostService(storage: hostStorage);
    final port = (await tester.runAsync(freePort))!;
    await tester.runAsync(
      () => host.startHost(
        AppSettings(
          downloadDirectory: hostRoot.path,
          hostPort: port,
          hostPublicUrl: 'http://127.0.0.1:$port',
          hostP2pEnabled: false,
          hostFrpEnabled: false,
        ),
      ),
    );
    final token = (await tester.runAsync(host.issueLocalDeviceToken))!;
    addTearDown(() async {
      await tester.runAsync(host.stopHost);
      host.dispose();
      try {
        await hostRoot.delete(recursive: true);
      } catch (_) {}
    });

    final pairBundle = RelayShareBundle(
      mode: 'https',
      relayUrl: 'http://127.0.0.1:$port',
      accessKey: 'gw-auto-pair-key',
      deviceToken: token,
    ).encode();

    final (app, _) = await createTestApp(tester);
    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    final listScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    final importBtn = find.text('导入连接口令');
    await tester.scrollUntilVisible(
      importBtn,
      250,
      scrollable: listScrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(importBtn);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      pairBundle,
    );
    await tester.tap(find.text('解析填入'));
    await pumpUntilIoDone(tester, cycles: 30);

    expect(app.settings.usingRelay, isTrue);
    expect(app.settings.relayMode, RelayConnectionMode.relayHttps);
    expect(app.settings.relayBase, 'http://127.0.0.1:$port');
    expect(app.connected, isTrue);
    expect(tester.takeException(), isNull);

    app.relayPush.updateConnection(false);
    app.api.close();
    await tester.runAsync(host.stopHost);
    await tester.pump(const Duration(seconds: 5));
  });
}
