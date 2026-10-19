import '../models/course.dart';

class CalendarEventLayout {
  final Course course;
  final DateTime start;
  final DateTime end;
  int lane = 0;
  int lanes = 1;
  CalendarEventLayout(this.course, this.start, this.end);
}

/// Parses each timestamp once and partitions connected overlap groups in order.
class CalendarWeekLayout {
  final List<List<CalendarEventLayout>> days = List.generate(7, (_) => []);
  int firstHour = 7;
  int lastHour = 22;
  CalendarWeekLayout(List<Course> courses, DateTime monday) {
    final weekEnd = monday.add(const Duration(days: 7));
    for (final course in courses) {
      final start = course.start;
      if (start == null || !start.isBefore(weekEnd)) continue;
      final rawEnd = course.end;
      final end = rawEnd != null && rawEnd.isAfter(start)
          ? rawEnd
          : start.add(const Duration(minutes: 90));
      if (!end.isAfter(monday)) continue;
      for (var index = 0; index < 7; index++) {
        final day = monday.add(Duration(days: index));
        final next = day.add(const Duration(days: 1));
        if (!start.isBefore(next) || !end.isAfter(day)) continue;
        final begin = start.isBefore(day) ? day : start;
        final finish = end.isAfter(next) ? next : end;
        days[index].add(CalendarEventLayout(course, begin, finish));
        if (begin.hour < firstHour) firstHour = begin.hour;
        final endHour = finish == next ? 24 : finish.hour + 1;
        if (endHour > lastHour) lastHour = endHour;
      }
    }
    for (final events in days) {
      _assignLanes(events);
    }
  }
  static void _assignLanes(List<CalendarEventLayout> events) {
    events.sort((a, b) => a.start.compareTo(b.start));
    final group = <CalendarEventLayout>[];
    final laneEnds = <DateTime>[];
    DateTime? groupEnd;
    void flush() {
      for (final event in group) {
        event.lanes = laneEnds.length;
      }
      group.clear();
      laneEnds.clear();
    }

    for (final event in events) {
      if (groupEnd != null && !event.start.isBefore(groupEnd)) {
        flush();
        groupEnd = null;
      }
      var lane = laneEnds.indexWhere((end) => !end.isAfter(event.start));
      if (lane == -1) {
        lane = laneEnds.length;
        laneEnds.add(event.end);
      } else {
        laneEnds[lane] = event.end;
      }
      event.lane = lane;
      group.add(event);
      if (groupEnd == null || event.end.isAfter(groupEnd)) groupEnd = event.end;
    }
    flush();
  }
}
