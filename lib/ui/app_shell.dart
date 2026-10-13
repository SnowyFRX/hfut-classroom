import 'package:flutter/material.dart';
import '../app_controller.dart';
import 'calendar_page.dart';
import 'common.dart';
import 'course_dialog.dart';
import 'jobs_page.dart';
import 'library_page.dart';
import 'login_dialog.dart';
import 'settings_page.dart';
import 'workspace_page.dart';

class AppShell extends StatelessWidget {
  final AppController app;
  const AppShell({super.key, required this.app});
  static const names = ['课程日历', '播放工作台', '回放资料库', '下载与转写', '设置'];
  static const icons = [
    Icons.calendar_month_outlined,
    Icons.grid_view_outlined,
    Icons.video_library_outlined,
    Icons.download_outlined,
    Icons.tune,
  ];
  static const subtitles = [
    '历史课堂与未来安排，在同一张日历里',
    '让课堂的每一个视角，都在你的眼前',
    '回到课堂，重新理解每一个知识点',
    '保存课堂，把声音变成可检索的知识',
    '按你的学习习惯，配置课堂工作台',
  ];
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: app,
    builder: (context, _) => Scaffold(
      body: LayoutBuilder(
        builder: (context, bounds) {
          final compact = bounds.maxWidth < 1080;
          return Row(
            children: [
              Container(
                width: compact ? 78 : 220,
                decoration: const BoxDecoration(
                  color: Color(0xff101827),
                  border: Border(right: BorderSide(color: lineColor)),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        compact ? 18 : 22,
                        28,
                        18,
                        28,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                colors: [Color(0xff809ffe), Color(0xffb4b0fb)],
                              ),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(
                              Icons.school_outlined,
                              color: Color(0xff142038),
                              size: 24,
                            ),
                          ),
                          if (!compact) ...[
                            const SizedBox(width: 12),
                            const Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '工大课堂',
                                  style: TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 1,
                                  ),
                                ),
                                SizedBox(height: 3),
                                Text(
                                  'CLASSROOM DESK',
                                  style: TextStyle(
                                    fontSize: 8,
                                    color: mutedText,
                                    letterSpacing: 1.5,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (!compact)
                      const Padding(
                        padding: EdgeInsets.only(left: 24, bottom: 12),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '学习空间',
                            style: TextStyle(
                              color: mutedText,
                              fontSize: 10,
                              letterSpacing: 2,
                            ),
                          ),
                        ),
                      ),
                    ...List.generate(
                      names.length,
                      (i) => Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        child: Tooltip(
                          message: compact ? names[i] : '',
                          child: Material(
                            color: app.page == i
                                ? accent.withValues(alpha: .14)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(10),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: () => app.navigate(i),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 15,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      icons[i],
                                      size: 21,
                                      color: app.page == i ? accent : mutedText,
                                    ),
                                    if (!compact) ...[
                                      const SizedBox(width: 13),
                                      Text(
                                        names[i],
                                        style: TextStyle(
                                          color: app.page == i
                                              ? Colors.white
                                              : mutedText,
                                          fontWeight: app.page == i
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                          fontSize: 13,
                                        ),
                                      ),
                                      if (i == 3 &&
                                          app.jobs.jobs.any(
                                            (j) => j.active,
                                          )) ...[
                                        const Spacer(),
                                        Container(
                                          width: 6,
                                          height: 6,
                                          decoration: const BoxDecoration(
                                            color: accent,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (!compact)
                      Padding(
                        padding: const EdgeInsets.all(18),
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: surface,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    app.demo
                                        ? Icons.science_outlined
                                        : Icons.lan_outlined,
                                    size: 15,
                                    color: accent,
                                  ),
                                  const SizedBox(width: 7),
                                  Text(
                                    app.demo
                                        ? '演示模式'
                                        : app.settings.external
                                        ? '外网代理'
                                        : '校园直连',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 7),
                              Text(
                                app.demo
                                    ? '界面预览 · 示例课程'
                                    : app.connected
                                    ? '学校会话已连接'
                                    : '登录后同步课程',
                                style: const TextStyle(
                                  color: mutedText,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 22),
                      child: Text(
                        compact ? '1.0' : 'HFUT · 课堂工作台 1.0',
                        style: const TextStyle(color: mutedText, fontSize: 10),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.all(compact ? 20 : 30),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  names[app.page],
                                  style: const TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: .5,
                                  ),
                                ),
                                const SizedBox(height: 7),
                                Text(
                                  subtitles[app.page],
                                  style: const TextStyle(
                                    color: mutedText,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (app.page == 1 && app.playback.tiles.isNotEmpty)
                            IconButton(
                              tooltip: '立即检测 PPT 二维码',
                              onPressed: () => guarded(
                                context,
                                () => app.qr.detect(force: true),
                              ),
                              icon: const Icon(
                                Icons.qr_code_scanner_outlined,
                                color: accent,
                              ),
                            ),
                          IconButton(
                            onPressed: app.busy || !app.connected && !app.demo
                                ? null
                                : () => app.refresh(),
                            tooltip: '同步课程',
                            icon: const Icon(Icons.sync, size: 21),
                          ),
                          const SizedBox(width: 12),
                          app.connected
                              ? PopupMenuButton<String>(
                                  onSelected: (_) =>
                                      guarded(context, app.logout),
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                      value: 'logout',
                                      child: Text('退出登录'),
                                    ),
                                  ],
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 13,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: surface,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: lineColor),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons.person_outline,
                                          size: 18,
                                          color: accent,
                                        ),
                                        const SizedBox(width: 7),
                                        Text(
                                          app.username.isEmpty
                                              ? '已连接'
                                              : app.username,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              : OutlinedButton.icon(
                                  onPressed: () {
                                    app.leaveDemo();
                                    showLogin(context, app);
                                  },
                                  icon: const Icon(
                                    Icons.person_outline,
                                    size: 18,
                                  ),
                                  label: Text(app.demo ? '连接真实账号' : '连接账号'),
                                ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      if (app.busy) ...[
                        const LinearProgressIndicator(minHeight: 2),
                        const SizedBox(height: 8),
                      ],
                      Expanded(
                        child: !app.ready
                            ? const Center(child: CircularProgressIndicator())
                            : IndexedStack(
                                index: app.page,
                                children: [
                                  CalendarPage(
                                    app: app,
                                    onOpen: (c) => showCourse(context, app, c),
                                  ),
                                  WorkspacePage(
                                    app: app,
                                    onOpen: (c) => showCourse(context, app, c),
                                  ),
                                  LibraryPage(
                                    app: app,
                                    onOpen: (c) => showCourse(context, app, c),
                                  ),
                                  JobsPage(app: app),
                                  SettingsPage(app: app),
                                ],
                              ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Icon(
                            app.error.isNotEmpty
                                ? Icons.error_outline
                                : app.connected
                                ? Icons.check_circle_outline
                                : Icons.info_outline,
                            size: 13,
                            color: app.error.isNotEmpty
                                ? const Color(0xffffa3a3)
                                : mutedText,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              app.error.isNotEmpty
                                  ? app.error
                                  : app.message.isEmpty
                                  ? app.connected
                                        ? '连接正常'
                                        : '课程缓存可离线查看；播放和同步需要登录'
                                  : app.message,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: app.error.isNotEmpty
                                    ? const Color(0xffffa3a3)
                                    : mutedText,
                                fontSize: 10,
                              ),
                            ),
                          ),
                          Text(
                            '${app.courses.length} 条课堂记录',
                            style: const TextStyle(
                              color: mutedText,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
