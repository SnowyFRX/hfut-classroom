import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/cli/cli.dart';
import 'package:hfut_live/cli/frames.dart';

void main() {
  test(
    'frame time supports fractional clock time and sorted unique points',
    () {
      expect(parseTime('01:02:03.125'), 3723.125);
      expect(frameTimes(at: '12.5,00:00:01,12.5'), [1.0, 12.5]);
      expect(frameTimes(from: '1', to: '2', every: '0.25'), [
        1.0,
        1.25,
        1.5,
        1.75,
        2.0,
      ]);
      expect(frameTimes(from: '0', to: '0.3', every: '0.1'), hasLength(4));
    },
  );
  test(
    'frame ranges reject unbounded work, conflicting options and invalid clocks',
    () {
      for (final invalid in [
        '-1',
        'NaN',
        'Infinity',
        '1:60',
        '1.5:02',
        'x',
        '',
      ]) {
        expect(() => parseTime(invalid), throwsFormatException);
      }
      expect(
        () => frameTimes(from: '0', to: '10000', every: '0.001'),
        throwsFormatException,
      );
      expect(
        () => frameTimes(from: '0', to: '10', every: '0'),
        throwsFormatException,
      );
      expect(() => frameTimes(at: '1', to: '2'), throwsFormatException);
    },
  );
  test(
    'calendar date rejects normalized impossible dates and includes relative days',
    () {
      expect(() => parseDay('2026-02-30'), throwsFormatException);
      expect(parseDay('2026-10-15'), DateTime(2026, 10, 15));
      expect(parseDay('today').difference(parseDay('yesterday')).inDays, 1);
    },
  );
}
