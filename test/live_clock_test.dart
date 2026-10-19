import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/services/live_clock.dart';

void main() {
  test(
    'RTMP buffer depth removes startup lag without comparing unrelated PTS',
    () {
      final clock = LiveClock()
        ..anchor('teacher', const Duration(hours: 2))
        ..anchor('ppt', Duration.zero);
      double sample() => clock.rate(
        'ppt',
        const Duration(seconds: 5),
        'teacher',
        const Duration(hours: 2, seconds: 5),
        ahead: const Duration(seconds: 2),
        masterAhead: const Duration(milliseconds: 200),
      );
      expect(sample(), 1);
      expect(sample(), 1);
      expect(sample(), 1.12);
      expect(
        clock.rate(
          'ppt',
          const Duration(seconds: 7),
          'teacher',
          const Duration(hours: 2, seconds: 5),
          ahead: const Duration(milliseconds: 300),
          masterAhead: const Duration(milliseconds: 200),
        ),
        1,
      );
    },
  );
  test(
    'unrelated live PTS origins stay aligned; correct only sustained drift',
    () {
      final clock = LiveClock();
      clock.anchor('teacher', const Duration(hours: 3));
      clock.anchor('ppt', const Duration(seconds: 9));
      expect(
        clock.rate(
          'ppt',
          const Duration(seconds: 19),
          'teacher',
          const Duration(hours: 3, seconds: 10),
        ),
        1,
      );
      // A single stale sample on a low-FPS slide is not a reason to reconnect.
      expect(
        clock.rate(
          'ppt',
          const Duration(seconds: 18),
          'teacher',
          const Duration(hours: 3, seconds: 10),
        ),
        1,
      );
      expect(
        clock.rate(
          'ppt',
          const Duration(seconds: 19),
          'teacher',
          const Duration(hours: 3, seconds: 11),
        ),
        1,
      );
      expect(
        clock.rate(
          'ppt',
          const Duration(seconds: 20),
          'teacher',
          const Duration(hours: 3, seconds: 12),
        ),
        1.08,
      );
      expect(
        clock.rate(
          'ppt',
          const Duration(milliseconds: 21900),
          'teacher',
          const Duration(hours: 3, seconds: 13),
        ),
        1,
      );
      clock.reset();
      expect(
        clock.rate('ppt', Duration.zero, 'teacher', const Duration(hours: 3)),
        1,
      );
    },
  );
  test(
    'an ahead silent feed slows gently and direction changes reset hysteresis',
    () {
      final clock = LiveClock()
        ..anchor('teacher', Duration.zero)
        ..anchor('ppt', Duration.zero);
      expect(
        clock.rate(
          'ppt',
          const Duration(seconds: 2),
          'teacher',
          const Duration(seconds: 1),
        ),
        1,
      );
      expect(
        clock.rate(
          'ppt',
          const Duration(seconds: 3),
          'teacher',
          const Duration(seconds: 2),
        ),
        1,
      );
      expect(
        clock.rate(
          'ppt',
          const Duration(seconds: 4),
          'teacher',
          const Duration(seconds: 3),
        ),
        .92,
      );
      expect(
        clock.rate(
          'ppt',
          const Duration(seconds: 3),
          'teacher',
          const Duration(seconds: 4),
        ),
        1,
      );
    },
  );
}
