import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/course.dart';

const accent = Color(0xff8da8ff);
const surface = Color(0xff141e2e);
const mutedText = Color(0xff91a0b9);
const lineColor = Color(0xff283449);

void toast(BuildContext context, String text, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(text),
      backgroundColor: error
          ? const Color(0xff833c4c)
          : const Color(0xff263a56),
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
Color courseColor(Course course) => [
  const Color(0xff8da8ff),
  const Color(0xff6ed3b5),
  const Color(0xffc8a5ef),
  const Color(0xffffbd85),
][course.subject.codeUnits.fold(0, (a, b) => a + b) % 4];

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
      color: surface,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: lineColor.withValues(alpha: .6)),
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
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Icon(icon, size: 36, color: accent),
          ),
          const SizedBox(height: 18),
          Text(
            title,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            detail,
            textAlign: TextAlign.center,
            style: const TextStyle(color: mutedText, height: 1.6),
          ),
          if (action != null) ...[const SizedBox(height: 20), action!],
        ],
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
      2 => const Color(0xff6ed3b5),
      1 => accent,
      _ => mutedText,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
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
  const CourseCard({super.key, required this.course, required this.onTap});
  @override
  Widget build(BuildContext context) => Material(
    color: surface,
    borderRadius: BorderRadius.circular(14),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: lineColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  course.status == 2 ? Icons.sensors : Icons.school_outlined,
                  color: courseColor(course),
                  size: 22,
                ),
                const Spacer(),
                StatusBadge(course),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              course.subject,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              '${course.teacher} · ${course.classroom}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: mutedText, fontSize: 12),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                const Icon(Icons.schedule, size: 14, color: mutedText),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    course.start == null
                        ? '时间待确认'
                        : '${DateFormat('MM/dd').format(course.start!)}  ${timeLabel(course)}',
                    style: const TextStyle(color: mutedText, fontSize: 12),
                  ),
                ),
                const Icon(Icons.arrow_forward, color: accent, size: 17),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
