import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../app_controller.dart';
import '../models/course.dart';
import 'common.dart';
import 'course_search.dart';
import 'course_visibility.dart';
import 'phone_ui.dart';

class LibraryPage extends StatelessWidget {
  final AppController app;
  final void Function(Course) onOpen;
  const LibraryPage({super.key, required this.app, required this.onOpen});
  @override
  Widget build(BuildContext context) {
    final all = app.visibleCourses.where((c) => c.status == 3).toList();
    final subjects = all.map((c) => c.subject).toSet().toList()..sort();
    final chosen = subjects.contains(app.librarySubject)
        ? app.librarySubject
        : '';
    final query = app.libraryQuery.trim().toLowerCase();
    final courses =
        all
            .where(
              (c) =>
                  (chosen.isEmpty || c.subject == chosen) &&
                  (query.isEmpty ||
                      '${c.subject} ${c.teacher} ${c.classroom} ${c.start ?? ''}'
                          .toLowerCase()
                          .contains(query)),
            )
            .toList()
          ..sort(
            (a, b) => (b.start ?? DateTime(1970)).compareTo(
              a.start ?? DateTime(1970),
            ),
          );
    if (phoneLayout(context)) {
      return CustomScrollView(
        key: const PageStorageKey('phone-library'),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: CourseSearchField(
                        value: app.libraryQuery,
                        hint: '搜索课程、教师或日期',
                        onChanged: (v) => app.filterLibrary(query: v),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      tooltip: '筛选回放',
                      onPressed: () =>
                          showPhoneFilters(context, app, library: true),
                      icon: const Icon(Icons.tune),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          chosen.isEmpty ? '${courses.length} 节历史课堂' : chosen,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (chosen.isNotEmpty || query.isNotEmpty)
                        TextButton(
                          onPressed: () =>
                              app.filterLibrary(query: '', subject: ''),
                          child: const Text('清除筛选'),
                        )
                      else
                        Text(
                          '最近上课',
                          style: TextStyle(
                            fontSize: 12,
                            color: context.palette.mutedText,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (courses.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                icon: Icons.video_library_outlined,
                title: '暂无匹配的历史课堂',
                detail: '同步课程或调整筛选条件后查看录像。',
              ),
            )
          else
            SliverList.builder(
              itemCount: courses.length,
              itemBuilder: (context, i) => PhoneLessonCard(
                app: app,
                course: courses[i],
                showDate: true,
                onTap: () => onOpen(courses[i]),
              ),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, bounds) => Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: bounds.maxWidth < 600
                    ? bounds.maxWidth
                    : bounds.maxWidth - 352,
                child: CourseSearchField(
                  value: app.libraryQuery,
                  hint: '搜索课程、教师或日期',
                  onChanged: (v) => app.filterLibrary(query: v),
                ),
              ),
              SizedBox(
                width: bounds.maxWidth < 600 ? bounds.maxWidth - 144 : 200,
                child: DropdownButtonFormField<String>(
                  key: ValueKey(chosen),
                  initialValue: chosen,
                  isExpanded: true,
                  decoration: InputDecoration(isDense: true),
                  items: [
                    DropdownMenuItem(value: '', child: Text('全部课程')),
                    ...subjects.map(
                      (s) => DropdownMenuItem(
                        value: s,
                        child: Text(s, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ],
                  onChanged: (v) => app.filterLibrary(subject: v),
                ),
              ),
              SizedBox(width: 136, child: HiddenCoursesButton(app: app)),
            ],
          ),
        ),
        SizedBox(height: 16),
        ToolbarSurface(
          child: Row(
            children: [
              Text(
                '${courses.length} 节历史课堂',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              Spacer(),
              if (query.isNotEmpty || chosen.isNotEmpty)
                TextButton(
                  onPressed: () => app.filterLibrary(query: '', subject: ''),
                  child: Text('清除筛选'),
                ),
              Text(
                '按时间从近到远',
                style: TextStyle(
                  color: context.palette.mutedText,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: 10),
        Expanded(
          child: courses.isEmpty
              ? EmptyState(
                  icon: Icons.video_library_outlined,
                  title: all.isEmpty ? '暂无历史课堂' : '没有匹配的课堂',
                  detail: all.isEmpty
                      ? '同步课程后，在这里查看录像。已隐藏的课程可在「隐藏管理」中恢复。'
                      : '换一个关键词或清除筛选。',
                  action: query.isEmpty && chosen.isEmpty
                      ? null
                      : TextButton(
                          onPressed: () =>
                              app.filterLibrary(query: '', subject: ''),
                          child: Text('清除筛选'),
                        ),
                )
              : ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ListView.separated(
                    itemCount: courses.length,
                    separatorBuilder: (_, _) => Divider(height: 1),
                    itemBuilder: (context, i) {
                      final course = courses[i];
                      return CourseListRow(
                        title:
                            '${app.courseVisibility.isHidden(course) ? '已隐藏 · ' : ''}${course.subject}',
                        subtitle: '${course.teacher} · ${course.classroom}',
                        date: course.start == null
                            ? '日期待确认'
                            : DateFormat('yyyy/MM/dd').format(course.start!),
                        time: timeLabel(course),
                        badge: course.hasReplay
                            ? Text(
                                '有录像',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: context.palette.successColor,
                                ),
                              )
                            : Text(
                                '查看资源',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: context.palette.mutedText,
                                ),
                              ),
                        actions: CourseVisibilityMenu(app: app, course: course),
                        onTap: () => onOpen(course),
                      );
                    },
                  ),
                ),
        ),
        SizedBox(height: 12),
        Text(
          '点击课堂查看录像、下载和转写。录像发布情况以课堂详情为准。',
          style: TextStyle(color: context.palette.mutedText, fontSize: 11),
        ),
      ],
    );
  }
}
