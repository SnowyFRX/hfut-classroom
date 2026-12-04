import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_baidu_mapapi_base/flutter_baidu_mapapi_base.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/course_helper/api/api_service.dart';
import 'package:hfut_live/course_helper/api/course.dart';
import 'package:hfut_live/course_helper/course_helper_bootstrap.dart';
import 'package:hfut_live/course_helper/models/active.dart';
import 'package:hfut_live/course_helper/models/course.dart';
import 'package:hfut_live/course_helper/models/user.dart';
import 'package:hfut_live/course_helper/pages/accounts.dart';
import 'package:hfut_live/course_helper/pages/courses/list.dart';
import 'package:hfut_live/course_helper/pages/login.dart';
import 'package:hfut_live/course_helper/pages/push/groups.dart';
import 'package:hfut_live/course_helper/platform.dart';
import 'package:hfut_live/course_helper/push/easemob.dart';
import 'package:hfut_live/course_helper/push/easemob_webview_bridge.dart';
import 'package:hfut_live/course_helper/push/rain_classroom_push.dart';
import 'package:hfut_live/course_helper/session/account.dart';
import 'package:hfut_live/course_helper/utils/storage.dart';
import 'package:hfut_live/course_helper/widgets/baidu_map.dart';
import 'package:hfut_live/course_helper/widgets/scan.dart';
import 'package:hfut_live/models/appearance.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/ui/app_theme.dart';
import 'package:hfut_live/ui/course_helper_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show MemoryStorage;

void main() {
  group('CourseHelper models', () {
    test('Course.fromCXJson and Course.fromRCJson parse fields accurately', () {
      final cxCourse = Course.fromCXJson({
        'content': {
          'id': 123456,
          'cpi': 7890,
          'name': '2026春',
          'state': 0,
          'beginDate': '2026-02-20',
          'endDate': '2026-07-01',
          'course': {
            'data': [
              {
                'id': 654321,
                'name': '数据结构',
                'teacherfactor': '张老师',
                'imageurl': 'https://example.com/cover.png',
                'schools': '合肥工业大学',
              },
            ],
          },
        },
      });
      expect(cxCourse.courseId, '654321');
      expect(cxCourse.classId, '123456');
      expect(cxCourse.cpi, '7890');
      expect(cxCourse.name, '数据结构');
      expect(cxCourse.teacher, '张老师');
      expect(cxCourse.state, isTrue);
      expect(cxCourse.platform, PlatformType.chaoxing);

      final rcCourse = Course.fromRCJson({
        'course_id': 111,
        'classroom_id': 222,
        'course_name': '操作系统',
        'classroom_name': '2026春1班',
        'lesson_id': 333,
        'teacher': {'name': '李老师', 'avatar': 'https://example.com/a.png'},
      });
      expect(rcCourse.courseId, '111');
      expect(rcCourse.classId, '222');
      expect(rcCourse.name, '操作系统');
      expect(rcCourse.teacher, '李老师');
      expect(rcCourse.lessonId, '333');
      expect(rcCourse.platform, PlatformType.rainClassroom);
    });

    test('ActiveType.fromValue and getSignTypeFromIndex map expected values', () {
      expect(ActiveType.fromValue(2), ActiveType.signIn);
      expect(ActiveType.fromValue(42), ActiveType.quiz);
      expect(ActiveType.fromValue(-999), isNull);

      expect(getSignTypeFromIndex(0), SignType.normal);
      expect(getSignTypeFromIndex(2), SignType.qrCode);
      expect(getSignTypeFromIndex(3), SignType.pattern);
      expect(getSignTypeFromIndex(4), SignType.location);
      expect(getSignTypeFromIndex(5), SignType.code);
    });

    test('RCCourseApi.mergeCoursesList keeps all courses and pins on-lesson', () {
      final rawCourses = [
        {
          'course_id': 101,
          'classroom_id': 1001,
          'course_name': '高等数学',
          'classroom_name': '1班',
          'teacher': {'name': '王老师', 'avatar': ''},
        },
        {
          'course_id': 202,
          'classroom_id': 2002,
          'course_name': '大学物理',
          'classroom_name': '2班',
          'teacher': {'name': '赵老师', 'avatar': ''},
        },
      ];

      // on-lesson 为空或 null 时，仍展示全部已加入课程
      final emptyOnLesson = RCCourseApi.mergeCoursesList(rawCourses, []);
      expect(emptyOnLesson.length, 2);
      expect(emptyOnLesson[0].name, '高等数学');
      expect(emptyOnLesson[0].lessonId, isNull);
      expect(emptyOnLesson[1].name, '大学物理');
      expect(emptyOnLesson[1].lessonId, isNull);

      final nullOnLesson = RCCourseApi.mergeCoursesList(rawCourses, null);
      expect(nullOnLesson.length, 2);

      // 有正在上课的课程时置顶并附带 lessonId
      final withOnLesson = RCCourseApi.mergeCoursesList(rawCourses, [
        {'courseId': '202', 'classroomId': '2002', 'lessonId': '9999'},
      ]);
      expect(withOnLesson.length, 2);
      expect(withOnLesson[0].name, '大学物理');
      expect(withOnLesson[0].lessonId, '9999');
      expect(withOnLesson[1].name, '高等数学');
      expect(withOnLesson[1].lessonId, isNull);
    });
  });

  group('CourseHelperPage integration & desktop fallbacks', () {
    testWidgets(
      'CourseHelperPage integrates with ClassroomTheme without nested MaterialApp',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('hfut-helper-'),
        ))!;
        SharedPreferences.setMockInitialValues({});
        const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathChannel,
          (_) async => root.path,
        );

        final app = AppController(
          MemoryStorage(root),
          AppSettings(downloadDirectory: root.path),
          demo: true,
        );
        await tester.runAsync(app.initialize);
        courseHelperApiInitializer = ApiService.initialize;
        await tester.runAsync(initializeCourseHelper);

        addTearDown(() async {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            pathChannel,
            null,
          );
          app.autoSign.close();
          app.api.close();
          app.dispose();
          try {
            await root.delete(recursive: true);
          } catch (_) {}
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildClassroomTheme(
              const AppearanceSettings(),
              Brightness.light,
            ),
            home: Scaffold(body: CourseHelperPage(app: app)),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(MaterialApp), findsOneWidget);
        expect(find.byType(AppBar), findsNothing);
        final topCoursesTab = find.descendant(
          of: find.byType(SegmentedButton<int>),
          matching: find.text('课程'),
        );
        final topAccountsTab = find.descendant(
          of: find.byType(SegmentedButton<int>),
          matching: find.text('账号'),
        );
        expect(topCoursesTab, findsOneWidget);
        expect(topAccountsTab, findsOneWidget);

        // 初始应在课程 Tab（IndexedStack index = 0）
        expect(tester.widget<IndexedStack>(find.byType(IndexedStack)).index, 0);

        // 切换到账号 Tab，IndexedStack 应真实切换为 1 且显示账号页内容
        await tester.tap(topAccountsTab);
        await tester.pumpAndSettle();
        expect(tester.widget<IndexedStack>(find.byType(IndexedStack)).index, 1);
        expect(find.text('暂无账号'), findsOneWidget);
        expect(find.byType(AppBar), findsNothing);

        // 验证顶部直接提供平台切换、添加账号、刷新状态与批量管理入口
        expect(find.text('学习通'), findsOneWidget);
        expect(find.text('雨课堂'), findsOneWidget);
        expect(find.text('添加账号'), findsOneWidget);
        expect(find.text('刷新状态'), findsOneWidget);
        expect(find.text('批量管理'), findsOneWidget);
        expect(find.text('关于'), findsNothing);

        // 切换到雨课堂后顶部应显示服务器切换按钮，再切回学习通
        await tester.tap(find.text('雨课堂'));
        await tester.pumpAndSettle();
        expect(PlatformManager().isRainClassroom, isTrue);
        expect(find.byIcon(Icons.dns), findsOneWidget);

        await tester.tap(find.text('学习通'));
        await tester.pumpAndSettle();
        expect(PlatformManager().isChaoxing, isTrue);

        // 切回课程 Tab，IndexedStack 应切换回 0
        await tester.tap(topCoursesTab);
        await tester.pumpAndSettle();
        expect(tester.widget<IndexedStack>(find.byType(IndexedStack)).index, 0);

        // 再切回账号 Tab，模拟在局部 Navigator 内打开二维码弹窗并在异步回调中关闭
        await tester.tap(topAccountsTab);
        await tester.pumpAndSettle();
        expect(tester.widget<IndexedStack>(find.byType(IndexedStack)).index, 1);

        final accountsContext = tester.element(find.byType(AccountsPage));
        BuildContext? dialogContext;
        // ignore: unawaited_futures
        showDialog<bool>(
          context: accountsContext,
          useRootNavigator: false,
          barrierDismissible: false,
          builder: (ctx) {
            dialogContext = ctx;
            return const AlertDialog(title: Text('二维码登录'));
          },
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('二维码登录'),
          ),
          findsOneWidget,
        );

        // 模拟异步轮询成功回调使用 dialogContext 关闭弹窗，不应 pop 空局部 Navigator
        await tester.pump(const Duration(milliseconds: 10));
        expect(dialogContext, isNotNull);
        final dialogNav = Navigator.of(dialogContext!);
        expect(dialogNav.canPop(), isTrue);
        dialogNav.pop(true);
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(AccountsPage), findsOneWidget);
        expect(courseHelperNavigatorKey.currentState?.canPop(), isFalse);
        expect(tester.takeException(), isNull);

        // 从 AccountsPage push 到 LoginPage 再 pop 返回 AccountsPage
        Navigator.of(accountsContext).push(
          MaterialPageRoute<bool>(
            builder: (_) => const LoginPage(initialLoginType: 'password'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(LoginPage), findsOneWidget);
        expect(courseHelperNavigatorKey.currentState?.canPop(), isTrue);

        final loginContext = tester.element(find.byType(LoginPage));
        Navigator.of(loginContext).pop(true);
        await tester.pumpAndSettle();

        expect(find.byType(LoginPage), findsNothing);
        expect(find.byType(AccountsPage), findsOneWidget);
        expect(courseHelperNavigatorKey.currentState?.canPop(), isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('ScanPage desktop fallback renders and returns manual text', (
      tester,
    ) async {
      String? captured;
      await tester.pumpWidget(
        MaterialApp(
          home: ScanPage(onScanResult: (value) => captured = value),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('桌面端扫码工具'), findsOneWidget);
      expect(find.text('选择图片识别二维码'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField),
        'https://mobilelearn.chaoxing.com/widget/sign/e?id=1',
      );
      await tester.tap(find.text('确认提交'));
      await tester.pumpAndSettle();

      expect(captured, 'https://mobilelearn.chaoxing.com/widget/sign/e?id=1');
    });

    testWidgets(
      'BaiduMapWidget desktop fallback renders and submits coordinates',
      (tester) async {
        BMFCoordinate? selectedCoord;
        String? selectedAddress;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BaiduMapWidget(
                onLocationSelectedWithAddress: (coord, addr) {
                  selectedCoord = coord;
                  selectedAddress = addr;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('手动设置位置坐标（桌面端）'), findsOneWidget);

        await tester.enterText(
          find.widgetWithText(TextFormField, '地址名称'),
          '翡翠湖校区 1 教',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, '纬度 (Latitude)'),
          '31.771234',
        );
        await tester.enterText(
          find.widgetWithText(TextFormField, '经度 (Longitude)'),
          '117.201234',
        );
        await tester.tap(find.text('应用坐标'));
        await tester.pumpAndSettle();

        expect(selectedAddress, '翡翠湖校区 1 教');
        expect(selectedCoord?.latitude, closeTo(31.771234, 1e-6));
        expect(selectedCoord?.longitude, closeTo(117.201234, 1e-6));
      },
    );

    testWidgets(
      'AccountsPage supports single removal (including current), batch management, and platform switch',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('hfut-accounts-'),
        ))!;
        SharedPreferences.setMockInitialValues({});
        const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathChannel,
          (_) async => root.path,
        );

        final app = AppController(
          MemoryStorage(root),
          AppSettings(downloadDirectory: root.path),
          demo: true,
        );
        await tester.runAsync(app.initialize);
        courseHelperApiInitializer = ApiService.initialize;
        await tester.runAsync(initializeCourseHelper);

        addTearDown(() async {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            pathChannel,
            null,
          );
          await tester.runAsync(() async {
            await AccountManager.removeAccounts(
              AccountManager.allAccounts.map((u) => u.uid).toList(),
            );
            await PlatformManager().setPlatform(PlatformType.chaoxing);
          });
          app.autoSign.close();
          app.api.close();
          app.dispose();
          try {
            await root.delete(recursive: true);
          } catch (_) {}
        });

        await tester.runAsync(() async {
          await PlatformManager().setPlatform(PlatformType.chaoxing);
          await AccountManager.addAccount(
            User(
              uid: '10001',
              name: '张三',
              avatar: '',
              phone: '13800000001',
              school: '合肥工业大学',
              platform: 'chaoxing',
              status: true,
            ),
          );
          await AccountManager.addAccount(
            User(
              uid: '10002',
              name: '李四',
              avatar: '',
              phone: '13800000002',
              school: '合肥工业大学',
              platform: 'chaoxing',
              status: false,
            ),
          );
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildClassroomTheme(
              const AppearanceSettings(),
              Brightness.light,
            ),
            home: const Scaffold(body: AccountsPage()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('张三'), findsOneWidget);
        expect(find.text('李四'), findsOneWidget);
        expect(find.text('当前'), findsOneWidget);
        expect(find.text('在线'), findsOneWidget);
        expect(find.text('已失效'), findsOneWidget);
        // 学习通当前账号在桌面端也显示环信闹铃按钮，且不存在 AppBar
        expect(find.byTooltip('消息推送'), findsOneWidget);
        expect(find.byType(AppBar), findsNothing);

        // 1. 平台切换：切到雨课堂显示暂无账号，再切回学习通恢复显示
        await tester.tap(find.text('雨课堂'));
        await tester.pumpAndSettle();
        expect(find.text('暂无账号'), findsOneWidget);
        expect(find.text('张三'), findsNothing);

        await tester.tap(find.text('学习通'));
        await tester.pumpAndSettle();
        expect(find.text('张三'), findsOneWidget);
        expect(find.text('李四'), findsOneWidget);

        // 2. 单账号移除当前账号（张三）
        await tester.tap(find.byIcon(Icons.more_vert).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除账号'));
        await tester.pumpAndSettle();
        expect(find.text('移除账号'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, '移除'));
        await tester.pumpAndSettle();

        expect(find.text('张三'), findsNothing);
        expect(find.text('李四'), findsOneWidget);
        expect(AccountManager.currentSessionId, isNull);
        expect(tester.takeException(), isNull);

        // 3. 批量管理模式移除剩余账号（含唯一/当前账号场景）
        await tester.tap(find.text('批量管理'));
        await tester.pumpAndSettle();
        expect(find.text('全选'), findsOneWidget);
        expect(find.text('移除(0)'), findsOneWidget);

        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        expect(find.text('移除(1)'), findsOneWidget);

        await tester.tap(find.text('移除(1)'));
        await tester.pumpAndSettle();
        expect(find.text('批量移除账号'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, '移除'));
        await tester.pumpAndSettle();

        expect(find.text('李四'), findsNothing);
        expect(find.text('暂无账号'), findsOneWidget);
        expect(AccountManager.allAccounts, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'CoursesPage supports mixed platform display, platform/status/keyword filters without AppBar',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildClassroomTheme(
              const AppearanceSettings(),
              Brightness.light,
            ),
            home: const Scaffold(body: CoursesPage()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(AppBar), findsNothing);
        // 桌面端也显示群聊入口按钮
        expect(find.text('群聊'), findsOneWidget);

        final state = tester.state<CoursesPageState>(find.byType(CoursesPage));
        state.setCoursesForTest([
          Course(
            courseId: 'cx-1',
            classId: 'cls-1',
            cpi: '1',
            image: '',
            name: '数据结构',
            teacher: '张老师',
            note: '计科2301',
            schools: '合肥工业大学',
            state: true,
            platform: PlatformType.chaoxing,
          ),
          Course(
            courseId: 'rc-1',
            classId: 'cls-2',
            image: '',
            name: '操作系统',
            teacher: '李老师',
            note: '软工2302',
            state: true,
            platform: PlatformType.rainClassroom,
            lessonId: 'lesson-100',
          ),
          Course(
            courseId: 'rc-2',
            classId: 'cls-3',
            image: '',
            name: '计算机网络',
            teacher: '王老师',
            note: '网安2301',
            state: true,
            platform: PlatformType.rainClassroom,
          ),
        ]);
        await tester.pumpAndSettle();

        // 混合显示：三门课均可见
        expect(find.text('数据结构'), findsOneWidget);
        expect(find.text('操作系统'), findsOneWidget);
        expect(find.text('计算机网络'), findsOneWidget);
        expect(find.text('全部 (3)'), findsOneWidget);
        expect(find.text('学习通 (1)'), findsOneWidget);
        expect(find.text('雨课堂 (2)'), findsOneWidget);
        expect(find.text('仅上课中 (1)'), findsOneWidget);

        // 平台筛选：仅学习通
        await tester.tap(find.text('学习通 (1)'));
        await tester.pumpAndSettle();
        expect(find.text('数据结构'), findsOneWidget);
        expect(find.text('操作系统'), findsNothing);
        expect(find.text('计算机网络'), findsNothing);

        // 状态筛选：仅上课中
        await tester.tap(find.text('仅上课中 (1)'));
        await tester.pumpAndSettle();
        expect(find.text('数据结构'), findsNothing);
        expect(find.text('操作系统'), findsOneWidget);
        expect(find.text('计算机网络'), findsNothing);

        // 清除筛选后按关键词搜索
        await tester.tap(find.text('清除筛选'));
        await tester.pumpAndSettle();
        expect(find.text('数据结构'), findsOneWidget);
        expect(find.text('操作系统'), findsOneWidget);
        expect(find.text('计算机网络'), findsOneWidget);

        await tester.enterText(find.byType(TextField), '王老师');
        await tester.pumpAndSettle();
        expect(find.text('数据结构'), findsNothing);
        expect(find.text('操作系统'), findsNothing);
        expect(find.text('计算机网络'), findsOneWidget);
      },
    );

    testWidgets(
      'RainClassroomPushService supports changjiang server polling, persistence, classroom events and AccountsPage toggle',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('hfut-rc-push-'),
        ))!;
        SharedPreferences.setMockInitialValues({});
        const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathChannel,
          (_) async => root.path,
        );

        await tester.runAsync(() async {
          await StorageManager.initialize();
          await PlatformManager().initialize();
          await AccountManager.initialize();
        });

        final pushService = RainClassroomPushService();
        pushService.resetForTest();

        addTearDown(() async {
          pushService.resetForTest();
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            pathChannel,
            null,
          );
          try {
            await root.delete(recursive: true);
          } catch (_) {}
        });

        // 1. 默认开启，支持持久化开关切换
        await tester.runAsync(pushService.initialize);
        expect(pushService.isEnabled, isTrue);
        await tester.runAsync(() => pushService.setEnabled(false));
        expect(pushService.isEnabled, isFalse);
        expect(StorageManager.prefs.getBool('rc_push_enabled'), isFalse);
        await tester.runAsync(() => pushService.setEnabled(true));
        expect(pushService.isEnabled, isTrue);
        expect(StorageManager.prefs.getBool('rc_push_enabled'), isTrue);

        // 2. 桌面端学习通提示文案
        expect(
          EasemobIM().loginSuccessMessage,
          contains('环信已登录'),
        );

        // 3. 挂载带 courseHelperNavigatorKey 的界面用于接收 SnackBar
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: courseHelperNavigatorKey,
            theme: buildClassroomTheme(
              const AppearanceSettings(),
              Brightness.light,
            ),
            home: const Scaffold(body: AccountsPage()),
          ),
        );
        await tester.pumpAndSettle();

        // 注入 mock fetcher：首次返回空基线，第二次返回长江雨课堂新上课课程
        var pollRound = 0;
        final capturedUserIds = <String?>[];
        pushService.onLessonFetcher = ({String? userId}) async {
          capturedUserIds.add(userId);
          pollRound++;
          if (pollRound == 1) return [];
          return [
            {
              'lessonId': 'cj-lesson-1',
              'courseId': 'cj-course-1',
              'courseName': '编译原理',
            },
          ];
        };

        // 设置雨课堂服务器为长江雨课堂，并添加雨课堂账号，但前台仍停留在学习通平台
        await tester.runAsync(() async {
          await PlatformManager().setServer(RainClassroomServerType.changjiang);
          await PlatformManager().setPlatform(PlatformType.rainClassroom);
          await AccountManager.addAccount(
            User(
              uid: 'rc-u-1',
              name: '雨课堂同学',
              avatar: '',
              school: '合肥工业大学',
              phone: '13800000001',
              platform: 'rainClassroom',
              status: true,
            ),
          );
          await PlatformManager().setPlatform(PlatformType.chaoxing);
        });
        await tester.pumpAndSettle();
        expect(PlatformManager().isChaoxing, isTrue);

        // 重置轮询基线并手动触发两次轮询，验证跨平台后台轮询与 SnackBar 展示
        pushService.stop();
        pollRound = 0;
        capturedUserIds.clear();

        await tester.runAsync(pushService.pollOnceForTest);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('进入课堂'), findsNothing);

        await tester.runAsync(pushService.pollOnceForTest);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(capturedUserIds, everyElement('rc-u-1'));
        expect(find.text('长江雨课堂 · 上课提醒'), findsOneWidget);
        expect(find.text('编译原理 正在上课'), findsOneWidget);
        expect(find.text('进入课堂'), findsOneWidget);

        // 4. 课堂内实时事件通知
        await tester.runAsync(
          () => RainClassroomPushService.notifyClassroomEvent(
            title: '长江雨课堂 · 新随堂题目',
            body: '编译原理 发布了新题目（限时 60s）',
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('长江雨课堂 · 新随堂题目'), findsOneWidget);
        expect(find.text('编译原理 发布了新题目（限时 60s）'), findsOneWidget);

        // 5. 切到雨课堂平台后，AccountsPage 当前账号卡片显示「长江雨课堂消息推送」闹铃按钮
        await tester.tap(find.text('雨课堂'));
        await tester.pumpAndSettle();

        final rcPushBtn = find.byTooltip('长江雨课堂消息推送');
        expect(rcPushBtn, findsOneWidget);
        await tester.tap(rcPushBtn);
        await tester.pumpAndSettle();
        expect(pushService.isEnabled, isFalse);
        expect(find.text('已关闭长江雨课堂消息推送'), findsOneWidget);

        await tester.tap(rcPushBtn);
        await tester.pumpAndSettle();
        expect(pushService.isEnabled, isTrue);
        expect(find.text('已开启长江雨课堂消息推送'), findsOneWidget);

        pushService.stop();
        await tester.pumpAndSettle();
      },
    );
  });

  group('EasemobWebViewBridge message parsing', () {
    test('extracts att_chat_course sign-in activity from bridged message', () {
      final msg = EasemobGroupMessage.fromJson({
        'id': '1234567890',
        'from': 'teacher_01',
        'to': 'group_999',
        'time': 1760000000000,
        'type': 'custom',
        'msg': '',
        'ext': {
          'attachment': {
            'att_chat_course': {
              'atype': 2,
              'atypeName': '签到',
              'aid': '987654321',
              'title': '第3周课堂签到',
              'subTitle': '请尽快完成位置签到',
              'url': 'https://mobilelearn.chaoxing.com/widget/sign/pcStuSignController/preSign?activeId=987654321',
              'courseInfo': {
                'courseid': '200100',
                'classid': '300200',
                'coursename': '计算机网络',
              },
            },
          },
        },
      });

      expect(msg.id, '1234567890');
      expect(msg.from, 'teacher_01');
      expect(msg.to, 'group_999');
      expect(msg.time, 1760000000000);
      expect(msg.isSignInActivity, isTrue);

      final activity = msg.courseActivity;
      expect(activity, isNotNull);
      expect(activity!.active.type, ActiveType.signIn.value);
      expect(activity.active.id, '987654321');
      expect(activity.active.name, '第3周课堂签到');
      expect(activity.active.description, '请尽快完成位置签到');
      expect(activity.activeTypeName, '签到');
      expect(activity.courseId, '200100');
      expect(activity.classId, '300200');
      expect(activity.courseName, '计算机网络');
    });

    test('parses stringified ext and plain text group messages safely', () {
      final activityMsg = EasemobGroupMessage.fromJson({
        'mid': 'm-2',
        'from': 'teacher_02',
        'to': 'group_888',
        'time': '1760000001000',
        'type': 'txt',
        'ext': '{"attachment":{"att_chat_course":{"atype":"42","aid":555,"title":"随堂测验"}},"em_apns_ext":{"em_push_title":"操作系统"}}',
      });

      expect(activityMsg.isSignInActivity, isFalse);
      expect(activityMsg.courseActivity, isNotNull);
      expect(activityMsg.courseActivity!.active.type, ActiveType.quiz.value);
      expect(activityMsg.courseActivity!.active.id, '555');
      expect(activityMsg.courseActivity!.courseName, '操作系统');

      final plainMsg = EasemobGroupMessage.fromJson({
        'id': 'm-3',
        'from': 'student_01',
        'to': 'group_888',
        'time': 1760000002000,
        'type': 'txt',
        'msg': '老师好，请问今天有签到吗？',
        'ext': <String, dynamic>{},
      });

      expect(plainMsg.courseActivity, isNull);
      expect(plainMsg.isSignInActivity, isFalse);
      expect(plainMsg.msg, '老师好，请问今天有签到吗？');
    });

    test('single-flight login coalesces concurrent and ready-triggered logins', () async {
      final bridge = EasemobWebViewBridge();
      bridge.resetForTest();
      bridge.debugForceSupported = true;
      addTearDown(bridge.resetForTest);

      var jsLoginCount = 0;
      final jsCompleter = Completer<Map<String, dynamic>>();
      bridge.debugCallJsOverride = (method, params) {
        if (method == 'login') {
          jsLoginCount++;
          return jsCompleter.future;
        }
        return Future.value({'ok': true});
      };

      // 未 ready 时并发发起两次 login，随后触发 ready 事件
      final f1 = bridge.login('u_1001', 'pwd_123');
      final f2 = bridge.login('u_1001', 'pwd_123');
      bridge.handleBridgeEventForTest({'event': 'ready'});

      await Future<void>.delayed(Duration.zero);
      expect(jsLoginCount, 1);

      jsCompleter.complete({'ok': true});
      expect(await f1, isTrue);
      expect(await f2, isTrue);
      expect(bridge.isConnected, isTrue);

      // 已连接同一账号时再次 login 直接返回 true，不触发第二次 JS 调用
      expect(await bridge.login('u_1001', 'pwd_123'), isTrue);
      expect(jsLoginCount, 1);
    });
  });

  group('GroupsPage display and filtering', () {
    testWidgets(
      'GroupsPage shows course and non-course groups, status chip, filters and navigates to GroupMessagesPage',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildClassroomTheme(
              const AppearanceSettings(),
              Brightness.light,
            ),
            home: const GroupsPage(),
          ),
        );
        await tester.pumpAndSettle();

        final state = tester.state<GroupsPageState>(find.byType(GroupsPage));
        state.setGroupsForTest(
          const [
            EasemobGroup(
              groupId: 'g-course-1',
              groupName: '计算机网络课程群',
              desc: '{"courseInfo":{"courseId":"101"}}',
              memberCount: 68,
            ),
            EasemobGroup(
              groupId: 'g-chat-1',
              groupName: '学习交流群',
              memberCount: 12,
            ),
            EasemobGroup(
              groupId: 'g-course-2',
              groupName: '操作系统课程群',
              desc: '{"courseInfo":{"courseId":"102"}}',
              memberCount: 54,
            ),
          ],
          isLoggedIn: true,
          isBridgeConnected: true,
        );
        await tester.pumpAndSettle();

        expect(find.text('全部群聊 (3)'), findsOneWidget);
        expect(find.text('非课程群 (1)'), findsOneWidget);
        expect(find.text('课程群 (2)'), findsOneWidget);
        expect(find.text('实时连接已就绪'), findsOneWidget);

        expect(find.text('学习交流群'), findsOneWidget);
        expect(find.text('计算机网络课程群'), findsOneWidget);
        expect(find.text('操作系统课程群'), findsOneWidget);

        // 筛选非课程群
        await tester.tap(find.text('非课程群 (1)'));
        await tester.pumpAndSettle();
        expect(find.text('学习交流群'), findsOneWidget);
        expect(find.text('计算机网络课程群'), findsNothing);
        expect(find.text('操作系统课程群'), findsNothing);

        // 筛选课程群
        await tester.tap(find.text('课程群 (2)'));
        await tester.pumpAndSettle();
        expect(find.text('学习交流群'), findsNothing);
        expect(find.text('计算机网络课程群'), findsOneWidget);
        expect(find.text('操作系统课程群'), findsOneWidget);

        // 切回全部群聊，验证桥接未连接时显示「仅群聊列表」及空名称兜底
        await tester.tap(find.text('全部群聊 (3)'));
        await tester.pumpAndSettle();

        state.setGroupsForTest(
          const [
            EasemobGroup(
              groupId: 'g-course-1',
              groupName: '计算机网络课程群',
              desc: '{"courseInfo":{"courseId":"101"}}',
              memberCount: 68,
            ),
            EasemobGroup(
              groupId: 'g-empty-name',
              groupName: '',
              desc: '{"courseInfo":{"coursename":"概率论与数理统计"}}',
              memberCount: 135,
            ),
            EasemobGroup(
              groupId: 'g-fallback',
              groupName: '',
              memberCount: 10,
            ),
          ],
          isLoggedIn: true,
          isBridgeConnected: false,
        );
        await tester.pumpAndSettle();
        expect(find.text('仅群聊列表'), findsOneWidget);
        expect(find.text('概率论与数理统计'), findsOneWidget);
        expect(find.text('群聊 g-fallback'), findsOneWidget);

        // 点击课程群可进入 GroupMessagesPage 且标题使用 displayName
        await tester.tap(find.text('概率论与数理统计'));
        await tester.pumpAndSettle();
        expect(find.byType(GroupMessagesPage), findsOneWidget);
        expect(find.text('概率论与数理统计'), findsOneWidget);
      },
    );

    test('EasemobGroup.displayName resolves non-empty name and AccountManager.getActiveAccountForPlatform is platform-isolated', () async {
      final root = await Directory.systemTemp.createTemp('hfut-easemob-acc-');
      SharedPreferences.setMockInitialValues({});
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (_) async => root.path);
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathChannel, null);
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });

      await StorageManager.initialize();
      await PlatformManager().initialize();
      await AccountManager.initialize();

      await PlatformManager().setPlatform(PlatformType.chaoxing);
      await AccountManager.addAccount(
        User(
          uid: 'cx-100',
          name: '学习通同学',
          avatar: '',
          school: '合肥工业大学',
          phone: '13800000100',
          platform: 'chaoxing',
          status: true,
          imAccount: {'userName': 'cx_im_100', 'password': 'secret'},
        ),
      );
      await PlatformManager().setPlatform(PlatformType.rainClassroom);
      await AccountManager.addAccount(
        User(
          uid: 'rc-200',
          name: '雨课堂同学',
          avatar: '',
          school: '合肥工业大学',
          phone: '13800000200',
          platform: 'rainClassroom',
          status: true,
        ),
      );

      // 当前平台在雨课堂时，仍能拿到学习通活跃账号的 IM 凭据
      expect(PlatformManager().isRainClassroom, isTrue);
      final cxActive =
          AccountManager.getActiveAccountForPlatform(PlatformType.chaoxing);
      expect(cxActive?.uid, 'cx-100');
      expect(cxActive?.imAccount?['userName'], 'cx_im_100');

      const emptyNameGroup = EasemobGroup(
        groupId: '329942027010049',
        groupName: '',
        desc:
            '{"groupType":1,"courseInfo":{"classid":159292464,"coursename":"概率论与数理统计","imageUrl":"https://example.com/a.png"}}',
      );
      expect(emptyNameGroup.isCourseGroup, isTrue);
      expect(emptyNameGroup.displayName, '概率论与数理统计');
      expect(emptyNameGroup.avatarUrlFromDesc, 'https://example.com/a.png');

      const fallbackGroup = EasemobGroup(
        groupId: '999000',
        groupName: '   ',
        desc: '',
      );
      expect(fallbackGroup.displayName, '群聊 999000');
    });
  });

  group('Easemob media, extended attachments & GroupMessagesPage rendering', () {
    test('parses native img/file fields, mediaHeadersFor and senderDisplayName', () {
      final imgMsg = EasemobGroupMessage.fromJson({
        'id': 'img-1',
        'from': 'user_1001',
        'to': 'group_1',
        'time': 1760000010000,
        'type': 'img',
        'url': 'https://a1.easemob.com/cx-dev/cxstudy/chatfiles/img-raw',
        'thumb': 'https://a1.easemob.com/cx-dev/cxstudy/chatfiles/img-thumb',
        'filename': 'board.png',
        'file_length': 204800,
        'secret': 'sec-raw',
        'thumbSecret': 'sec-thumb',
        'ext': {'userName': '张老师'},
      });

      expect(imgMsg.senderDisplayName, '张老师');
      expect(imgMsg.url, 'https://a1.easemob.com/cx-dev/cxstudy/chatfiles/img-raw');
      expect(imgMsg.thumbUrl, 'https://a1.easemob.com/cx-dev/cxstudy/chatfiles/img-thumb');
      expect(imgMsg.filename, 'board.png');
      expect(imgMsg.fileSize, 204800);
      expect(imgMsg.secret, 'sec-raw');
      expect(imgMsg.thumbSecret, 'sec-thumb');

      final imgAtt = imgMsg.richAttachment;
      expect(imgAtt, isNotNull);
      expect(imgAtt!.kind, EasemobAttachmentKind.image);
      expect(imgAtt.isEasemobMedia, isTrue);

      final thumbHeaders = EasemobIM().mediaHeadersFor(imgMsg, thumbnail: true);
      expect(thumbHeaders['Accept'], 'application/octet-stream');
      expect(thumbHeaders['share-secret'], 'sec-thumb');
      expect(thumbHeaders['thumbnail'], 'true');

      final rawHeaders = EasemobIM().mediaHeadersFor(imgMsg);
      expect(rawHeaders['share-secret'], 'sec-raw');
      expect(rawHeaders.containsKey('thumbnail'), isFalse);

      final fileMsg = EasemobGroupMessage.fromJson({
        'id': 'file-1',
        'from': 'user_1002',
        'to': 'group_1',
        'time': 1760000011000,
        'type': 'file',
        'url': 'https://a1.easecdn.com/cx-dev/cxstudy/chatfiles/doc-1',
        'filename': '实验指导书.pdf',
        'fileSize': 1572864,
        'secret': 'sec-doc',
        'ext': {
          'attachment': {
            'att_chat_course': {'senderName': '助教小王'},
          },
        },
      });
      expect(fileMsg.senderDisplayName, '助教小王');
      final fileAtt = fileMsg.richAttachment;
      expect(fileAtt, isNotNull);
      expect(fileAtt!.kind, EasemobAttachmentKind.file);
      expect(fileAtt.filename, '实验指导书.pdf');
      expect(fileAtt.fileSize, 1572864);

      final fallbackSender = EasemobGroupMessage.fromJson({
        'id': 'txt-1',
        'from': '',
        'to': 'group_1',
        'time': 1760000012000,
        'type': 'txt',
        'msg': '你好',
      });
      expect(fallbackSender.senderDisplayName, '群成员');
    });

    test('parses chaoxing ext.attachment clouddisk, notice and link cards', () {
      final cloudMsg = EasemobGroupMessage.fromJson({
        'id': 'cloud-1',
        'from': 'teacher_1',
        'to': 'group_1',
        'time': 1760000020000,
        'type': 'custom',
        'ext': {
          'nickName': '李教授',
          'attachment': {
            'att_clouddisk': {
              'name': '第4章课件.pptx',
              'size': 2097152,
              'downloadUrl': 'https://pan-yz.chaoxing.com/download/123',
              'shareUrl': 'https://pan-yz.chaoxing.com/share/123',
            },
          },
        },
      });

      expect(cloudMsg.senderDisplayName, '李教授');
      final cloudAtt = cloudMsg.richAttachment;
      expect(cloudAtt, isNotNull);
      expect(cloudAtt!.kind, EasemobAttachmentKind.file);
      expect(cloudAtt.filename, '第4章课件.pptx');
      expect(cloudAtt.fileSize, 2097152);
      expect(cloudAtt.url, 'https://pan-yz.chaoxing.com/download/123');
      expect(cloudAtt.shareUrl, 'https://pan-yz.chaoxing.com/share/123');
      expect(EasemobIM().mediaHeadersFor(cloudMsg), isEmpty);

      final noticeMsg = EasemobGroupMessage.fromJson({
        'id': 'notice-1',
        'from': 'teacher_2',
        'to': 'group_1',
        'time': 1760000021000,
        'type': 'custom',
        'ext': {
          'attachment': {
            'att_notice': {
              'title': '期中考试安排',
              'content': '本周五下午 2:00 在教学楼 A201 考试',
              'url': 'https://mooc1.chaoxing.com/notice/88',
            },
          },
        },
      });
      final noticeAtt = noticeMsg.richAttachment;
      expect(noticeAtt, isNotNull);
      expect(noticeAtt!.kind, EasemobAttachmentKind.notice);
      expect(noticeAtt.title, '期中考试安排');
      expect(noticeAtt.subtitle, '本周五下午 2:00 在教学楼 A201 考试');
      expect(noticeAtt.url, 'https://mooc1.chaoxing.com/notice/88');
    });

    testWidgets(
      'GroupMessagesPage renders senderDisplayName, image, file and notice cards',
      (tester) async {
        const group = EasemobGroup(
          groupId: 'g-media-1',
          groupName: '软件工程课程群',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildClassroomTheme(
              const AppearanceSettings(),
              Brightness.light,
            ),
            home: const GroupMessagesPage(group: group),
          ),
        );
        await tester.pumpAndSettle();

        final state = tester.state<GroupMessagesPageState>(
          find.byType(GroupMessagesPage),
        );
        state.setMessagesForTest([
          EasemobGroupMessage.fromJson({
            'id': 'm-img',
            'from': 'u_1',
            'to': 'g-media-1',
            'time': 1760000030000,
            'type': 'img',
            'url': 'https://example.com/raw.png',
            'thumb': 'https://example.com/thumb.png',
            'ext': {'userName': '王老师'},
          }),
          EasemobGroupMessage.fromJson({
            'id': 'm-file',
            'from': 'u_2',
            'to': 'g-media-1',
            'time': 1760000029000,
            'type': 'custom',
            'ext': {
              'nickName': '陈助教',
              'attachment': {
                'att_clouddisk': {
                  'name': '需求规格说明书.docx',
                  'size': 512000,
                  'downloadUrl': 'https://pan-yz.chaoxing.com/download/doc',
                  'shareUrl': 'https://pan-yz.chaoxing.com/share/doc',
                },
              },
            },
          }),
          EasemobGroupMessage.fromJson({
            'id': 'm-notice',
            'from': 'u_3',
            'to': 'g-media-1',
            'time': 1760000028000,
            'type': 'custom',
            'ext': {
              'senderName': '教务通知',
              'attachment': {
                'att_notice': {
                  'title': '实验报告截止提醒',
                  'content': '请于周日前提交第一次实验报告',
                  'url': 'https://mooc1.chaoxing.com/notice/1',
                },
              },
            },
          }),
        ]);
        await tester.pumpAndSettle();

        expect(find.text('王老师'), findsOneWidget);
        expect(find.byType(Image), findsOneWidget);

        expect(find.text('陈助教'), findsOneWidget);
        expect(find.text('需求规格说明书.docx'), findsOneWidget);
        expect(find.text('500.0 KB'), findsOneWidget);
        expect(find.text('下载'), findsOneWidget);
        expect(find.text('打开链接'), findsOneWidget);

        expect(find.text('教务通知'), findsOneWidget);
        expect(find.text('实验报告截止提醒'), findsOneWidget);
        expect(find.text('请于周日前提交第一次实验报告'), findsOneWidget);
        expect(find.text('打开'), findsOneWidget);

        // 点击图片缩略图应弹出 InteractiveViewer 预览弹窗
        await tester.tap(find.byType(Image));
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(find.text('保存到本地'), findsOneWidget);

        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsNothing);
      },
    );
  });
}
