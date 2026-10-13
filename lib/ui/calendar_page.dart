import 'dart:math';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../app_controller.dart';
import '../models/course.dart';
import 'common.dart';

class CalendarPage extends StatefulWidget {
  final AppController app;
  final void Function(Course) onOpen;
  const CalendarPage({super.key, required this.app, required this.onOpen});
  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> {
  int mode = 0;
  AppController get app => widget.app;
  DateTime get date => app.calendarDate;
  DateTime get monday => DateTime(
    date.year,
    date.month,
    date.day,
  ).subtract(Duration(days: date.weekday - 1));
  void move(int direction) {
    app.selectDate(
      mode == 1
          ? DateTime(date.year, date.month + direction, 1)
          : date.add(Duration(days: direction * 7)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = app.filteredCourses;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              DateFormat('yyyy 年 M 月').format(date),
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 14),
            IconButton(
              onPressed: () => move(-1),
              tooltip: '上一周／月',
              icon: const Icon(Icons.chevron_left),
            ),
            IconButton(
              onPressed: () => move(1),
              tooltip: '下一周／月',
              icon: const Icon(Icons.chevron_right),
            ),
            TextButton(
              onPressed: () => app.selectDate(DateTime.now()),
              child: const Text('今天'),
            ),
            const Spacer(),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, label: Text('周历')),
                ButtonSegment(value: 1, label: Text('月历')),
                ButtonSegment(value: 2, label: Text('日程')),
              ],
              selected: {mode},
              showSelectedIcon: false,
              onSelectionChanged: (s) => setState(() => mode = s.first),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _filters(),
        const SizedBox(height: 16),
        Expanded(
          child: data.isEmpty
              ? EmptyState(
                  title: app.courses.isEmpty ? '把课堂放进日历' : '没有匹配的课程',
                  detail: app.courses.isEmpty
                      ? '登录并同步课程后，可查看历史课堂和未来安排。'
                      : '调整课程、学院或状态筛选。',
                )
              : switch (mode) {
                  1 => _month(data),
                  2 => _agenda(data),
                  _ => _week(data),
                },
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            const Icon(Icons.circle, color: Color(0xff6ed3b5), size: 8),
            const SizedBox(width: 5),
            const Text('进行中', style: TextStyle(color: mutedText, fontSize: 11)),
            const SizedBox(width: 20),
            const Icon(Icons.circle, color: accent, size: 8),
            const SizedBox(width: 5),
            const Text('未开始', style: TextStyle(color: mutedText, fontSize: 11)),
            const SizedBox(width: 20),
            const Icon(Icons.circle, color: mutedText, size: 8),
            const SizedBox(width: 5),
            const Text('已结束', style: TextStyle(color: mutedText, fontSize: 11)),
            const Spacer(),
            Text(
              '${data.length} 条记录 · ${data.where((c) => c.start == null).length} 条时间待确认',
              style: const TextStyle(color: mutedText, fontSize: 11),
            ),
          ],
        ),
      ],
    );
  }

  Widget _filters() => Row(
    children: [
      SizedBox(
        width: 220,
        child: TextField(
          onChanged: (q) => app.filter(query: q),
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search, size: 20),
            hintText: '搜索课程、教师或教室',
            isDense: true,
          ),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: DropdownButtonFormField<String>(
          initialValue: app.subject,
          decoration: const InputDecoration(
            isDense: true,
            prefixIcon: Icon(Icons.school_outlined, size: 18),
          ),
          isExpanded: true,
          items: [
            const DropdownMenuItem(value: '', child: Text('全部课程')),
            ...app.subjects.map(
              (s) => DropdownMenuItem(
                value: s,
                child: Text(s, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
          onChanged: (s) => app.filter(subject: s),
        ),
      ),
      const SizedBox(width: 10),
      SizedBox(
        width: 128,
        child: DropdownButtonFormField<int>(
          initialValue: app.status ?? 0,
          decoration: const InputDecoration(isDense: true),
          items: const [
            DropdownMenuItem(value: 0, child: Text('全部状态')),
            DropdownMenuItem(value: 1, child: Text('未开始')),
            DropdownMenuItem(value: 2, child: Text('进行中')),
            DropdownMenuItem(value: 3, child: Text('已结束')),
          ],
          onChanged: (s) =>
              app.filter(status: s == 0 ? null : s, clearStatus: s == 0),
        ),
      ),
    ],
  );
  Widget _week(List<Course> courses) => Panel(
    padding: EdgeInsets.zero,
    child: Column(
      children: [
        SizedBox(
          height: 66,
          child: Row(
            children: [
              const SizedBox(width: 58),
              ...List.generate(7, (i) {
                final day = monday.add(Duration(days: i));
                final today = DateUtils.isSameDay(day, DateTime.now());
                return Expanded(
                  child: InkWell(
                    onTap: () => app.selectDate(day),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          ['周一', '周二', '周三', '周四', '周五', '周六', '周日'][i],
                          style: const TextStyle(
                            color: mutedText,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Container(
                          width: 28,
                          height: 28,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: today ? accent : Colors.transparent,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Text(
                            '${day.day}',
                            style: TextStyle(
                              color: today
                                  ? const Color(0xff101827)
                                  : Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final relevant = courses
                  .where(
                    (c) => List.generate(
                      7,
                      (i) => monday.add(Duration(days: i)),
                    ).any(c.occursOn),
                  )
                  .toList();
              final firstHour = min(
                7,
                relevant.map((c) => c.start?.hour ?? 7).fold(7, min),
              );
              final lastHour = max(
                22,
                relevant.map((c) => (c.end?.hour ?? 21) + 1).fold(22, max),
              );
              const hourHeight = 62.0;
              final height = (lastHour - firstHour) * hourHeight;
              return SingleChildScrollView(
                child: SizedBox(
                  height: height,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 58,
                        child: Stack(
                          children: List.generate(
                            lastHour - firstHour,
                            (i) => Positioned(
                              top: i * hourHeight + 8,
                              left: 12,
                              child: Text(
                                '${(i + firstHour).toString().padLeft(2, '0')}:00',
                                style: const TextStyle(
                                  color: mutedText,
                                  fontSize: 10,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      ...List.generate(7, (index) {
                        final day = monday.add(Duration(days: index));
                        final events =
                            relevant.where((c) => c.occursOn(day)).toList()
                              ..sort((a, b) => a.start!.compareTo(b.start!));
                        return Expanded(
                          child: Container(
                            decoration: const BoxDecoration(
                              border: Border(
                                left: BorderSide(color: lineColor),
                              ),
                            ),
                            child: LayoutBuilder(
                              builder: (context, column) => Stack(
                                children: [
                                  ...List.generate(
                                    lastHour - firstHour,
                                    (i) => Positioned(
                                      top: i * hourHeight,
                                      left: 0,
                                      right: 0,
                                      child: const Divider(
                                        height: 1,
                                        color: lineColor,
                                      ),
                                    ),
                                  ),
                                  ...events.map((course) {
                                    final start = course.start!.isBefore(day)
                                        ? day
                                        : course.start!;
                                    final nextDay = day.add(
                                      const Duration(days: 1),
                                    );
                                    final finish =
                                        course.end == null ||
                                            !course.end!.isAfter(start)
                                        ? start.add(const Duration(minutes: 90))
                                        : course.end!.isAfter(nextDay)
                                        ? nextDay
                                        : course.end!;
                                    final top =
                                        ((start.hour - firstHour) +
                                            start.minute / 60) *
                                        hourHeight;
                                    final eventHeight = max(
                                      48.0,
                                      finish.difference(start).inMinutes /
                                              60 *
                                              hourHeight -
                                          4,
                                    );
                                    final overlapping = events
                                        .where(
                                          (c) =>
                                              c.start!.isBefore(finish) &&
                                              (c.end ??
                                                      c.start!.add(
                                                        const Duration(
                                                          minutes: 90,
                                                        ),
                                                      ))
                                                  .isAfter(start),
                                        )
                                        .toList();
                                    final lane = overlapping.indexOf(course);
                                    final laneWidth =
                                        column.maxWidth /
                                        max(1, overlapping.length);
                                    return Positioned(
                                      top: top.clamp(0, height - 48),
                                      left: max(0, lane) * laneWidth + 4,
                                      width: max(10, laneWidth - 8),
                                      height: min(
                                        eventHeight,
                                        height - top.clamp(0, height - 48),
                                      ),
                                      child: _event(course),
                                    );
                                  }),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    ),
  );
  Widget _event(Course course) {
    final color = courseColor(course);
    return Tooltip(
      message: '${course.name}\n${timeLabel(course)}',
      child: Material(
        color: color.withValues(alpha: course.status == 3 ? .09 : .15),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: () => widget.onOpen(course),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border(left: BorderSide(color: color, width: 3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  course.subject,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  course.classroom,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: mutedText, fontSize: 10),
                ),
                const Spacer(),
                Text(
                  timeLabel(course),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: color.withValues(alpha: .7),
                    fontSize: 9,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _month(List<Course> courses) {
    final first = DateTime(date.year, date.month, 1);
    final gridStart = first.subtract(Duration(days: first.weekday - 1));
    return Panel(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          SizedBox(
            height: 38,
            child: Row(
              children: ['周一', '周二', '周三', '周四', '周五', '周六', '周日']
                  .map(
                    (d) => Expanded(
                      child: Center(
                        child: Text(
                          d,
                          style: const TextStyle(
                            color: mutedText,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, bounds) => GridView.builder(
                physics: const NeverScrollableScrollPhysics(),
                itemCount: 42,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 7,
                  childAspectRatio:
                      (bounds.maxWidth / 7) / (bounds.maxHeight / 6),
                ),
                itemBuilder: (context, i) {
                  final day = gridStart.add(Duration(days: i));
                  final events = courses.where((c) => c.occursOn(day)).toList();
                  final shown = bounds.maxHeight / 6 < 90 ? 1 : 2;
                  return InkWell(
                    onTap: () {
                      app.selectDate(day);
                      setState(() => mode = 2);
                    },
                    child: Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: lineColor.withValues(alpha: .45),
                        ),
                        color: DateUtils.isSameDay(day, DateTime.now())
                            ? accent.withValues(alpha: .07)
                            : null,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${day.day}',
                            style: TextStyle(
                              fontSize: 12,
                              color: day.month == date.month
                                  ? Colors.white
                                  : mutedText.withValues(alpha: .4),
                            ),
                          ),
                          const SizedBox(height: 3),
                          ...events
                              .take(shown)
                              .map(
                                (c) => Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    c.subject,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: courseColor(c),
                                    ),
                                  ),
                                ),
                              ),
                          if (events.length > shown &&
                              bounds.maxHeight / 6 >= 80)
                            Text(
                              '+${events.length - shown} 节',
                              style: const TextStyle(
                                color: mutedText,
                                fontSize: 9,
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _agenda(List<Course> courses) {
    final dayCourses = courses.where((c) => c.occursOn(date)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          DateFormat('M 月 d 日 · EEEE', 'zh_CN').format(date),
          style: const TextStyle(fontSize: 16),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: dayCourses.isEmpty
              ? const EmptyState(title: '这一天没有课程', detail: '选择其他日期，或调整筛选条件。')
              : ListView.separated(
                  itemCount: dayCourses.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, i) => CourseCard(
                    course: dayCourses[i],
                    onTap: () => widget.onOpen(dayCourses[i]),
                  ),
                ),
        ),
      ],
    );
  }
}
