import 'dart:async';
import 'dart:convert';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'app_controller.dart';
import 'models/course.dart';
import 'models/live_playback.dart';
import 'services/storage.dart';
import 'ui/app_shell.dart';
import 'ui/common.dart';
import 'ui/workspace_page.dart';

ThemeData classroomTheme() => ThemeData(
  useMaterial3: true,
  brightness: Brightness.dark,
  fontFamily: 'Microsoft YaHei',
  colorScheme: ColorScheme.fromSeed(
    seedColor: accent,
    brightness: Brightness.dark,
    surface: surface,
    primary: accent,
  ),
  scaffoldBackgroundColor: const Color(0xff0c1320),
  dividerColor: lineColor,
  dialogTheme: const DialogThemeData(backgroundColor: Color(0xff121d2e)),
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    fillColor: const Color(0xff101927),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(9),
      borderSide: const BorderSide(color: lineColor),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(9),
      borderSide: const BorderSide(color: lineColor),
    ),
    labelStyle: const TextStyle(color: mutedText, fontSize: 13),
    hintStyle: const TextStyle(color: mutedText, fontSize: 12),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(
      backgroundColor: accent,
      foregroundColor: const Color(0xff10203a),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    ),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: OutlinedButton.styleFrom(
      foregroundColor: accent,
      side: const BorderSide(color: lineColor),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    ),
  ),
  tooltipTheme: const TooltipThemeData(
    waitDuration: Duration(milliseconds: 450),
  ),
  snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
);

class ClassroomApp extends StatelessWidget {
  final AppController controller;
  const ClassroomApp({super.key, required this.controller});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '工大课堂',
    debugShowCheckedModeBanner: false,
    theme: classroomTheme(),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: RepaintBoundary(
      key: const ValueKey('app-preview'),
      child: AppShell(app: controller),
    ),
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
    await controller.shutdown();
    await windowManager.destroy();
  }
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('zh_CN');
  MediaKit.ensureInitialized();
  await windowManager.ensureInitialized();
  final current = await WindowController.fromCurrentEngine();
  final arguments = current.arguments.isEmpty
      ? <String, dynamic>{}
      : jsonMap(jsonDecode(current.arguments));
  final detached = arguments['type'] == 'player';
  await windowManager.waitUntilReadyToShow(
    WindowOptions(
      size: detached ? const Size(960, 620) : const Size(1440, 960),
      minimumSize: detached ? const Size(480, 320) : const Size(900, 720),
      center: true,
      title: detached
          ? '${arguments['title']} · ${jsonMap(arguments['source'])['name']}'
          : '工大课堂',
      backgroundColor: const Color(0xff0c1320),
    ),
    () async {
      await windowManager.show();
    },
  );
  await current.setWindowMethodHandler((call) async {
    if (call.method == 'close') return windowManager.close();
    throw UnsupportedError(call.method);
  });
  if (detached) {
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: classroomTheme(),
        home: DetachedPlayer(
          source: MediaSource.fromJson(jsonMap(arguments['source'])),
          title: '${arguments['title'] ?? '课堂'}',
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
  final storage = await AppStorage.create();
  final controller = AppController(
    storage,
    await storage.loadSettings(),
    demo: args.contains('--demo'),
  );
  await windowManager.setPreventClose(true);
  windowManager.addListener(DesktopLifetime(controller));
  runApp(ClassroomApp(controller: controller));
  unawaited(
    controller.initialize().catchError((Object e) {
      controller.error = '初始化失败：$e';
      controller.ready = true;
      controller.navigate(0);
    }),
  );
}
