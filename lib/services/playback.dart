import 'dart:async';
import 'dart:convert';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../models/course.dart';
import 'hfut_api.dart';

class PlaybackTile {
  final MediaSource source;
  final Player player;
  final VideoController video;
  final StreamSubscription<String> errors;
  String error = '';
  bool muted = true;
  PlaybackTile._(this.source, this.player, this.video, this.errors);
  static PlaybackTile create(MediaSource source, void Function() notify) {
    final player = Player(
      configuration: PlayerConfiguration(title: source.name),
    );
    final video = VideoController(player);
    late PlaybackTile tile;
    final errors = player.stream.error.listen((message) {
      tile.error = message.replaceAll(
        RegExp(r'(https?|rtmp|rtsp)://\S+'),
        '[媒体地址]',
      );
      notify();
    });
    tile = PlaybackTile._(source, player, video, errors);
    return tile;
  }

  Future<void> dispose() async {
    await errors.cancel();
    await player.dispose();
  }
}

class PlaybackController extends ChangeNotifier {
  final HfutApi api;
  String title = '';
  Course? course;
  final List<PlaybackTile> tiles = [];
  int columns = 2;
  bool syncSeek = true;
  final List<WindowController> _windows = [];
  bool _closed = false;
  PlaybackController(this.api);
  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> play(
    Course? course,
    List<MediaSource> sources, {
    bool add = false,
  }) async {
    if (!add) await clear();
    this.course = course;
    title = course?.subject ?? sources.firstOrNull?.name ?? '本地播放';
    final audioIndex = sources.indexWhere(
      (s) =>
          !s.isPpt &&
          (RegExp(
                r'老师|教师|TEACHER|PGM',
                caseSensitive: false,
              ).hasMatch(s.name) ||
              s.audio),
    );
    for (final (index, source) in sources.indexed) {
      if (tiles.any((t) => t.source.id == source.id)) continue;
      final tile = PlaybackTile.create(source, _notify);
      tiles.add(tile);
      _notify();
      // media_kit initializes video textures after the next Flutter frame.
      WidgetsBinding.instance.scheduleFrame();
      tile.muted =
          add && tiles.length > 1 || index != (audioIndex < 0 ? 0 : audioIndex);
      await tile.player.setVolume(tile.muted ? 0 : 100);
      await tile.player.open(
        Media(source.url, httpHeaders: api.mediaHeaders(source.url)),
      );
    }
    _notify();
  }

  Future<void> clear() async {
    final old = List.of(tiles);
    tiles.clear();
    await Future.wait(old.map((t) => t.dispose()));
    _notify();
  }

  Future<void> remove(PlaybackTile tile) async {
    tiles.remove(tile);
    await tile.dispose();
    _notify();
  }

  Future<void> setAudio(PlaybackTile chosen) async {
    final enabled = chosen.muted;
    for (final tile in tiles) {
      tile.muted = tile != chosen || !enabled;
      await tile.player.setVolume(tile.muted ? 0 : 100);
    }
    _notify();
  }

  Future<void> seek(Duration position) async {
    await Future.wait(
      tiles.where((t) => !t.source.live).map((t) => t.player.seek(position)),
    );
  }

  Future<void> pauseAll() async {
    await Future.wait(tiles.map((t) => t.player.pause()));
  }

  Future<void> playAll() async {
    await Future.wait(tiles.map((t) => t.player.play()));
  }

  Future<void> openWindow(MediaSource source, {bool transfer = false}) async {
    final window = await WindowController.create(
      WindowConfiguration(
        hiddenAtLaunch: true,
        arguments: jsonEncode({
          'type': 'player',
          'title': title,
          'source': source.toJson(),
          'headers': api.mediaHeaders(source.url),
        }),
      ),
    );
    _windows.add(window);
    await window.show();
    if (transfer) {
      final tile = tiles.where((t) => t.source.id == source.id).firstOrNull;
      if (tile != null) await remove(tile);
    }
  }

  Future<void> shutdown() async {
    _closed = true;
    await clear();
    for (final window in _windows) {
      try {
        await window.invokeMethod('close');
      } catch (_) {
        /* Window may already be closed. */
      }
    }
    _windows.clear();
  }
}
