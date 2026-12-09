import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../app_controller.dart';
import '../models/course.dart';
import '../services/live_schedule.dart';
import '../services/platform_support.dart';
import 'common.dart';
import '../services/campus_time.dart';

Future<void> showLiveSchedule(BuildContext context, AppController app) =>
    showDialog<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: app.liveSchedule,
        builder: (context, _) {
          final schedule = app.liveSchedule;
          return AlertDialog(
            title: const Text('定时播放列表'),
            scrollable: true,
            content: SizedBox(
              width: 440,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (schedule.status.isNotEmpty) Text(schedule.status),
                  if (schedule.entries.isEmpty) const Text('在课程详情中添加定时播放。'),
                  for (final entry in schedule.entries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(entry.course.subject),
                      subtitle: Text(
                        '${DateFormat('MM-dd HH:mm').format(entry.at)}'
                        '${entry.scan ? ' · 后台识别' : ''}',
                      ),
                      trailing: IconButton(
                        tooltip: '取消定时播放',
                        onPressed: () => guarded(
                          context,
                          () => schedule.remove(entry.course.id),
                        ),
                        icon: const Icon(Icons.event_busy_outlined),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      ),
    );

Future<void> scheduleCourse(
  BuildContext context,
  AppController app,
  Course course,
  Iterable<String> selected,
) async {
  final start = course.start;
  final end = course.end ?? start?.add(const Duration(hours: 2));
  if (start == null || end == null) return;
  var lead = 0;
  var scan = false;
  final entry = await showDialog<ScheduledLive>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final at = start.subtract(Duration(minutes: lead));
        return AlertDialog(
          title: const Text('定时播放'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                course.subject,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Text(DateFormat('yyyy-MM-dd HH:mm').format(at)),
              const SizedBox(height: 12),
              DropdownButton<int>(
                isExpanded: true,
                value: lead,
                items: [
                  const DropdownMenuItem(value: 0, child: Text('上课时间打开')),
                  for (final minutes in [1, 5, 10])
                    DropdownMenuItem(
                      value: minutes,
                      child: Text('提前 $minutes 分钟打开'),
                    ),
                ],
                onChanged: (value) => setState(() => lead = value ?? 0),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: scan,
                onChanged: (value) => setState(() => scan = value),
                title: const Text('播放时在后台识别 PPT 二维码'),
              ),
              Text(
                AppPlatform.mobile
                    ? '应用回到前台时会检查仍在进行的预约。直播打开后可以切到后台识别。'
                    : '保持应用运行即可触发，已有其他课堂播放时会等待空闲。',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: end.isAfter(campusNow())
                  ? () => Navigator.pop(
                      context,
                      ScheduledLive(course, at, end, selected.toList(), scan),
                    )
                  : null,
              child: const Text('保存定时播放'),
            ),
          ],
        );
      },
    ),
  );
  if (entry == null || !context.mounted) return;
  await guarded(context, () async {
    await app.liveSchedule.add(entry);
    if (context.mounted) toast(context, '已加入定时播放列表');
  });
}
