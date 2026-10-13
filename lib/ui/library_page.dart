import 'package:flutter/material.dart';
import '../app_controller.dart';
import '../models/course.dart';
import 'common.dart';

class LibraryPage extends StatelessWidget {
  final AppController app;
  final void Function(Course) onOpen;
  const LibraryPage({super.key, required this.app, required this.onOpen});
  @override
  Widget build(BuildContext context) {
    final courses =
        app.courses
            .where(
              (c) =>
                  c.status == 3 &&
                  (app.subject.isEmpty || c.subject == app.subject) &&
                  (app.query.isEmpty ||
                      '${c.name} ${c.classroom} ${c.teacher}'
                          .toLowerCase()
                          .contains(app.query.toLowerCase())),
            )
            .toList()
          ..sort(
            (a, b) => (b.start ?? DateTime(1970)).compareTo(
              a.start ?? DateTime(1970),
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Panel(
          child: Row(
            children: [
              const Icon(Icons.video_library_outlined, color: accent, size: 28),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '让每一节课堂，都能再次回到眼前',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '按课程浏览历史记录，播放录像、下载视频和音频，或整理成文字。${app.demo ? '（演示数据）' : ''}',
                      style: const TextStyle(color: mutedText, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Text(
                '${courses.length}',
                style: const TextStyle(fontSize: 28, color: accent),
              ),
              const SizedBox(width: 8),
              const Text('条记录', style: TextStyle(color: mutedText)),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: TextField(
                onChanged: (q) => app.filter(query: q),
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: '搜索历史课堂',
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 240,
              child: DropdownButtonFormField<String>(
                initialValue: app.subject,
                isExpanded: true,
                decoration: const InputDecoration(isDense: true),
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
          ],
        ),
        const SizedBox(height: 18),
        Expanded(
          child: courses.isEmpty
              ? const EmptyState(
                  icon: Icons.video_library_outlined,
                  title: '还没有历史课堂',
                  detail: '同步课程后，这里会保留已经结束的课堂记录。',
                )
              : LayoutBuilder(
                  builder: (context, bounds) => GridView.builder(
                    itemCount: courses.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: bounds.maxWidth > 1000
                          ? 4
                          : bounds.maxWidth > 720
                          ? 3
                          : 2,
                      mainAxisExtent: 192,
                      crossAxisSpacing: 14,
                      mainAxisSpacing: 14,
                    ),
                    itemBuilder: (context, i) => CourseCard(
                      course: courses[i],
                      onTap: () => onOpen(courses[i]),
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 10),
        const Text(
          '已结束记录是否有录像，以课堂详情返回的回放资源为准。',
          style: TextStyle(color: mutedText, fontSize: 11),
        ),
      ],
    );
  }
}
