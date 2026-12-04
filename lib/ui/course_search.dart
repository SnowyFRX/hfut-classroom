import 'package:flutter/material.dart';
import 'common.dart';

/// Keeps a visible search box in step with clearing filters elsewhere.
class CourseSearchField extends StatefulWidget {
  final String value;
  final String hint;
  final ValueChanged<String> onChanged;
  const CourseSearchField({
    super.key,
    required this.value,
    required this.hint,
    required this.onChanged,
  });
  @override
  State<CourseSearchField> createState() => _CourseSearchFieldState();
}

class _CourseSearchFieldState extends State<CourseSearchField> {
  late final controller = TextEditingController(text: widget.value);
  @override
  void didUpdateWidget(CourseSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (controller.text != widget.value) {
      controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    onChanged: widget.onChanged,
    decoration: InputDecoration(
      prefixIcon: Icon(
        Icons.search,
        size: 18,
        color: context.palette.mutedText,
      ),
      hintText: widget.hint,
      isDense: true,
      suffixIcon: widget.value.isEmpty
          ? null
          : IconButton(
              tooltip: '清除搜索',
              icon: Icon(Icons.close, size: 16),
              onPressed: () => widget.onChanged(''),
            ),
    ),
  );
}

class CourseListRow extends StatelessWidget {
  final Widget? actions;
  final String title;
  final String subtitle;
  final String date;
  final String time;
  final Widget? leading;
  final Widget? badge;
  final VoidCallback onTap;
  const CourseListRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.date,
    required this.time,
    required this.onTap,
    this.leading,
    this.actions,
    this.badge,
  });
  @override
  Widget build(BuildContext context) {
    if (MediaQuery.sizeOf(context).width < 680) {
      return Material(
        color: context.palette.panel,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (leading != null) ...[leading!, const SizedBox(width: 6)],
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    if (actions != null) actions!,
                  ],
                ),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: context.palette.mutedText,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '$date  $time',
                      style: TextStyle(
                        color: context.palette.mutedText,
                        fontSize: 11,
                      ),
                    ),
                    if (badge != null) badge!,
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Material(
      color: context.palette.panel,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: 10)],
              SizedBox(
                width: 100,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      date,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      time,
                      style: TextStyle(
                        color: context.palette.mutedText,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    SizedBox(height: 5),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.palette.mutedText,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (badge != null) ...[SizedBox(width: 12), badge!],
              if (actions != null) ...[SizedBox(width: 10), actions!],
              SizedBox(width: 8),
              Icon(
                Icons.chevron_right,
                color: context.palette.mutedText,
                size: 18,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
