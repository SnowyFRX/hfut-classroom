import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:hfut_live/main.dart' as application;
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/services/replay_peers.dart';

Future<void> main([List<String> args = const []]) async {
  // flutter drive uses this real application entrypoint in every engine.
  // Child engines must launch the application rather than another test suite.
  if (args.isNotEmpty && args.first == 'multi_window') {
    await application.main(args);
    return;
  }
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native replay controls, drift correction, offsets and independent windows',
    (tester) async {
      final profile = await Directory.systemTemp.createTemp(
        'hfut-replay-integration-',
      );
      await File('${profile.path}/settings.json').writeAsString(
        jsonEncode({'downloadDirectory': '${profile.path}/downloads'}),
      );
      await application.main(['--demo', '--data-dir', profile.path]);
      await tester.pumpAndSettle();
      final app = tester
          .widget<application.ClassroomApp>(
            find.byType(application.ClassroomApp),
          )
          .controller;
      final playback = app.playback;
      final fixture = '${Directory.current.path}/artifacts/player_fixture.mp4';
      expect(await File(fixture).exists(), isTrue);
      Future<void> pumpOperation(Future<void> operation) async {
        var done = false;
        Object? error;
        operation.then<void>(
          (_) {
            done = true;
          },
          onError: (Object value) {
            error = value;
            done = true;
          },
        );
        for (var i = 0; i < 180 && !done; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (error != null) throw error!;
        expect(done, isTrue, reason: 'Native media operation timed out');
      }

      app.navigate(1);
      await pumpOperation(
        playback.play(null, [
          MediaSource(id: 'ppt', name: 'PPT', url: fixture),
          MediaSource(id: 'teacher', name: '老师', url: fixture),
        ]),
      );
      app.navigate(1);
      await pumpOperation(playback.pauseAll());
      await pumpOperation(
        playback.replay.seek(const Duration(seconds: 2), sourceId: 'ppt'),
      );
      await pumpOperation(playback.replay.setRate(1.5, sourceId: 'teacher'));
      await tester.pump(const Duration(milliseconds: 200));
      for (final tile in playback.tiles) {
        expect(
          (tile.player.state.position.inMilliseconds - 2000).abs(),
          lessThan(180),
        );
        expect(tile.player.state.playing, isFalse);
        expect(tile.player.state.rate, 1.5);
      }
      await pumpOperation(playback.playAll());
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await pumpOperation(playback.pauseAll());
      expect(
        playback.tiles.first.player.state.position.inMilliseconds,
        greaterThan(2300),
      );
      await pumpOperation(playback.openWindow(playback.tiles.last.source));
      debugPrint('Replay verification: independent window joined');
      expect(playback.replay.peers, hasLength(3));
      final remote = playback.replay.peers.whereType<WindowReplayPeer>().single;
      await pumpOperation(
        playback.replayCommand({
          'sourceId': remote.id,
          'action': 'seek',
          'positionMs': 4000,
        }),
      );
      await pumpOperation(
        playback.replay.setOffset('ppt', const Duration(milliseconds: 500)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await remote.refresh();
      debugPrint(
        'Replay verification: remote=${remote.position.inMilliseconds}, ppt=${playback.tiles.first.player.state.position.inMilliseconds}, master=${playback.tiles.last.player.state.position.inMilliseconds}',
      );
      expect((remote.position.inMilliseconds - 4000).abs(), lessThan(200));
      expect(
        (playback.tiles.first.player.state.position.inMilliseconds - 4500)
            .abs(),
        lessThan(200),
      );
      expect(remote.playing, isFalse);
      expect(remote.rate, 1.5);
      await pumpOperation(playback.replay.setEnabled(false));
      await pumpOperation(
        playback.replay.seek(const Duration(seconds: 1), sourceId: 'ppt'),
      );
      expect(
        playback.tiles.last.player.state.position.inMilliseconds,
        closeTo(4000, 200),
      );
      await pumpOperation(playback.replay.setEnabled(true));
      debugPrint(
        'Replay verification: independent controls and re-enable verified',
      );
      await playback.tiles.first.player.seek(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(seconds: 2));
      await pumpOperation(playback.replay.tick());
      expect(
        playback.tiles.first.player.state.position.inMilliseconds,
        closeTo(4500, 200),
      );
      expect((await WindowController.getAll()).length, greaterThanOrEqualTo(2));
      debugPrint('Replay verification: native drift correction verified');
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('回放同步'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('app-preview')),
      );
      final screenshot = await boundary.toImage(pixelRatio: 1);
      final bytes = await screenshot.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '${Directory.current.path}/artifacts/replay_sync_preview.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
      screenshot.dispose();
      debugPrint('Replay verification: screenshot saved, starting shutdown');
      final watch = Stopwatch()..start();
      await pumpOperation(app.shutdown());
      expect(watch.elapsed.inMilliseconds, lessThan(5000));
      debugPrint(
        'Verified native replay group, IPC window, rate/seek/pause, offsets, drift correction and bounded shutdown (${watch.elapsedMilliseconds}ms).',
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
