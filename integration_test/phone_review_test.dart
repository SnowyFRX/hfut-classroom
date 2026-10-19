import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:hfut_live/main.dart' as application;
import 'package:hfut_live/models/appearance.dart';
import 'package:hfut_live/models/course.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'phone UI, real wallpaper pixels and silent live RTMP',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('hfut-phone-review-');
      await application.main(['--demo', '--data-dir', root.path]);
      await tester.pumpAndSettle();
      final app = tester
          .widget<application.ClassroomApp>(
            find.byType(application.ClassroomApp),
          )
          .controller;
      final screenshots = <String, String>{};
      addTearDown(app.shutdown);
      Future<img.Image> capture(String name) async {
        await tester.pump();
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('app-preview')),
        );
        final image = await boundary.toImage(pixelRatio: 1);
        final png = (await image.toByteData(
          format: ui.ImageByteFormat.png,
        ))!.buffer.asUint8List();
        image.dispose();
        screenshots[name] = base64Encode(png);
        binding.reportData = {'screenshots': screenshots};
        expect(tester.takeException(), isNull, reason: name);
        return img.decodePng(png)!;
      }

      Future<void> tick(int seconds) async {
        for (var i = 0; i < seconds * 5; i++) {
          await tester.pump(const Duration(milliseconds: 200));
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }

      await capture('calendar');
      await tester.tap(find.byTooltip('筛选课程'));
      await tester.pumpAndSettle();
      await capture('filters');
      await tester.tap(find.text('查看结果'));
      await tester.pumpAndSettle();
      for (final page in [2, 3, 4]) {
        app.navigate(page);
        await tester.pumpAndSettle();
        await capture('page-$page');
      }
      final wallpaper = img.Image(width: 40, height: 40);
      img.fill(wallpaper, color: img.ColorRgb8(30, 100, 220));
      final file = File('${root.path}/wallpaper.png');
      await file.writeAsBytes(img.encodePng(wallpaper));
      await app.setAppearance(
        app.appearance.copyWith(
          background: AppBackground.image,
          imagePath: file.path,
          imageOpacity: 0,
        ),
      );
      await tester.pumpAndSettle();
      final off = await capture('wallpaper-off');
      await app.setAppearance(app.appearance.copyWith(imageOpacity: 1));
      await tester.pumpAndSettle();
      final on = await capture('wallpaper-on');
      expect(
        (on.getPixel(4, 150).r - off.getPixel(4, 150).r).abs(),
        greaterThan(100),
      );
      final slider = find.byKey(const ValueKey('wallpaper-opacity'));
      await tester.ensureVisible(slider);
      await tester.pumpAndSettle();
      final drag = await tester.startGesture(tester.getCenter(slider));
      await drag.moveBy(const Offset(-28, 0));
      await tester.pump();
      expect(app.appearance.imageOpacity, lessThan(.8));
      expect(
        tester
            .widget<Opacity>(find.byKey(const ValueKey('wallpaper-strength')))
            .opacity,
        app.appearance.imageOpacity,
      );
      await capture('wallpaper-dragging');
      await drag.up();
      await tester.pumpAndSettle();
      final saved = jsonDecode(
        await File('${root.path}/appearance.json').readAsString(),
      );
      expect(saved['imageOpacity'], app.appearance.imageOpacity);
      await app.setAppearance(
        app.appearance.copyWith(background: AppBackground.paper),
      );
      app.navigate(1);
      await tester.pumpAndSettle();
      final opening = app.playback.play(null, const [
        MediaSource(
          id: 'live-ppt',
          name: 'PPT 课件',
          url: 'rtmp://10.0.2.2:19359/live/ppt',
          live: true,
        ),
        MediaSource(
          id: 'live-teacher',
          name: '教师画面',
          url: 'rtmp://10.0.2.2:19359/live/teacher',
          live: true,
        ),
      ]);
      var opened = false;
      unawaited(
        opening.then(
          (_) => opened = true,
          onError: (Object _) => opened = true,
        ),
      );
      for (var i = 0; i < 120 && !opened; i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await opening.timeout(const Duration(seconds: 30));
      await tick(4);
      final ppt = app.playback.tiles.first, teacher = app.playback.tiles.last;
      expect(ppt.hasAudio, isFalse);
      expect(teacher.hasAudio, isTrue);
      expect(teacher.muted, isFalse);
      expect(ppt.error, isEmpty);
      final native = ppt.player.platform as dynamic;
      expect(await native.getProperty('video-sync'), 'audio');
      Future<Map<String, Object?>> nativeState() async {
        final states = <String, Object?>{};
        for (final tile in app.playback.tiles) {
          final properties = <String, Object?>{
            'positionMs': tile.player.state.position.inMilliseconds,
          };
          for (final key in [
            'pause',
            'core-idle',
            'paused-for-cache',
            'seeking',
            'time-pos',
            'video-pts',
            'demuxer-start-time',
            'demuxer-cache-state',
            'vo',
            'vo-configured',
            'eof-reached',
          ]) {
            try {
              properties[key] = await (tile.player.platform as dynamic)
                  .getProperty(key);
            } catch (_) {}
          }
          states[tile.source.id] = properties;
        }
        return states;
      }

      debugPrint('LIVE_BEFORE: ${jsonEncode(await nativeState())}');
      await capture('live-focus');
      final before = ppt.player.state.position;
      await tick(5);
      final diagnostics = await nativeState();
      debugPrint('LIVE_AFTER: ${jsonEncode(diagnostics)}');
      binding.reportData = {
        'screenshots': screenshots,
        'liveDiagnostics': diagnostics,
      };
      expect(
        ppt.player.state.position - before,
        greaterThan(const Duration(seconds: 2)),
      );
      await tester.tap(find.byTooltip('上下分屏'));
      await tester.pump();
      await capture('live-split');
      await tester.tap(find.byTooltip('播放设置'));
      await tester.pumpAndSettle();
      await capture('playback-options');
      expect(find.text('这路画面没有音轨'), findsOneWidget);
      Navigator.pop(tester.element(find.text('播放设置').last));
      await tester.pumpAndSettle();
      await app.playback.pauseAll();
      await tick(1);
      await app.playback.playAll();
      final resumed = ppt.player.state.position;
      await tick(3);
      expect(ppt.player.state.position, greaterThan(resumed));
      // Stall only the silent feed and verify correction without seeking RTMP.
      await ppt.player.pause();
      await tick(2);
      await ppt.player.play();
      await tick(5);
      expect(ppt.player.state.rate, greaterThanOrEqualTo(1));
      expect(ppt.error, isEmpty);
      final reconnect = app.playback.catchUpLive();
      var reconnected = false;
      unawaited(
        reconnect.then(
          (_) => reconnected = true,
          onError: (Object _) => reconnected = true,
        ),
      );
      for (var i = 0; i < 100 && !reconnected; i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await reconnect.timeout(const Duration(seconds: 25));
      await tick(2);
      expect(ppt.hasAudio, isFalse);
      expect(ppt.error, isEmpty);
      await app.playback.clear();
      // Enter a classroom before its publisher exists. The UI must stay usable
      // and the same tile should join when the signal becomes available.
      final waiting = app.playback.play(null, const [
        MediaSource(
          id: 'late',
          name: 'PPT 未开播',
          url: 'rtmp://10.0.2.2:19359/live/late',
          live: true,
        ),
      ]);
      var waitingDone = false;
      unawaited(
        waiting.then(
          (_) => waitingDone = true,
          onError: (Object _) => waitingDone = true,
        ),
      );
      for (var i = 0; i < 90 && !waitingDone; i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await waiting.timeout(const Duration(seconds: 20));
      final late = app.playback.tiles.single;
      expect(late.waitingForLive, isTrue);
      await capture('waiting-for-live');
      app.navigate(0);
      await tester.pumpAndSettle();
      expect(find.byTooltip('下一周'), findsOneWidget);
      app.navigate(1);
      await tester.pumpAndSettle();
      final client = HttpClient();
      final response = await (await client.getUrl(
        Uri.parse('http://10.0.2.2:38683/control/start-late'),
      )).close();
      expect(response.statusCode, 200);
      await response.drain<void>();
      client.close();
      for (var i = 0; i < 24 && (late.waitingForLive || late.connecting); i++) {
        await tick(1);
      }
      expect(late.waitingForLive, isFalse);
      expect(late.error, isEmpty);
      expect(late.player.state.width, 640);
      await app.playback.clear();
      // Cancel while the native open is pending; no later retry can resurrect it.
      final pending = app.playback.play(null, const [
        MediaSource(
          id: 'cancel-live',
          name: '未开播',
          url: 'rtmp://10.0.2.2:19359/live/never',
          live: true,
        ),
      ]);
      await tick(1);
      final closing = app.playback.clear();
      await tester.pump();
      expect(app.playback.tiles, isEmpty);
      await closing.timeout(const Duration(seconds: 6));
      await pending.timeout(const Duration(seconds: 6));
      await tick(2);
      expect(app.playback.tiles, isEmpty);
      await app.shutdown();
      binding.reportData = {
        'phoneUi': true,
        'silentRtmp': true,
        'wallpaperPixels': true,
        'enterBeforeLive': true,
        'cancelPendingLive': true,
        'screenshots': screenshots,
      };
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
