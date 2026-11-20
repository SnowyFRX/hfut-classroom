/// Tracks playback progress independently of the native player's buffering flag.
/// mpv can retain the last frame and stop emitting events after a network fault.
class LiveHealth {
  Duration? _position;
  Duration _lastProgress = Duration.zero;

  bool hasRecentProgress(Duration now, Duration limit) =>
      _position != null && now - _lastProgress < limit;

  void reset(Duration now) {
    _position = null;
    _lastProgress = now;
  }

  bool stalled({
    required Duration now,
    required Duration position,
    required Duration limit,
    required bool requestedPlaying,
    bool terminal = false,
  }) {
    if (!requestedPlaying) {
      reset(now);
      return false;
    }
    if (terminal) return true;
    final previous = _position;
    if (previous == null || position != previous) {
      _position = position;
      _lastProgress = now;
    }
    return now - _lastProgress >= limit;
  }
}
