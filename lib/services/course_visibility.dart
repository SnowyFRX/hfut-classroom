import 'dart:convert';
import '../models/course.dart';
import 'storage.dart';

String _normalized(String value) =>
    value.trim().replaceAll(RegExp(r'\s+'), '').toLowerCase();

// Titles alone are not sufficient: different teachers can teach the same course.
String _courseKey(Course course) => jsonEncode([
  _normalized(course.subject),
  _normalized(course.teacher),
  _normalized(course.organization),
  if (course.teacher.trim().isEmpty) _normalized(course.classroom),
]);

Set<String> _lessonKeys(Course course) => {
  if (course.id.isNotEmpty) 'lesson:${course.id}',
  if ('${course.raw['resourceId'] ?? ''}'.isNotEmpty)
    'resource:${course.raw['resourceId']}',
  if ('${course.raw['scheduleId'] ?? ''}'.isNotEmpty && course.start != null)
    'schedule:${course.raw['scheduleId']}:${course.start!.toIso8601String()}',
  if (course.id.isEmpty && course.start != null)
    'time:${_courseKey(course)}:${course.start!.toIso8601String()}',
};

class HiddenCourseRule {
  final String id;
  final String subject;
  final String teacher;
  final String organization;
  final String classroom;
  final bool singleLesson;
  final String courseKey;
  final Set<String> lessonKeys;
  final DateTime? start;
  const HiddenCourseRule({
    required this.id,
    required this.subject,
    required this.teacher,
    required this.organization,
    required this.classroom,
    required this.singleLesson,
    required this.courseKey,
    required this.lessonKeys,
    this.start,
  });

  factory HiddenCourseRule.forCourse(
    Course course, {
    bool singleLesson = false,
  }) {
    final keys = _lessonKeys(course);
    if (singleLesson && keys.isEmpty) {
      throw StateError('这条课程没有课次编号或时间，请选择隐藏整门课程。');
    }
    final key = _courseKey(course);
    return HiddenCourseRule(
      id: singleLesson ? 'lesson:${keys.first}' : 'course:$key',
      subject: course.subject,
      teacher: course.teacher,
      organization: course.organization,
      classroom: course.classroom,
      singleLesson: singleLesson,
      courseKey: key,
      lessonKeys: keys,
      start: course.start,
    );
  }

  bool matches(Course course) => singleLesson
      ? _lessonKeys(course).any(lessonKeys.contains)
      : _courseKey(course) == courseKey;

  factory HiddenCourseRule.fromJson(Map<String, dynamic> raw) =>
      HiddenCourseRule(
        id: '${raw['id'] ?? ''}',
        subject: '${raw['subject'] ?? ''}',
        teacher: '${raw['teacher'] ?? ''}',
        organization: '${raw['organization'] ?? ''}',
        classroom: '${raw['classroom'] ?? ''}',
        singleLesson: raw['singleLesson'] == true,
        courseKey: '${raw['courseKey'] ?? ''}',
        lessonKeys: (raw['lessonKeys'] as List? ?? [])
            .whereType<String>()
            .toSet(),
        start: courseDate(raw['start']),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'subject': subject,
    'teacher': teacher,
    'organization': organization,
    'classroom': classroom,
    'singleLesson': singleLesson,
    'courseKey': courseKey,
    'lessonKeys': lessonKeys.toList(),
    'start': start?.toIso8601String(),
  };
}

class CourseVisibility {
  final AppStorage storage;
  final String filename;
  List<HiddenCourseRule> _rules = [];
  CourseVisibility(this.storage, {bool demo = false})
    : filename = demo
          ? 'demo-course-visibility.json'
          : 'course-visibility.json';

  List<HiddenCourseRule> get rules => List.unmodifiable(_rules);
  bool isHidden(Course course) => _rules.any((rule) => rule.matches(course));
  Future<List<HiddenCourseRule>> _read() async =>
      jsonList(await storage.readJson(filename))
          .map(HiddenCourseRule.fromJson)
          .where((rule) => rule.id.isNotEmpty && rule.courseKey.isNotEmpty)
          .toList();
  Future<void> load() async => _rules = await _read();

  // Read/modify/write under one lock so independent windows preserve each other.
  Future<void> _change(void Function(List<HiddenCourseRule>) change) =>
      storage.exclusive('visibility:$filename', () async {
        final updated = await _read();
        change(updated);
        await storage.writeJson(
          filename,
          updated.map((r) => r.toJson()).toList(),
        );
        _rules = updated;
      });

  Future<void> hide(Course course, {bool singleLesson = false}) {
    final rule = HiddenCourseRule.forCourse(course, singleLesson: singleLesson);
    return _change((rules) {
      if (!rules.any((r) => r.id == rule.id)) rules.add(rule);
    });
  }

  Future<void> restoreRule(String id) =>
      _change((rules) => rules.removeWhere((r) => r.id == id));
  Future<void> restoreCourse(Course course) =>
      _change((rules) => rules.removeWhere((r) => r.matches(course)));
  Future<void> restoreAll() => _change((rules) => rules.clear());
}
