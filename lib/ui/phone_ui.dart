import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../app_controller.dart';
import '../models/course.dart';
import '../services/platform_support.dart';
import 'common.dart';
import 'course_visibility.dart';

// Use the short side so rotating a phone does not turn it into a tablet.
bool phoneLayout(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width < 600 || AppPlatform.mobile && size.shortestSide < 600;
}

Future<void> showPhoneFilters(
  BuildContext context,
  AppController app, {
  bool library = false,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (context) => AnimatedBuilder(
    animation: app,
    builder: (context, _) {
      final subjects = library
          ? (app.visibleCourses
                .where((c) => c.status == 3)
                .map((c) => c.subject)
                .toSet()
                .toList()
              ..sort())
          : app.subjects;
      final selected = library ? app.librarySubject : app.subject;
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '筛选课堂',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 20),
            DropdownButtonFormField<String>(
              key: ValueKey(selected),
              initialValue: subjects.contains(selected) ? selected : '',
              isExpanded: true,
              decoration: const InputDecoration(labelText: '课程'),
              items: [
                const DropdownMenuItem(value: '', child: Text('全部课程')),
                ...subjects.map(
                  (s) => DropdownMenuItem(
                    value: s,
                    child: Text(s, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ],
              onChanged: (v) => library
                  ? app.filterLibrary(subject: v)
                  : app.filter(subject: v),
            ),
            if (!library) ...[
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in {
                    0: '全部状态',
                    1: '未开始',
                    2: '进行中',
                    3: '已结束',
                  }.entries)
                    ChoiceChip(
                      label: Text(entry.value),
                      selected: (app.status ?? 0) == entry.key,
                      onSelected: (_) => app.filter(
                        status: entry.key == 0 ? null : entry.key,
                        clearStatus: entry.key == 0,
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: HiddenCoursesButton(app: app),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                TextButton(
                  onPressed: () => library
                      ? app.filterLibrary(query: '', subject: '')
                      : app.clearFilters(),
                  child: const Text('重置筛选'),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('查看结果'),
                ),
              ],
            ),
          ],
        ),
      );
    },
  ),
);

class PhoneLessonCard extends StatelessWidget {
  final AppController app;
  final Course course;
  final VoidCallback onTap;
  final bool showDate;
  final Widget? leading;
  const PhoneLessonCard({
    super.key,
    required this.app,
    required this.course,
    required this.onTap,
    this.showDate = false,
    this.leading,
  });
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: p.panel,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          child: IntrinsicHeight(
            child: Row(
              children: [
                Container(width: 4, color: courseColor(context, course)),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 6, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (leading != null) ...[
                              leading!,
                              const SizedBox(width: 4),
                            ],
                            Expanded(
                              child: Text(
                                course.subject,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            CourseVisibilityMenu(app: app, course: course),
                          ],
                        ),
                        Text(
                          '${course.classroom} · ${course.teacher}',
                          style: TextStyle(fontSize: 12, color: p.mutedText),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 12,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '${showDate && course.start != null ? '${DateFormat('M/d').format(course.start!)}  ' : ''}${timeLabel(course)}',
                              style: TextStyle(
                                fontSize: 12,
                                color: p.mutedText,
                              ),
                            ),
                            StatusBadge(course),
                            if (showDate && course.hasReplay)
                              Text(
                                '有录像',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: p.successColor,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
