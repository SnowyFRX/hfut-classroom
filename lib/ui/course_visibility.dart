import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../app_controller.dart';
import '../models/course.dart';
import 'common.dart';
import 'color_picker.dart';

List<PopupMenuEntry<String>> _actions(AppController app, Course course) => [
  if (app.courseVisibility.isHidden(course))
    const PopupMenuItem(value: 'restore', child: Text('恢复显示这门课'))
  else ...[
    PopupMenuItem(value: 'course', child: Text('隐藏整门课程（同名同教师）')),
    PopupMenuItem(value: 'lesson', child: Text('仅隐藏本次课')),
  ],
  const PopupMenuDivider(),
  const PopupMenuItem(value: 'color', child: Text('设置课程颜色…')),
  if (app.appearance.courseColors.containsKey(courseAppearanceKey(course)))
    const PopupMenuItem(value: 'resetColor', child: Text('恢复默认课程颜色')),
];

Future<void> _select(
  BuildContext context,
  AppController app,
  Course course,
  String action,
) => guarded(context, () async {
  if (action == 'color' || action == 'resetColor') {
    final colors = Map<String, int>.of(app.appearance.courseColors);
    final key = courseAppearanceKey(course);
    if (action == 'color') {
      final chosen = await showAppColorPicker(
        context,
        title: '${course.subject} · 课程颜色',
        initial: Color(colors[key] ?? courseColor(context, course).toARGB32()),
      );
      if (chosen == null) return;
      colors[key] = chosen.toARGB32();
    } else {
      colors.remove(key);
    }
    await app.setAppearance(app.appearance.copyWith(courseColors: colors));
    return;
  }
  if (action == 'restore') {
    await app.restoreCourse(course);
  } else {
    await app.hideCourse(course, singleLesson: action == 'lesson');
  }
  if (context.mounted) {
    toast(
      context,
      action == 'restore'
          ? '已恢复显示'
          : '已隐藏${action == 'lesson' ? '本次课' : '整门课程'}，可在「隐藏管理」中恢复。',
    );
  }
});

class CourseVisibilityMenu extends StatelessWidget {
  final AppController app;
  final Course course;
  const CourseVisibilityMenu({
    super.key,
    required this.app,
    required this.course,
  });
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 32,
    height: 28,
    child: PopupMenuButton<String>(
      tooltip: '隐藏或恢复课程',
      icon: Icon(
        app.courseVisibility.isHidden(course)
            ? Icons.visibility_off_outlined
            : Icons.more_horiz,
        size: 20,
      ),
      padding: EdgeInsets.zero,
      itemBuilder: (_) => _actions(app, course),
      onSelected: (action) => _select(context, app, course, action),
    ),
  );
}

class CourseVisibilityTarget extends StatelessWidget {
  final AppController app;
  final Course course;
  final Widget child;
  const CourseVisibilityTarget({
    super.key,
    required this.app,
    required this.course,
    required this.child,
  });
  @override
  Widget build(BuildContext context) => GestureDetector(
    onSecondaryTapUp: (event) async {
      final overlay =
          Overlay.of(context).context.findRenderObject() as RenderBox;
      final position = overlay.globalToLocal(event.globalPosition);
      final action = await showMenu<String>(
        context: context,
        position: RelativeRect.fromSize(
          Rect.fromLTWH(position.dx, position.dy, 0, 0),
          overlay.size,
        ),
        items: _actions(app, course),
      );
      if (action != null && context.mounted) {
        await _select(context, app, course, action);
      }
    },
    child: child,
  );
}

class HiddenCoursesButton extends StatelessWidget {
  final AppController app;
  const HiddenCoursesButton({super.key, required this.app});
  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: () => showDialog<void>(
      context: context,
      builder: (_) => _HiddenCoursesDialog(app: app),
    ),
    icon: Icon(
      app.showHiddenCourses
          ? Icons.visibility_outlined
          : Icons.visibility_off_outlined,
      size: 18,
    ),
    label: Text('隐藏管理（${app.courseVisibility.rules.length}）'),
  );
}

class _HiddenCoursesDialog extends StatelessWidget {
  final AppController app;
  const _HiddenCoursesDialog({required this.app});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: app,
    builder: (context, _) => AlertDialog(
      title: Text('隐藏课程管理'),
      content: SizedBox(
        width: 560,
        height: 400,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '整门课程按课程名称、教师和所属学院匹配，后续同步的相同课程也会隐藏。隐藏设置在重启后保留。',
              style: TextStyle(color: context.palette.mutedText, height: 1.6),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text('临时显示已隐藏课程'),
              subtitle: Text('当前已隐藏 ${app.hiddenCourseCount} 条课堂记录'),
              value: app.showHiddenCourses,
              onChanged: app.setShowHiddenCourses,
            ),
            Divider(),
            Expanded(
              child: app.courseVisibility.rules.isEmpty
                  ? Center(child: Text('还没有隐藏课程'))
                  : ListView(
                      children: app.courseVisibility.rules.map((rule) {
                        final metadata = [
                          rule.teacher.isEmpty
                              ? '教师待定 · ${rule.classroom}'
                              : rule.teacher,
                          if (rule.organization.isNotEmpty) rule.organization,
                          rule.singleLesson
                              ? '仅本次${rule.start == null ? '' : ' · ${DateFormat('yyyy/MM/dd HH:mm').format(rule.start!)}'}'
                              : '整门课程',
                        ].join(' · ');
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(rule.subject),
                          subtitle: Text(metadata),
                          trailing: TextButton(
                            onPressed: () => guarded(
                              context,
                              () => app.restoreHiddenRule(rule.id),
                            ),
                            child: Text('恢复显示'),
                          ),
                        );
                      }).toList(),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: app.courseVisibility.rules.isEmpty
              ? null
              : () => guarded(context, app.restoreAllCourses),
          child: Text('全部恢复'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text('完成'),
        ),
      ],
    ),
  );
}
