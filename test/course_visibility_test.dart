import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/course_visibility.dart';
import 'package:hfut_live/services/storage.dart';

Course lesson(
  String id, {
  String teacher = '张老师',
  String organization = '计算机学院',
  String? schedule,
  int day = 15,
}) => Course({
  'id': id,
  'courseName': '计算机网络',
  'teacherName': teacher,
  'organizationName': organization,
  'classroomName': '教室101',
  'startTime': '2026-10-${day.toString().padLeft(2, '0')}T08:00:00',
  'status': 3,
  if (schedule != null) 'scheduleId': schedule,
});

void main() {
  late Directory root;
  late AppStorage storage;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('hfut-visibility-');
    storage = AppStorage(root);
  });
  tearDown(() async => root.delete(recursive: true));

  test(
    'whole course remains hidden after restart and future synchronization',
    () async {
      final first = CourseVisibility(storage);
      await first.hide(lesson('first'));
      final restarted = CourseVisibility(AppStorage(root));
      await restarted.load();
      expect(restarted.isHidden(lesson('new-id', day: 22)), isTrue);
      expect(
        restarted.isHidden(lesson('other-teacher', teacher: '李老师')),
        isFalse,
      );
      expect(
        restarted.isHidden(lesson('other-school', organization: '数学学院')),
        isFalse,
      );
      await restarted.restoreRule(restarted.rules.single.id);
      await first.load();
      expect(first.isHidden(lesson('first')), isFalse);
    },
  );

  test(
    'one lesson survives live to recording identity changes without hiding next week',
    () async {
      final visibility = CourseVisibility(storage);
      await visibility.hide(
        lesson('live-1', schedule: 'schedule-1'),
        singleLesson: true,
      );
      expect(
        visibility.isHidden(lesson('recording:1', schedule: 'schedule-1')),
        isTrue,
      );
      expect(
        visibility.isHidden(lesson('live-2', schedule: 'schedule-1', day: 22)),
        isFalse,
      );
      expect(visibility.isHidden(lesson('other', schedule: 'other')), isFalse);
      await visibility.restoreCourse(
        lesson('recording:1', schedule: 'schedule-1'),
      );
      expect(visibility.rules, isEmpty);
    },
  );

  test(
    'two windows preserve unrelated changes and do not resurrect restored rules',
    () async {
      final a = CourseVisibility(storage);
      final b = CourseVisibility(AppStorage(root));
      await Future.wait([
        a.hide(lesson('a')),
        b.hide(lesson('b', teacher: '李老师')),
      ]);
      await a.load();
      expect(a.rules, hasLength(2));
      await a.restoreCourse(lesson('a'));
      await b.hide(lesson('c', teacher: '王老师'));
      await a.load();
      expect(a.rules, hasLength(2));
      expect(a.isHidden(lesson('a')), isFalse);
      expect(a.isHidden(lesson('b', teacher: '李老师')), isTrue);
      await b.restoreAll();
      await a.load();
      expect(a.rules, isEmpty);
    },
  );

  test(
    'failed save does not hide a course only until the next restart',
    () async {
      final broken = _FailingStorage(root);
      final visibility = CourseVisibility(broken);
      await expectLater(
        visibility.hide(lesson('a')),
        throwsA(isA<FileSystemException>()),
      );
      expect(visibility.isHidden(lesson('a')), isFalse);
    },
  );

  test('demo rules are isolated from real courses', () async {
    final demo = CourseVisibility(storage, demo: true);
    await demo.hide(lesson('a'));
    final real = CourseVisibility(storage);
    await real.load();
    expect(real.rules, isEmpty);
  });

  test(
    'calendar filters reset safely and raw records survive hide, refresh and restore',
    () async {
      final app = AppController(
        storage,
        AppSettings(downloadDirectory: '${root.path}/downloads'),
        demo: true,
      );
      await app.initialize();
      final course = app.courses.first;
      final total = app.courses.length;
      final sameCourse = app.courses
          .where(
            (c) => c.subject == course.subject && c.teacher == course.teacher,
          )
          .length;
      app.filter(subject: course.subject);
      await app.hideCourse(course);
      expect(app.courses, hasLength(total));
      expect(app.visibleCourses, hasLength(total - sameCourse));
      expect(app.subject, isEmpty);
      app.setShowHiddenCourses(true);
      expect(app.visibleCourses, hasLength(total));
      app.setShowHiddenCourses(false);
      await app.refresh();
      expect(app.visibleCourses, hasLength(total - sameCourse));
      await app.restoreAllCourses();
      expect(app.visibleCourses, hasLength(total));
      await app.shutdown();
      app.dispose();
    },
  );
}

class _FailingStorage extends AppStorage {
  _FailingStorage(super.root);
  @override
  Future<void> writeJson(String filename, dynamic data) async =>
      throw const FileSystemException('模拟磁盘无法写入');
}
