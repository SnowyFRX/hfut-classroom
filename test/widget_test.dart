import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/main.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/models/live_playback.dart';
import 'package:hfut_live/services/storage.dart';

class MemoryStorage extends AppStorage {
  final Map<String, String> secrets = {};
  final Map<String, dynamic> json = {};
  MemoryStorage(super.root);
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
      final root = Directory.systemTemp;
      final app = AppController(
        MemoryStorage(root),
        AppSettings(downloadDirectory: root.path),
        demo: true,
      );
      await app.initialize();
      tester.view.physicalSize = const Size(1000, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        app.qr.close();
        app.api.close();
        app.dispose();
      });
      await tester.pumpWidget(ClassroomApp(controller: app));
      await tester.pumpAndSettle();
      expect(find.text('课程日历'), findsWidgets);
      expect(tester.takeException(), isNull);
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
      app.navigate(3);
      await tester.pumpAndSettle();
      expect(find.text('导入本地媒体'), findsOneWidget);
      app.navigate(4);
      await tester.pumpAndSettle();
      expect(find.text('保存设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
