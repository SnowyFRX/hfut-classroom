import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../course_helper/api/api_service.dart';
import '../course_helper/course_helper_bootstrap.dart';
import '../course_helper/pages/accounts.dart';
import '../course_helper/pages/auto_scan_page.dart';
import '../course_helper/pages/courses/list.dart';
import '../course_helper/pages/login.dart';
import '../course_helper/push/easemob.dart';
import '../course_helper/push/easemob_webview_bridge.dart';
import 'common.dart';
import 'one_click_setup_dialog.dart';

/// 课程助手主入口页面，直接融入主应用 AppShell / AppTheme / AppPalette。
/// 使用局部 Navigator 承接课程助手内部路由，不嵌套 MaterialApp。
class CourseHelperPage extends StatefulWidget {
  final AppController app;
  const CourseHelperPage({super.key, required this.app});

  @override
  State<CourseHelperPage> createState() => _CourseHelperPageState();
}

class _CourseHelperPageState extends State<CourseHelperPage> {
  late Future<void> _initFuture;
  final ValueNotifier<int> _currentIndex = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    _initFuture = _bootstrap();
  }

  Future<void> _bootstrap() {
    courseHelperApiInitializer = ApiService.initialize;
    EasemobIM.onNavigateToActive = CoursesPage.navigateToActive;
    return initializeCourseHelper();
  }

  void _retryInit() {
    setState(() {
      _initFuture = _bootstrap();
    });
  }

  void _onTabTap(int index) {
    final nav = courseHelperNavigatorKey.currentState;
    if (nav != null && nav.canPop()) {
      nav.popUntil((route) => route.isFirst);
    }
    if (_currentIndex.value != index) {
      _currentIndex.value = index;
      coursesPageKey.currentState?.onVisibilityChanged(index == 0);
    }
  }

  @override
  void dispose() {
    _currentIndex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _initFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 12),
                Text('正在初始化课程助手...'),
              ],
            ),
          );
        }

        if (snapshot.hasError) {
          return EmptyState(
            icon: Icons.error_outline,
            title: '课程助手初始化失败',
            detail: '${snapshot.error}',
            action: FilledButton.icon(
              onPressed: _retryInit,
              icon: const Icon(Icons.refresh),
              label: const Text('重试'),
            ),
          );
        }

        return Stack(
          children: [
            const EasemobBridgeHost(),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ToolbarSurface(
                  child: Row(
                    children: [
                      const Text(
                        '课程助手',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: ValueListenableBuilder<int>(
                              valueListenable: _currentIndex,
                              builder: (context, currentIndex, _) {
                                return SegmentedButton<int>(
                                  showSelectedIcon: false,
                                  segments: const [
                                    ButtonSegment<int>(
                                      value: 0,
                                      icon: Icon(Icons.book_outlined, size: 16),
                                      label: Text('课程'),
                                    ),
                                    ButtonSegment<int>(
                                      value: 1,
                                      icon: Icon(
                                        Icons.manage_accounts_outlined,
                                        size: 16,
                                      ),
                                      label: Text('账号'),
                                    ),
                                    ButtonSegment<int>(
                                      value: 2,
                                      icon: Icon(
                                        Icons.qr_code_scanner,
                                        size: 16,
                                      ),
                                      label: Text('扫签到'),
                                    ),
                                  ],
                                  selected: {currentIndex},
                                  onSelectionChanged: (selection) {
                                    if (selection.isNotEmpty) {
                                      _onTabTap(selection.first);
                                    }
                                  },
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonalIcon(
                        onPressed: () => showOneClickSetup(context, widget.app),
                        icon: const Icon(Icons.auto_fix_high_outlined, size: 18),
                        label: const Text('一键配置'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: Navigator(
                    key: courseHelperNavigatorKey,
                    initialRoute: '/',
                    onGenerateRoute: (settings) {
                      switch (settings.name) {
                        case '/accounts':
                          return MaterialPageRoute(
                            settings: settings,
                            builder: (_) => const AccountsPage(),
                          );
                        case '/login':
                          return MaterialPageRoute(
                            settings: settings,
                            builder: (_) => const LoginPage(),
                          );
                        case '/':
                        default:
                          return MaterialPageRoute(
                            settings: settings,
                            builder: (_) => _CourseHelperHome(
                              app: widget.app,
                              currentIndexListenable: _currentIndex,
                            ),
                          );
                      }
                    },
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _CourseHelperHome extends StatelessWidget {
  final AppController app;
  final ValueListenable<int> currentIndexListenable;
  const _CourseHelperHome({
    required this.app,
    required this.currentIndexListenable,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: currentIndexListenable,
      builder: (context, currentIndex, _) {
        return IndexedStack(
          index: currentIndex,
          children: [
            CoursesPage(key: coursesPageKey),
            const AccountsPage(),
            AutoScanPage(app: app),
          ],
        );
      },
    );
  }
}
