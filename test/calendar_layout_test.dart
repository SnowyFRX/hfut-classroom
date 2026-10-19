import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/services/calendar_layout.dart';

Course event(String id, String start, String end) =>
    Course({'id': id, 'startTime': start, 'endTime': end});
void main() {
  test('connected overlap chains use distinct lanes and reuse a free lane', () {
    final layout = CalendarWeekLayout([
      event('a', '2026-10-12T08:00:00', '2026-10-12T09:00:00'),
      event('b', '2026-10-12T08:30:00', '2026-10-12T10:00:00'),
      event('c', '2026-10-12T09:00:00', '2026-10-12T09:45:00'),
      event('d', '2026-10-12T10:00:00', '2026-10-12T11:00:00'),
    ], DateTime(2026, 10, 12));
    final day = layout.days.first;
    expect(day.take(3).map((e) => e.lanes), everyElement(2));
    expect(day[0].lane, day[2].lane);
    expect(day[0].lane, isNot(day[1].lane));
    expect(day[3].lanes, 1);
  });
  test(
    'overnight classes are clipped to each day without displaying outside the week',
    () {
      final layout = CalendarWeekLayout([
        event('overnight', '2026-10-11T23:00:00', '2026-10-12T01:00:00'),
        event('week-end', '2026-10-18T23:00:00', '2026-10-19T02:00:00'),
        event('outside', '2026-10-19T08:00:00', '2026-10-19T09:00:00'),
      ], DateTime(2026, 10, 12));
      expect(layout.days.first.single.start, DateTime(2026, 10, 12));
      expect(layout.days.last.single.end, DateTime(2026, 10, 19));
      expect(layout.firstHour, 0);
      expect(layout.lastHour, 24);
    },
  );
}
