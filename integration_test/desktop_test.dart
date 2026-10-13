import 'dart:io';
import 'dart:ui' as ui;
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:hfut_live/main.dart' as application;
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/services/process_tools.dart';
import 'package:hfut_live/services/credential_vault.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Windows calendar, embedded decoding, multi-window and FFmpeg export',
    (tester) async {
      await application.main(['--demo']);
      await tester.pumpAndSettle();
      final app = tester
          .widget<application.ClassroomApp>(
            find.byType(application.ClassroomApp),
          )
          .controller;
      final output = Directory('${Directory.current.path}/artifacts');
      await output.create(recursive: true);
      final frame = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('app-preview')),
      );
      final screenshot = await frame.toImage(pixelRatio: 1.3);
      final png = await screenshot.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '${output.path}/calendar_preview.png',
      ).writeAsBytes(png!.buffer.asUint8List());
      screenshot.dispose();
      final fixture = '${output.path}/player_fixture.mp4';
      expect(await File(fixture).exists(), isTrue);
      const vault = CredentialVault(namespace: 'HFUTClassroomIntegrationTest');
      await vault.write('roundtrip', 'test-secret-中文');
      expect(await vault.read('roundtrip'), 'test-secret-中文');
      await vault.delete('roundtrip');
      debugPrint('Desktop verification: credentials OK');
      final sources = [
        MediaSource(id: 'fixture-ppt', name: 'PPT', url: fixture),
        MediaSource(id: 'fixture-teacher', name: '老师', url: fixture),
      ];
      final opening = app.playback.play(null, sources);
      var opened = false;
      opening.then((_) => opened = true);
      app.navigate(1);
      for (var i = 0; i < 100 && !opened; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await opening.timeout(const Duration(seconds: 25));
      debugPrint('Desktop verification: media opened');
      app.navigate(1);
      await tester.pumpAndSettle();
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(app.playback.tiles, hasLength(2));
      expect(app.playback.tiles.first.player.state.width, 640);
      expect(
        app.playback.tiles.first.player.state.duration.inSeconds,
        greaterThanOrEqualTo(7),
      );
      expect(
        await app.playback.tiles.first.player.screenshot(format: 'image/png'),
        isNotNull,
      );
      expect(app.playback.tiles.first.muted, isTrue);
      expect(app.playback.tiles.last.muted, isFalse);
      await app.playback.openWindow(sources.last);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect((await WindowController.getAll()).length, greaterThanOrEqualTo(2));
      final tools = ProcessTools(app.settings);
      final audio = await tools.convert(
        source: fixture,
        destination: '${output.path}/export_test.mp3',
        audio: true,
        cancel: Cancellation(),
      );
      expect(await File(audio).length(), greaterThan(0));
      final info = await tools.probe(audio, Cancellation());
      expect(info['hasAudio'], isTrue);
      await app.playback.shutdown();
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
