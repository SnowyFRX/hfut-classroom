import 'dart:async';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:media_kit/media_kit.dart';
import '../models/course.dart';
import 'replay_sync.dart';

/// mpv acknowledges seek before publishing the new playhead. Wait for that
/// state before later group commands use it as their reference clock.
Future<void> seekReplayPlayer(Player player, Duration target) async {
  final settled = Completer<void>();
  final alreadyThere =
      (player.state.position - target).inMilliseconds.abs() <= 100;
  final subscription = player.stream.position.listen((position) {
    if ((position - target).inMilliseconds.abs() <= 250 &&
        !settled.isCompleted) {
      settled.complete();
    }
  });
  try {
    await player.seek(target);
    if (!alreadyThere) {
      await settled.future.timeout(
        const Duration(milliseconds: 1400),
        onTimeout: () {},
      );
    }
  } finally {
    await subscription.cancel();
  }
}

class LocalReplayPeer extends ReplayPeer {
  @override
  final String id;
  @override
  final String name;
  final Player player;
  final bool Function() available;
  LocalReplayPeer(this.id, this.name, this.player, this.available);
  @override
  Duration get position => player.state.position;
  @override
  Duration get duration => player.state.duration;
  @override
  bool get playing => player.state.playing;
  @override
  bool get buffering => player.state.buffering;
  @override
  bool get ready => available() && duration > Duration.zero;
  @override
  double get rate => player.state.rate;
  @override
  Future<void> seek(Duration position) => seekReplayPlayer(player, position);
  @override
  Future<void> setPlaying(bool playing) =>
      playing ? player.play() : player.pause();
  @override
  Future<void> setRate(double rate) => player.setRate(rate);
}

class WindowReplayPeer extends ReplayPeer {
  final WindowController window;
  @override
  final String name;
  Map<String, dynamic> snapshot = {};
  DateTime _received = DateTime.now();
  WindowReplayPeer(this.window, this.name);
  @override
  String get id => 'window:${window.windowId}';
  void _update(dynamic value) {
    snapshot = jsonMap(value);
    _received = DateTime.now();
  }

  @override
  Duration get position {
    final elapsed = playing && !buffering
        ? (DateTime.now().difference(_received).inMilliseconds * rate).round()
        : 0;
    final ms = number(snapshot['positionMs']) + elapsed;
    return Duration(
      milliseconds: ms.clamp(
        0,
        duration.inMilliseconds > 0 ? duration.inMilliseconds : 1 << 50,
      ),
    );
  }

  @override
  Duration get duration =>
      Duration(milliseconds: number(snapshot['durationMs']));
  @override
  bool get playing => snapshot['playing'] == true;
  @override
  bool get buffering => snapshot['buffering'] == true;
  @override
  bool get ready => snapshot['ready'] == true;
  @override
  double get rate => (snapshot['rate'] as num? ?? 1).toDouble();
  @override
  Future<void> refresh() async =>
      _update(await window.invokeMethod('replay.state'));
  Future<void> _apply(Map<String, dynamic> value) async =>
      _update(await window.invokeMethod('replay.apply', value));
  @override
  Future<void> seek(Duration position) =>
      _apply({'positionMs': position.inMilliseconds});
  @override
  Future<void> setPlaying(bool playing) => _apply({'playing': playing});
  @override
  Future<void> setRate(double rate) => _apply({'rate': rate});
}
