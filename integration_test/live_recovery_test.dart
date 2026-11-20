import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/main.dart' as application;
import 'package:hfut_live/models/course.dart';
import 'package:integration_test/integration_test.dart';

Future<void> main() async {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'live stream reconnects when a publisher drops mid-playback',
    (tester) async {
      // Use the same local MP4 fixture as the desktop playback test. This
      // endpoint behaves like live input, disconnecting after the first run.
      final fixture = File('artifacts/player_fixture.mp4');
      expect(await fixture.exists(), isTrue);
      final bytes = await fixture.readAsBytes();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final root = await Directory.systemTemp.createTemp('hfut-recovery-test-');
      var attempts = 0;
      server.listen((request) async {
        attempts++;
        final response = request.response;
        final range = request.headers.value(HttpHeaders.rangeHeader);
        final start =
            int.tryParse(
              RegExp(r'bytes=(\d+)-').firstMatch(range ?? '')?.group(1) ?? '',
            ) ??
            0;
        if (start >= bytes.length) {
          response.statusCode = 416;
        } else {
          response.headers.contentType = ContentType('video', 'mp4');
          response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          response.contentLength = bytes.length - start;
          if (range != null) {
            response.statusCode = 206;
            response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-${bytes.length - 1}/${bytes.length}',
            );
          }
          response.add(bytes.sublist(start));
        }
        await response.close();
      });
      await application.main(['--demo', '--data-dir', root.path]);
      await tester.pumpAndSettle();
      final app = tester
          .widget<application.ClassroomApp>(
            find.byType(application.ClassroomApp),
          )
          .controller;
      try {
        app.navigate(1);
        final opening = app.playback.play(null, [
          MediaSource(
            id: 'unstable',
            name: '老师',
            live: true,
            url: 'http://127.0.0.1:${server.port}/live.mp4',
          ),
        ]);
        Future<void> eventually(
          bool Function() condition,
          Duration limit,
        ) async {
          final watch = Stopwatch()..start();
          while (!condition() && watch.elapsed < limit) {
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          expect(
            condition(),
            isTrue,
            reason:
                'HTTP requests $attempts. '
                '${app.playback.tiles.map((t) => [t.error, t.connectionNote, t.player.state.position])}',
          );
        }

        await eventually(
          () => app.playback.tiles.firstOrNull?.hasPlayedLive == true,
          const Duration(seconds: 20),
        );
        await opening;
        final tile = app.playback.tiles.single;
        final generation = tile.generation;
        await eventually(
          () => tile.player.state.position > const Duration(seconds: 1),
          const Duration(seconds: 8),
        );
        await eventually(
          () =>
              attempts >= 2 &&
              tile.generation > generation &&
              !tile.connecting &&
              !tile.waitingForLive &&
              tile.player.state.position > const Duration(seconds: 1),
          const Duration(seconds: 30),
        );
        expect(tile.error, isEmpty);
        await app.playback.remove(tile);
        final finalAttempts = attempts;
        await Future<void>.delayed(const Duration(seconds: 3));
        expect(attempts, finalAttempts);
      } finally {
        await app.shutdown();
        await server.close(force: true);
        await root.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
