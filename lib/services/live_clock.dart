/// Uses buffer depth for matching RTMP channels, otherwise relative progress.
/// Inputs may have unrelated timestamp origins; raw positions are not compared.
/// This corrects local lag, not offsets in the school's capture/encoding chain.
class LiveClock {
  final _origins = <String, Duration>{};
  final _stable = <String, int>{};
  void reset() {
    _origins.clear();
    _stable.clear();
  }

  void anchor(String id, Duration position) => _origins[id] = position;
  double rate(
    String id,
    Duration position,
    String master,
    Duration masterPosition, {
    Duration? ahead,
    Duration? masterAhead,
  }) {
    final origin = _origins[id], masterOrigin = _origins[master];
    if (origin == null || masterOrigin == null) return 1;
    final bufferTiming = ahead != null && masterAhead != null;
    final drift = bufferTiming
        ? (masterAhead - ahead).inMilliseconds
        : (position - origin - (masterPosition - masterOrigin)).inMilliseconds;
    if (drift.abs() < 450) {
      _stable[id] = 0;
      return 1;
    }
    final direction = drift < 0 ? -1 : 1;
    final last = _stable[id] ?? 0;
    final count = last.sign == direction ? last + direction : direction;
    _stable[id] = count;
    // Low-FPS slides can report the same position between frames. A single
    // observation must not trigger speed changes or a reconnect.
    if (count.abs() < 3 || drift.abs() < 800) return 1;
    return drift < 0 ? (bufferTiming ? 1.12 : 1.08) : .92;
  }
}
