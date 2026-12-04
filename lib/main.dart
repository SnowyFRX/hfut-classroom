import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'app_controller.dart';
import 'models/course.dart';
import 'models/live_playback.dart';
import 'services/storage.dart';
import 'services/credential_vault.dart';
import 'services/mobile_services.dart';
import 'services/platform_support.dart';
import 'ui/app_shell.dart';
import 'models/appearance.dart';
import 'ui/app_theme.dart';
import 'ui/workspace_page.dart';

ThemeData classroomTheme() =>
    buildClassroomTheme(const AppearanceSettings(), Brightness.light);

class ClassroomApp extends StatefulWidget {
  final AppController controller;
  const ClassroomApp({super.key, required this.controller});
  @override
  State<ClassroomApp> createState() => _ClassroomAppState();
}

class _ClassroomAppState extends State<ClassroomApp> {
  AppearanceSettings? _themeAppearance;
  late ThemeData _light, _dark;
  AppController get controller => widget.controller;
  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<AppearanceSettings>(
        valueListenable: controller.appearanceChanges,
        builder: (context, appearance, _) {
          final old = _themeAppearance;
          // Wallpaper-only drags should repaint the image, not rebuild and
          // animate two complete ThemeData trees on every pointer event.
          if (old == null ||
              old.accentColor != appearance.accentColor ||
              old.background != appearance.background ||
              old.customBackground != appearance.customBackground ||
              old.panelOpacity != appearance.panelOpacity ||
              !mapEquals(old.courseColors, appearance.courseColors)) {
            _light = buildClassroomTheme(appearance, Brightness.light);
            _dark = buildClassroomTheme(appearance, Brightness.dark);
            _themeAppearance = appearance;
          }
          return MaterialApp(
            title: classroomTitle,
            debugShowCheckedModeBanner: false,
            theme: _light,
            darkTheme: _dark,
            themeMode: appearance.mode,
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: RepaintBoundary(
              key: const ValueKey('app-preview'),
              child: AppShell(app: controller),
            ),
          );
        },
      );
}

class DesktopLifetime extends WindowListener {
  final AppController controller;
  bool closing = false;
  DesktopLifetime(this.controller);
  @override
  void onWindowClose() async {
    if (closing) return;
    closing = true;
    // Hide immediately; network/native cleanup must not leave a frozen window.
    try {
      await windowManager.hide();
      await controller.shutdown().timeout(const Duration(seconds: 5));
    } catch (_) {
      // Job changes are persisted as they happen; always finish closing.
    } finally {
      // On Windows destroy() posts WM_QUIT for the entire shared message loop.
      // A normal close tears down this HWND before the Flutter engine exits.
      await windowManager.setPreventClose(false);
      await windowManager.close();
    }
  }
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Android FFmpegKit / FFmpeg',
    ], await rootBundle.loadString('assets/licenses/android-media.txt'));
  });
  await initializeDateFormatting('zh_CN');
  MediaKit.ensureInitialized();
  if (Platform.isAndroid) MobileServices.initialize();
  if (AppPlatform.desktop) await windowManager.ensureInitialized();
  final current = AppPlatform.desktop
      ? await WindowController.fromCurrentEngine()
      : null;
  final arguments = current == null || current.arguments.isEmpty
      ? <String, dynamic>{}
      : jsonMap(jsonDecode(current.arguments));
  final detached = arguments['type'] == 'player';
  final dataIndex = args.indexOf('--data-dir');
  final vault = Platform.isAndroid
      ? const AndroidCredentialVault()
      : const CredentialVault();
  final storage = dataIndex >= 0 && dataIndex + 1 < args.length
      ? AppStorage(Directory(args[dataIndex + 1]), vault: vault)
      : await AppStorage.create(vault: vault);
  await storage.root.create(recursive: true);
  final appearance = AppearanceSettings.fromJson(
    await storage.readJson('appearance.json'),
  );
  final brightness =
      detached ||
          appearance.mode == ThemeMode.dark ||
          (appearance.mode == ThemeMode.system &&
              WidgetsBinding.instance.platformDispatcher.platformBrightness ==
                  Brightness.dark)
      ? Brightness.dark
      : Brightness.light;
  if (AppPlatform.desktop) {
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        size: detached ? const Size(960, 620) : const Size(1440, 960),
        minimumSize: detached ? const Size(480, 320) : const Size(900, 720),
        titleBarStyle: detached ? TitleBarStyle.normal : TitleBarStyle.hidden,
        windowButtonVisibility: detached,
        center: true,
        title: detached
            ? '${arguments['title']} · ${jsonMap(arguments['source'])['name']}'
            : classroomWindowTitle,
        backgroundColor: AppPalette.from(appearance, brightness).canvas,
      ),
      () async {
        await windowManager.show();
      },
    );
  }
  if (current != null) {
    await current.setWindowMethodHandler((call) async {
      if (call.method == 'close') return windowManager.close();
      throw UnsupportedError(call.method);
    });
  }
  if (detached) {
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildClassroomTheme(appearance, Brightness.dark),
        home: DetachedPlayer(
          source: MediaSource.fromJson(jsonMap(arguments['source'])),
          title: '${arguments['title'] ?? '课堂'}',
          parentWindowId: arguments['parentWindowId'] as String?,
          startPosition: Duration(
            milliseconds: number(arguments['startPositionMs']),
          ),
          startPlaying: arguments['startPlaying'] != false,
          startRate: (arguments['startRate'] as num? ?? 1).toDouble(),
          muted: arguments['muted'] == true,
          headers: Map<String, String>.from(jsonMap(arguments['headers'])),
          mediaHeaders: jsonMap(arguments['mediaHeaders']).map(
            (url, headers) =>
                MapEntry(url, Map<String, String>.from(jsonMap(headers))),
          ),
          strategy: LivePlaybackStrategy.parse(arguments['liveStrategy']),
          transport: LiveTransport.parse(arguments['liveTransport']),
        ),
      ),
    );
    return;
  }
  final controller = AppController(
    storage,
    await storage.loadSettings(),
    demo: args.contains('--demo'),
  )..appearance = appearance;
  if (current != null) {
    await current.setWindowMethodHandler((call) async {
      if (call.method == 'close') return windowManager.close();
      if (call.method == 'replay.command') {
        return controller.playback.replayCommand(jsonMap(call.arguments));
      }
      throw UnsupportedError(call.method);
    });
  }
  if (AppPlatform.desktop) {
    await windowManager.setPreventClose(true);
    windowManager.addListener(DesktopLifetime(controller));
  } else {
    AppLifecycleListener(
      onResume: () {
        unawaited(controller.liveSchedule.check());
        unawaited(controller.relayPush.pollOnce());
      },
      onDetach: () => unawaited(controller.shutdown()),
    );
    var backgroundTasks = false;
    void updateBackgroundTasks() {
      final active =
          controller.jobs.jobs.any((job) => job.active) ||
          (controller.pptScanner.background &&
              controller.playback.tiles.any(
                (tile) => tile.source.live && tile.source.isPpt,
              )) ||
          controller.relayPush.activeForBackground ||
          controller.localAutoSign.running;
      if (active == backgroundTasks) return;
      backgroundTasks = active;
      unawaited(
        MobileServices.channel
            .invokeMethod<void>('setBackgroundTasks', active)
            .catchError((Object _) {
              if (!active) return;
              controller.error = '无法启用后台任务通知，请保持应用在前台完成当前任务。';
              controller.navigate(controller.page);
            }),
      );
    }

    controller.jobs.addListener(updateBackgroundTasks);
    controller.pptScanner.addListener(updateBackgroundTasks);
    controller.playback.addListener(updateBackgroundTasks);
    controller.relayPush.addListener(updateBackgroundTasks);
    controller.addListener(updateBackgroundTasks);
  }
  runApp(ClassroomApp(controller: controller));
  unawaited(
    controller.initialize().catchError((Object e) {
      controller.error = '初始化失败：$e';
      controller.ready = true;
      controller.navigate(0);
    }),
  );
}
