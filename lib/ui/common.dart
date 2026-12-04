import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/course.dart';
import '../models/appearance.dart';
export '../models/appearance.dart'
    show AppPalette, PaletteContext, courseAppearanceKey;

const accent = Color(0xff405e4e);
const surface = Color(0xffffffff);
const canvas = Color(0xfff5f5f2);
const ink = Color(0xff242923);
const mutedText = Color(0xff6a7069);
const lineColor = Color(0xffdfe2db);
const errorColor = Color(0xffa13f32);
const successColor = Color(0xff3f6952);

void toast(BuildContext context, String text, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(text),
      backgroundColor: error ? context.palette.errorColor : context.palette.ink,
    ),
  );
}

Future<void> guarded(
  BuildContext context,
  Future<void> Function() action,
) async {
  try {
    await action();
  } catch (e) {
    if (context.mounted) toast(context, e.toString(), error: true);
  }
}

String timeLabel(Course course) => course.start == null
    ? '时间待确认'
    : '${DateFormat('HH:mm').format(course.start!)} – ${course.end == null ? '--:--' : DateFormat('HH:mm').format(course.end!)}';
Color courseColor(BuildContext context, Course course) {
  final chosen = context.palette.courseColors[courseAppearanceKey(course)];
  if (chosen != null) {
    final hsl = HSLColor.fromColor(Color(chosen));
    return hsl
        .withLightness(
          Theme.of(context).brightness == Brightness.dark
              ? hsl.lightness.clamp(.6, .85)
              : hsl.lightness.clamp(.2, .45),
        )
        .toColor();
  }
  final color = [
    const Color(0xff47664e),
    const Color(0xff665d45),
    const Color(0xff53616b),
    const Color(0xff78584b),
  ][course.subject.codeUnits.fold(0, (a, b) => a + b) % 4];
  return Theme.of(context).brightness == Brightness.dark
      ? Color.lerp(color, const Color(0xffe5e9da), .5)!
      : color;
}

class Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });
  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: context.palette.panel,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: context.palette.lineColor),
    ),
    child: child,
  );
}

class ToolbarSurface extends StatelessWidget {
  final Widget child;
  const ToolbarSurface({super.key, required this.child});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      color: context.palette.panel,
      borderRadius: BorderRadius.circular(5),
    ),
    child: child,
  );
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String detail;
  final Widget? action;
  const EmptyState({
    super.key,
    this.icon = Icons.calendar_month_outlined,
    required this.title,
    required this.detail,
    this.action,
  });
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: ToolbarSurface(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 32, color: context.palette.mutedText),
              SizedBox(height: 18),
              Text(
                title,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
              ),
              SizedBox(height: 8),
              Text(
                detail,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.palette.mutedText, height: 1.6),
              ),
              if (action != null) ...[SizedBox(height: 20), action!],
            ],
          ),
        ),
      ),
    ),
  );
}

class StatusBadge extends StatelessWidget {
  final Course course;
  const StatusBadge(this.course, {super.key});
  @override
  Widget build(BuildContext context) {
    final color = switch (course.status) {
      2 => context.palette.successColor,
      1 => context.palette.accent,
      _ => context.palette.mutedText,
    };
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        course.statusLabel,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class CourseCard extends StatelessWidget {
  final Course course;
  final VoidCallback onTap;
  final Widget? actions;
  final bool hidden;
  const CourseCard({
    super.key,
    required this.course,
    required this.onTap,
    this.actions,
    this.hidden = false,
  });
  @override
  Widget build(BuildContext context) => Material(
    color: context.palette.panel,
    borderRadius: BorderRadius.circular(6),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: context.palette.lineColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  hidden
                      ? Icons.visibility_off_outlined
                      : course.status == 2
                      ? Icons.sensors
                      : Icons.school_outlined,
                  color: courseColor(context, course),
                  size: 22,
                ),
                Spacer(),
                StatusBadge(course),
                if (actions != null) ...[SizedBox(width: 8), actions!],
              ],
            ),
            SizedBox(height: 16),
            Text(
              course.subject,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            SizedBox(height: 6),
            Text(
              '${course.teacher} · ${course.classroom}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.palette.mutedText, fontSize: 12),
            ),
            SizedBox(height: 18),
            Row(
              children: [
                Icon(
                  Icons.schedule,
                  size: 14,
                  color: context.palette.mutedText,
                ),
                SizedBox(width: 5),
                Expanded(
                  child: Text(
                    course.start == null
                        ? '时间待确认'
                        : '${DateFormat('MM/dd').format(course.start!)}  ${timeLabel(course)}',
                    style: TextStyle(
                      color: context.palette.mutedText,
                      fontSize: 12,
                    ),
                  ),
                ),
                Icon(
                  Icons.arrow_forward,
                  color: context.palette.accent,
                  size: 17,
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

/// 设置页统一说明与引导卡片，在桌面端与 320px 手机窄屏下均可紧凑折行展示。
class SettingGuideCard extends StatelessWidget {
  final String title;
  final List<String> lines;
  final IconData icon;
  final Widget? footer;

  const SettingGuideCard({
    super.key,
    required this.title,
    required this.lines,
    this.icon = Icons.lightbulb_outline,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: p.accent.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.accent.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: p.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: p.ink,
                  ),
                ),
              ),
            ],
          ),
          if (lines.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (var i = 0; i < lines.length; i++) ...[
              if (i > 0) const SizedBox(height: 3),
              Text(
                lines[i],
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: p.mutedText,
                ),
              ),
            ],
          ],
          if (footer != null) ...[
            const SizedBox(height: 10),
            footer!,
          ],
        ],
      ),
    );
  }
}
