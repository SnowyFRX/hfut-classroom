import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:hfut_live/main.dart' as application;
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/live_playback.dart';
import 'package:hfut_live/services/process_tools.dart';
import 'package:hfut_live/services/credential_vault.dart';

Future<void> main([List<String> args = const []]) async {
  if (args.isNotEmpty && args.first == 'multi_window') {
    await application.main(args);
    return;
  }
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Windows calendar, embedded decoding, multi-window and FFmpeg export',
    (tester) async {
      final profile = await Directory.systemTemp.createTemp(
        'hfut-desktop-test-',
      );
      await File('${profile.path}/settings.json').writeAsString(
        '{"downloadDirectory":${jsonEncode('${profile.path}/downloads')}}',
      );
      await application.main(['--demo', '--data-dir', profile.path]);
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
      await tester.pump(const Duration(milliseconds: 200));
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
      debugPrint('Desktop verification: frames and audio OK');
      await app.playback.openWindow(sources.last);
      debugPrint('Desktop verification: first detached window created');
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

      // Fail RTMP deliberately, then decode a real local HTTP HLS fixture.
      // No school streams or account credentials are involved in this test.
      final hlsRoot = Directory('${output.path}/hls_fixture');
      await hlsRoot.create(recursive: true);
      final generated = await Process.run('ffmpeg', [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-i',
        fixture,
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        '-g',
        '25',
        '-sc_threshold',
        '0',
        '-c:a',
        'aac',
        '-f',
        'hls',
        '-hls_time',
        '1',
        '-hls_list_size',
        '0',
        '-hls_segment_filename',
        '${hlsRoot.path}/segment_%03d.ts',
        '${hlsRoot.path}/live.m3u8',
      ]);
      expect(generated.exitCode, 0, reason: '${generated.stderr}');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final name = request.uri.pathSegments.lastOrNull ?? '';
        final file = File('${hlsRoot.path}/$name');
        if (!RegExp(r'^(live\.m3u8|segment_\d+\.ts)$').hasMatch(name) ||
            !await file.exists()) {
          request.response.statusCode = 404;
        } else {
          request.response.contentLength = await file.length();
          await request.response.addStream(file.openRead());
        }
        await request.response.close();
      });
      final closedPort = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final failedRtmp = 'rtmp://127.0.0.1:${closedPort.port}/live/test';
      await closedPort.close();
      final hlsUrl = 'http://127.0.0.1:${server.port}/live.m3u8';
      final liveSource = MediaSource(
        id: 'live-fixture',
        name: '老师直播',
        url: hlsUrl,
        alternativeUrls: [failedRtmp],
        live: true,
      );
      Future<void> pumpOpening(Future<void> operation) async {
        var done = false;
        Object? failure;
        unawaited(
          operation.then(
            (_) => done = true,
            onError: (Object e) {
              failure = e;
              done = true;
            },
          ),
        );
        for (var i = 0; i < 250 && !done; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (failure != null) throw failure!;
        await operation.timeout(const Duration(seconds: 1));
      }

      await pumpOpening(app.playback.play(null, [liveSource]));
      final tile = app.playback.tiles.single;
      final native = tile.player.platform as NativePlayer;
      expect(tile.activeUrl, hlsUrl);
      expect(tile.connectionNote, '已回退到 HLS');
      expect(tile.player.state.width, 640);
      expect(await native.getProperty('cache-pause'), 'no');
      expect(await native.getProperty('cache-on-disk'), 'no');
      expect(double.parse(await native.getProperty('cache-secs')), .25);
      expect(
        await native.getProperty('demuxer-lavf-o'),
        contains('live_start_index=-1'),
      );
      await pumpOpening(
        app.playback.updateLivePolicy(
          LivePlaybackStrategy.smooth,
          LiveTransport.hls,
        ),
      );
      expect(tile.activeUrl, hlsUrl);
      expect(await native.getProperty('cache-pause'), 'yes');
      expect(double.parse(await native.getProperty('cache-secs')), 8);
      expect(
        await native.getProperty('demuxer-lavf-o'),
        contains('live_start_index=-3'),
      );
      await pumpOpening(app.playback.catchUpLive());
      expect(tile.error, isEmpty);
      await app.playback.openWindow(liveSource);
      await tester.pump(const Duration(milliseconds: 200));
      await Future<void>.delayed(const Duration(seconds: 2));
      expect((await WindowController.getAll()).length, greaterThanOrEqualTo(3));
      expect(tester.takeException(), isNull);
      debugPrint(
        'Desktop verification: live fallback, policy settings, reconnect and detached live window OK',
      );
      await app.playback.shutdown();
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
