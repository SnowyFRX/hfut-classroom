import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:hfut_live/main.dart' as application;
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/job.dart';
import 'package:hfut_live/services/credential_vault.dart';
import 'package:hfut_live/services/mobile_services.dart';
import 'package:hfut_live/services/platform_support.dart';
import 'package:hfut_live/services/process_tools.dart';
import 'package:hfut_live/services/job_history.dart';

Future<void> main([List<String> args = const []]) async {
  if (args.isNotEmpty && args.first == 'multi_window') {
    await application.main(args);
    return;
  }
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native portable playback, media tools and secure credentials',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('hfut-port-test-');
      await File('${root.path}/settings.json').writeAsString(
        jsonEncode({'downloadDirectory': '${root.path}/downloads'}),
      );
      await application.main(['--demo', '--data-dir', root.path]);
      await tester.pumpAndSettle();
      final app = tester
          .widget<application.ClassroomApp>(
            find.byType(application.ClassroomApp),
          )
          .controller;
      final screenshots = <String, String>{};
      Future<void> capture(String name) async {
        await tester.pump();
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('app-preview')),
        );
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        screenshots[name] = base64Encode(data!.buffer.asUint8List());
        image.dispose();
        expect(tester.takeException(), isNull);
      }

      final vault = Platform.isAndroid
          ? const AndroidCredentialVault(namespace: 'HFUTClassroom.PortTest')
          : const CredentialVault(namespace: 'HFUTClassroom.PortTest');
      await vault.write('roundtrip', 'test-secret-中文');
      expect(await vault.read('roundtrip'), 'test-secret-中文');
      await vault.delete('roundtrip');
      expect(await vault.read('roundtrip'), isNull);
      debugPrint('Portable verification: secure credentials OK');
      await capture('calendar');
      for (var page = 1; page < 5; page++) {
        app.navigate(page);
        await tester.pumpAndSettle();
        await capture('page-$page');
      }
      await app.setAppearance(app.appearance.copyWith(mode: ThemeMode.dark));
      app.navigate(0);
      await tester.pumpAndSettle();
      await capture('dark-calendar');
      await app.setAppearance(app.appearance.copyWith(mode: ThemeMode.light));
      final fixture = Platform.isAndroid
          ? '${root.path}/fixture.mp4'
          : '${Directory.current.path}/artifacts/player_fixture.mp4';
      if (Platform.isAndroid) {
        final client = Dio();
        await client.download(
          'http://10.0.2.2:38683/player_fixture.mp4',
          fixture,
        );
        client.close();
      }
      expect(await File(fixture).exists(), isTrue);
      final tools = ProcessTools(app.settings);
      final info = await tools.probe(fixture, Cancellation());
      expect(info['hasAudio'], isTrue);
      expect(info['width'], 640);
      final audio = await tools.convert(
        source: fixture,
        destination: '${root.path}/audio.mp3',
        audio: true,
        cancel: Cancellation(),
      );
      expect(await File(audio).length(), greaterThan(1000));
      final image = await tools.frame(
        source: fixture,
        destination: '${root.path}/frame.png',
        seconds: 2,
        cancel: Cancellation(),
      );
      expect(image['actualMs'], isNotNull);
      final png = await File('${root.path}/frame.png').readAsBytes();
      expect(png.take(4).toList(), [137, 80, 78, 71]);
      debugPrint(
        'Portable verification: probe, MP3 conversion and frame export OK',
      );
      final sources = [
        MediaSource(id: 'fixture-ppt', name: 'PPT', url: fixture),
        MediaSource(id: 'fixture-teacher', name: '教师', url: fixture),
      ];
      app.navigate(1);
      final opening = app.playback.play(null, sources);
      var opened = false;
      unawaited(
        opening.then(
          (_) => opened = true,
          onError: (Object _) => opened = true,
        ),
      );
      for (var i = 0; i < 100 && !opened; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await opening.timeout(const Duration(seconds: 25));
      await Future<void>.delayed(const Duration(seconds: 1));
      await app.playback.pauseAll();
      await tester.pumpAndSettle();
      expect(app.playback.tiles, hasLength(2));
      expect(app.playback.tiles.first.player.state.width, 640);
      expect(app.playback.tiles.last.muted, isFalse);
      expect(
        await app.playback.tiles.last.player.screenshot(format: 'image/png'),
        isNotNull,
      );
      await capture('player');
      if (AppPlatform.desktop) {
        await app.playback.openWindow(sources.last);
        expect(app.playback.replay.peers.length, 3);
        debugPrint(
          'Portable verification: independent window registered and ready',
        );
      }
      await app.playback.clear();
      app.navigate(3);
      final queued = app.jobs.enqueue(
        title: '本地媒体验证',
        course: '验证课程',
        source: MediaSource(id: 'queued-fixture', name: '教师画面', url: fixture),
        kind: JobKind.audio,
      );
      for (var i = 0; i < 100 && queued.active; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(queued.status, JobStatus.completed, reason: queued.error);
      expect(app.error, isEmpty);
      await tester.pumpAndSettle();
      await capture('completed-job');
      app.navigate(0);
      await tester.pumpAndSettle();
      binding.reportData = {
        'platform': Platform.operatingSystem,
        'credentials': true,
        'mediaTools': true,
        'embeddedPlayback': true,
        'multiWindow': AppPlatform.desktop,
        'jobQueue': true,
        'screenshots': screenshots,
      };
      await app.shutdown();
      final restored = await JobHistory(app.storage).load();
      expect(
        restored.any(
          (job) => job.id == queued.id && job.status == JobStatus.completed,
        ),
        isTrue,
      );
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
