import 'dart:io';

import 'package:flutter/material.dart' show ScaffoldMessenger;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/course_helper/api/api_service.dart';
import 'package:hfut_live/course_helper/course_helper_bootstrap.dart';
import 'package:hfut_live/main.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/job.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/hfut_api.dart';
import 'package:hfut_live/services/job_queue.dart';
import 'package:hfut_live/ui/batch_transcript_dialog.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show MemoryStorage;

class _BatchFakeApi extends HfutApi {
  _BatchFakeApi(super.settings);

  @override
  Future<CourseDetail> detail(Course course, {String? accessCode}) async =>
      CourseDetail(
        course: course,
        streams: const [],
        recordings: [
          MediaSource(
            id: '${course.id}-ppt',
            name: 'PPT 电脑画面',
            url: 'http://127.0.0.1:9/ppt_${course.id}.mp4',
          ),
          MediaSource(
            id: '${course.id}-teacher',
            name: '教师画面',
            url: 'http://127.0.0.1:9/teacher_${course.id}.mp4',
          ),
        ],
        raw: course.raw,
      );
}

void main() {
  group('pickTranscriptSource 通道选择', () {
    test('按 auto / teacher / ppt 正确选择录像通道并过滤直播源', () {
      const liveSource = MediaSource(
        id: 'live-1',
        name: '教师直播',
        url: 'rtmp://127.0.0.1/live',
        live: true,
      );
      const pptSource = MediaSource(
        id: 'ppt-1',
        name: 'PPT 课件画面',
        url: 'https://host/ppt.mp4',
      );
      const teacherSource = MediaSource(
        id: 'teacher-1',
        name: '主讲教师画面',
        url: 'https://host/teacher.mp4',
      );
      const audioSource = MediaSource(
        id: 'audio-1',
        name: '纯音频备份',
        url: 'https://host/audio.m4a',
        audio: true,
      );

      expect(pickTranscriptSource(const [liveSource]), isNull);
      expect(
        pickTranscriptSource(const [liveSource, pptSource, teacherSource])?.id,
        'teacher-1',
      );
      expect(
        pickTranscriptSource(
          const [liveSource, pptSource, teacherSource, audioSource],
          channelPreference: 'auto',
        )?.id,
        'audio-1',
      );
      expect(
        pickTranscriptSource(
          const [liveSource, pptSource, teacherSource],
          channelPreference: 'ppt',
        )?.id,
        'ppt-1',
      );
      expect(
        pickTranscriptSource(
          const [liveSource, pptSource],
          channelPreference: 'teacher',
        )?.id,
        'ppt-1',
      );
    });
  });

  group('MediaJob 与 JobQueue 定时预约生命周期', () {
    test('notBefore 序列化/反序列化区分预约挂起与中断任务，且支持立即执行', () async {
      await initializeDateFormatting('zh_CN');
      final root = await Directory.systemTemp.createTemp('hfut-sched-job-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });

      final future = DateTime.now().add(const Duration(minutes: 20));
      final scheduledJob = MediaJob(
        id: 'sched-1',
        title: '高等数学',
        course: '高等数学',
        source: const MediaSource(
          id: 's1',
          name: '教师',
          url: r'C:\nonexistent\test1.mp4',
        ),
        kind: JobKind.transcript,
        notBefore: future,
        status: JobStatus.queued,
        stage: '已预约',
      );
      expect(scheduledJob.isScheduledPending, isTrue);

      final restoredScheduled = MediaJob.fromJson(scheduledJob.toJson());
      expect(restoredScheduled.status, JobStatus.queued);
      expect(restoredScheduled.isScheduledPending, isTrue);

      final pastJob = MediaJob(
        id: 'past-1',
        title: '旧任务',
        course: '旧任务',
        source: const MediaSource(
          id: 's2',
          name: '教师',
          url: r'C:\nonexistent\test2.mp4',
        ),
        kind: JobKind.transcript,
        notBefore: DateTime.now().subtract(const Duration(minutes: 5)),
        status: JobStatus.queued,
      );
      expect(MediaJob.fromJson(pastJob.toJson()).status, JobStatus.failed);

      final plainQueued = MediaJob(
        id: 'plain-1',
        title: '普通中断',
        course: '普通',
        source: const MediaSource(
          id: 's3',
          name: '教师',
          url: r'C:\nonexistent\test3.mp4',
        ),
        kind: JobKind.transcript,
        status: JobStatus.queued,
      );
      expect(MediaJob.fromJson(plainQueued.toJson()).status, JobStatus.failed);

      final storage = MemoryStorage(root);
      final api = _BatchFakeApi(AppSettings(downloadDirectory: root.path));
      final queue = JobQueue(storage, api, api.settings);
      await queue.load();

      final j1 = queue.enqueue(
        title: '课程A',
        course: '数学',
        source: const MediaSource(
          id: 'a1',
          name: '教师',
          url: r'C:\nonexistent\a.mp4',
        ),
        kind: JobKind.transcript,
        notBefore: future,
      );
      final j2 = queue.enqueue(
        title: '课程B',
        course: '数学',
        source: const MediaSource(
          id: 'b1',
          name: '教师',
          url: r'C:\nonexistent\b.mp4',
        ),
        kind: JobKind.transcript,
        notBefore: future,
      );
      expect(j1.id, isNot(j2.id));
      expect(j1.isScheduledPending, isTrue);
      expect(j2.isScheduledPending, isTrue);
      expect(j1.stage, startsWith('已预约'));

      queue.runScheduledNow(j1);
      expect(j1.notBefore, isNull);
      expect(j1.isScheduledPending, isFalse);
      expect(j2.isScheduledPending, isTrue);

      queue.cancel(j2);
      expect(j2.status, JobStatus.cancelled);
      await queue.shutdown();
      api.close();
    });
  });

  group('回放资料库与下载管理 批量/定时转文字 UI 端到端测试', () {
    Future<(AppController, Directory)> createBatchTestApp(
      WidgetTester tester, {
      Size size = const Size(1120, 860),
    }) async {
      await initializeDateFormatting('zh_CN');
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('hfut-batch-ui-'),
      ))!;
      SharedPreferences.setMockInitialValues({});
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        (_) async => root.path,
      );
      final storage = MemoryStorage(root);
      await storage.setSecret('auto_login', 'disabled');
      await storage.setSecret('dashscope_key', 'sk-batch-test');

      final settings = AppSettings(downloadDirectory: root.path);
      final fakeApi = _BatchFakeApi(settings);
      final app = AppController(storage, settings, demo: false, api: fakeApi);
      await tester.runAsync(app.initialize);
      courseHelperApiInitializer = ApiService.initialize;
      await tester.runAsync(initializeCourseHelper);

      final now = DateTime.now();
      app.connected = true;
      app.courses = [
        Course({
          'id': 'c1',
          'courseName': '高等数学',
          'name': '高等数学-第一讲',
          'teacherName': '王老师',
          'classroomName': '翡翠湖 101',
          'status': 3,
          'startTime': now
              .subtract(const Duration(days: 2))
              .toIso8601String(),
          'endTime': now
              .subtract(const Duration(days: 2))
              .add(const Duration(hours: 2))
              .toIso8601String(),
          'resourceId': 'res-1',
        }),
        Course({
          'id': 'c2',
          'courseName': '线性代数',
          'name': '线性代数-第二讲',
          'teacherName': '李老师',
          'classroomName': '翡翠湖 202',
          'status': 3,
          'startTime': now
              .subtract(const Duration(days: 1))
              .toIso8601String(),
          'endTime': now
              .subtract(const Duration(days: 1))
              .add(const Duration(hours: 2))
              .toIso8601String(),
          'resourceId': 'res-2',
        }),
      ];

      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(() async {
        for (final j in app.jobs.jobs.toList()) {
          app.jobs.cancel(j);
        }
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathChannel,
          null,
        );
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        app.autoSign.close();
        app.api.close();
        app.dispose();
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      });
      return (app, root);
    }

    testWidgets('桌面端支持回放多选、批量定时预约转写与任务队列立即开始操作', (tester) async {
      final (app, _) = await createBatchTestApp(tester);
      await tester.pumpWidget(ClassroomApp(controller: app));
      await tester.pumpAndSettle();

      await tester.tap(find.text('回放资料库'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('批量转文字'));
      await tester.pumpAndSettle();
      expect(find.text('已选 0 节'), findsOneWidget);

      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 节'), findsOneWidget);

      await tester.tap(find.text('转文字（立即/定时）'));
      await tester.pumpAndSettle();

      expect(find.text('批量生成课堂文字（2 个）'), findsOneWidget);
      await tester.tap(find.text('定时预约'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('10 分钟后'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入定时队列'));
      await tester.pumpAndSettle();

      expect(app.jobs.jobs.length, 2);
      expect(
        app.jobs.jobs.every(
          (j) =>
              j.kind == JobKind.transcript &&
              j.isScheduledPending &&
              j.source.name == '教师画面',
        ),
        isTrue,
      );

      await tester.tap(find.text('下载与转写'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('立即开始'), findsNWidgets(2));
      expect(find.textContaining('已预约'), findsWidgets);
      expect(tester.takeException(), isNull);

      for (final j in app.jobs.jobs.toList()) {
        app.jobs.cancel(j);
      }
      await tester.pump();
    });

    testWidgets('手机 390x844 与 320px 窄屏批量定时转文字与队列界面零溢出', (tester) async {
      final (app, _) = await createBatchTestApp(
        tester,
        size: const Size(390, 844),
      );
      await tester.pumpWidget(ClassroomApp(controller: app));
      await tester.pumpAndSettle();

      await tester.tap(find.text('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('回放资料库').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('批量转文字'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('转文字（立即/定时）'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('定时预约'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入定时队列'));
      await tester.pumpAndSettle();

      expect(app.jobs.jobs.length, 2);

      ScaffoldMessenger.of(tester.element(find.text('更多'))).clearSnackBars();
      await tester.pumpAndSettle();

      await tester.tap(find.text('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载与转写').last);
      await tester.pumpAndSettle();
      expect(find.text('立即开始'), findsNWidgets(2));

      tester.view.physicalSize = const Size(320, 720);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      for (final j in app.jobs.jobs.toList()) {
        app.jobs.cancel(j);
      }
      await tester.pump();
    });
  });
}
