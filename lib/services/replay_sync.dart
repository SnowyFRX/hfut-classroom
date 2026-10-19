import 'dart:async';

abstract class ReplayPeer {
  String get id;
  String get name;
  Duration get position;
  Duration get duration;
  bool get playing;
  bool get buffering;
  bool get ready;
  double get rate;
  Future<void> refresh() async {}
  Future<void> seek(Duration position);
  Future<void> setPlaying(bool playing);
  Future<void> setRate(double rate);
}

/// One media clock for embedded and IPC-backed replay players. All user commands
/// enter here explicitly, so drift corrections cannot feed back as user seeks.
class ReplaySync {
  final void Function() onChanged;
  final bool autoTick;
  final List<ReplayPeer> peers = [];
  final Map<String, Duration> offsets = {};
  final Map<String, DateTime> _lastCorrection = {};
  final Map<String, int> _misses = {};
  Timer? _timer;
  Future<void> _pending = Future.value();
  String? masterId;
  bool enabled = true;
  bool desiredPlaying = false;
  bool waitingForBuffer = false;
  String error = '';
  bool _closed = false;
  bool _ticking = false;
  int _generation = 0;
  ReplaySync({required this.onChanged, this.autoTick = true});
  ReplayPeer? get master =>
      peers.where((p) => p.id == masterId).firstOrNull ?? peers.firstOrNull;
  Duration offset(String id) => offsets[id] ?? Duration.zero;
  Duration get clock =>
      master == null ? Duration.zero : master!.position - offset(master!.id);
  Duration get drift => master == null
      ? Duration.zero
      : Duration(
          microseconds: peers.where((p) => p.ready).fold<int>(0, (largest, p) {
            final delta = (p.position - offset(p.id) - clock).inMicroseconds
                .abs();
            return delta > largest ? delta : largest;
          }),
        );
  void add(ReplayPeer peer, {bool primary = false}) {
    peers.removeWhere((p) => p.id == peer.id);
    peers.add(peer);
    if (masterId == null || primary) masterId = peer.id;
    if (autoTick) {
      _timer ??= Timer.periodic(const Duration(milliseconds: 600), (_) {
        unawaited(tick());
      });
    }
    onChanged();
  }

  void remove(String id) {
    peers.removeWhere((p) => p.id == id);
    offsets.remove(id);
    _lastCorrection.remove(id);
    _misses.remove(id);
    if (masterId == id) masterId = peers.firstOrNull?.id;
    if (peers.isEmpty) {
      _timer?.cancel();
      _timer = null;
    }
    onChanged();
  }

  Future<void> _command(Future<void> Function() operation) {
    final generation = _generation;
    final next = _pending.catchError((_) {}).then((_) async {
      if (_closed || generation != _generation) return;
      error = '';
      await operation();
      if (!_closed) onChanged();
    });
    _pending = next.catchError((Object e) {
      error = '部分画面同步失败，请重新同步或关闭该画面。';
      if (!_closed) onChanged();
    });
    return next;
  }

  Future<void> _each(
    Iterable<ReplayPeer> targets,
    Future<void> Function(ReplayPeer) action,
  ) => Future.wait(
    targets.toList().map(
      (peer) => action(peer).timeout(const Duration(seconds: 2)),
    ),
  );
  Duration _target(ReplayPeer peer, Duration groupTime) {
    final desired = groupTime + offset(peer.id);
    final maximum = peer.duration.inMicroseconds;
    return Duration(
      microseconds: desired.inMicroseconds.clamp(
        0,
        maximum > 0 ? maximum : 1 << 62,
      ),
    );
  }

  bool _inRange(ReplayPeer peer, Duration groupTime) {
    final desired = groupTime + offset(peer.id);
    return desired >= Duration.zero &&
        (peer.duration <= Duration.zero ||
            desired < peer.duration - const Duration(milliseconds: 70));
  }

  Future<void> setEnabled(bool value) => _command(() async {
    enabled = value;
    waitingForBuffer = false;
    if (value && master != null) {
      desiredPlaying = master!.playing;
      final position = clock;
      await _each(peers, (p) async {
        await p.seek(_target(p, position));
        await p.setRate(master!.rate);
        await p.setPlaying(desiredPlaying && _inRange(p, position));
      });
    }
  });
  Future<void> selectMaster(String id) => _command(() async {
    final chosen = peers.where((p) => p.id == id).firstOrNull;
    if (chosen == null) return;
    masterId = id;
    desiredPlaying = chosen.playing;
    if (enabled) await _align();
  });
  Future<void> setOffset(String id, Duration value) => _command(() async {
    if (value.inMinutes.abs() > 10) throw ArgumentError('时间校准范围为前后 10 分钟。');
    offsets[id] = value;
    if (enabled) await _align();
  });
  Future<void> _align() async {
    if (master == null) return;
    final position = clock;
    final rate = master!.rate;
    await _each(peers, (p) async {
      await p.seek(_target(p, position));
      await p.setRate(rate);
      await p.setPlaying(desiredPlaying && _inRange(p, position));
    });
  }

  Future<void> align() => _command(_align);
  Future<void> seek(
    Duration position, {
    String? sourceId,
    bool forceAll = false,
  }) => _command(() async {
    final groupTime =
        position - (sourceId == null ? Duration.zero : offset(sourceId));
    final targets = enabled || sourceId == null || forceAll
        ? peers
        : peers.where((p) => p.id == sourceId);
    await _each(targets, (p) async {
      await p.seek(_target(p, groupTime));
      if (enabled) await p.setPlaying(desiredPlaying && _inRange(p, groupTime));
    });
    _lastCorrection.clear();
  });
  Future<void> setPlaying(bool value, {String? sourceId}) => _command(() async {
    final all = enabled || sourceId == null;
    if (all) {
      desiredPlaying = value;
      waitingForBuffer = false;
    }
    final targets = all ? peers : peers.where((p) => p.id == sourceId);
    var groupTime = clock;
    if (all &&
        value &&
        master != null &&
        master!.duration > Duration.zero &&
        master!.position >= master!.duration) {
      await _each(peers, (p) => p.seek(_target(p, Duration.zero)));
      groupTime = Duration.zero;
    }
    await _each(
      targets,
      (p) =>
          p.setPlaying(value && (!enabled || !all || _inRange(p, groupTime))),
    );
  });
  Future<void> setRate(double value, {String? sourceId}) => _command(() async {
    if (!value.isFinite || value < .25 || value > 4) {
      throw ArgumentError('倍速范围为 0.25–4。');
    }
    await _each(
      enabled || sourceId == null
          ? peers
          : peers.where((p) => p.id == sourceId),
      (p) => p.setRate(value),
    );
  });

  Future<void> tick() async {
    if (_closed || _ticking || peers.isEmpty) return;
    _ticking = true;
    try {
      await _command(() async {
        final snapshot = List.of(peers);
        for (final peer in snapshot) {
          try {
            await peer.refresh().timeout(const Duration(milliseconds: 900));
            _misses.remove(peer.id);
          } catch (_) {
            final count = (_misses[peer.id] ?? 0) + 1;
            _misses[peer.id] = count;
            if (count >= 3) remove(peer.id);
          }
        }
        if (!enabled || peers.length < 2 || master == null || !master!.ready) {
          return;
        }
        final anchor = master!;
        final current = clock;
        bool within(ReplayPeer p) => _inRange(p, current);
        final buffering = peers.any((p) => p.ready && p.buffering && within(p));
        if (desiredPlaying && buffering) {
          if (!waitingForBuffer) {
            waitingForBuffer = true;
            await _each(peers, (p) => p.setPlaying(false));
          }
          return;
        }
        if (waitingForBuffer) {
          waitingForBuffer = false;
          await _each(peers, (p) => p.setPlaying(desiredPlaying && within(p)));
          return;
        }
        if (anchor.duration > Duration.zero &&
            anchor.position >=
                anchor.duration - const Duration(milliseconds: 70)) {
          if (desiredPlaying || peers.any((p) => p.playing)) {
            desiredPlaying = false;
            await _each(peers, (p) => p.setPlaying(false));
          }
          return;
        }
        final now = DateTime.now();
        for (final peer in List.of(peers)) {
          if (!peer.ready ||
              peer.id == anchor.id ||
              peer.buffering ||
              !within(peer)) {
            if (peer.ready && !within(peer) && peer.playing) {
              await peer.setPlaying(false);
            }
            continue;
          }
          final difference = (peer.position - _target(peer, current))
              .inMilliseconds
              .abs();
          final last = _lastCorrection[peer.id];
          if (difference > 350 &&
              (last == null || now.difference(last).inMilliseconds > 1800)) {
            _lastCorrection[peer.id] = now;
            await peer.seek(_target(peer, current));
          }
          if ((peer.rate - anchor.rate).abs() > .001) {
            await peer.setRate(anchor.rate);
          }
          if (peer.playing != desiredPlaying) {
            await peer.setPlaying(desiredPlaying);
          }
        }
      });
    } catch (_) {
      // Explicit user commands surface errors; periodic correction is best effort.
    } finally {
      _ticking = false;
    }
  }

  void clear() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    peers.clear();
    offsets.clear();
    _lastCorrection.clear();
    _misses.clear();
    masterId = null;
    desiredPlaying = false;
    waitingForBuffer = false;
    if (!_closed) onChanged();
  }

  void close() {
    _closed = true;
    clear();
  }
}
