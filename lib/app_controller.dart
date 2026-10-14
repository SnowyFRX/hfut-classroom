import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'models/course.dart';
import 'models/academic_course.dart';
import 'models/settings.dart';
import 'models/live_playback.dart';
import 'services/hfut_api.dart';
import 'services/job_queue.dart';
import 'services/playback.dart';
import 'services/qr_notifier.dart';
import 'services/storage.dart';

class AppController extends ChangeNotifier {
  final AppStorage storage;
  AppSettings settings;
  final HfutApi api;
  late final PlaybackController playback;
  late final JobQueue jobs;
  late final QrNotifier qr;
  bool demo;
  List<Course> courses = [];
  List<AcademicCourse> catalog = [];
  bool connected = false;
  bool busy = false;
  bool ready = false;
  bool _closed = false;
  int _generation = 0;
  String username = '';
  String message = '';
  String error = '';
  int page = 0;
  DateTime calendarDate = DateTime.now();
  String query = '';
  String subject = '';
  String organization = '';
  int? status;
  LoginChallenge? challenge;
  final Map<String, CourseDetail> _details = {};
  final Map<String, Future<CourseDetail>> _pendingDetails = {};
  AppController(this.storage, this.settings, {this.demo = false, HfutApi? api})
    : api = api ?? HfutApi(settings) {
    playback = PlaybackController(
      this.api,
      liveStrategy: settings.liveStrategy,
      liveTransport: settings.liveTransport,
    );
    jobs = JobQueue(storage, this.api, settings);
    qr = QrNotifier(storage, playback, settings, (text) {
      message = text;
      _notify();
    });
    playback.addListener(_notify);
    jobs.addListener(_notify);
  }
  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> initialize() async {
    await jobs.load();
    if (demo) {
      courses = demoCourses();
      ready = true;
      message = '演示模式 · 不连接学校服务';
      _notify();
      return;
    }
    username = await storage.secret('username');
    final cache = await storage.readJson('courses.json');
    courses = jsonList(cache).map(Course.fromJson).toList();
    catalog = jsonList(
      await storage.readJson('catalog.json'),
    ).map(AcademicCourse.new).toList();
    final token = await storage.secret('session_token');
    if (token.isNotEmpty) {
      try {
        await api.restoreToken(token);
        connected = true;
        await refresh();
      } catch (_) {
        await storage.setSecret('session_token', '');
        message = '已加载课程缓存，请登录后刷新。';
      }
    }
    ready = true;
    qr.restart();
    _notify();
  }

  List<Course> get filteredCourses => courses
      .where(
        (c) =>
            (query.isEmpty ||
                '${c.name} ${c.classroom} ${c.organization}'
                    .toLowerCase()
                    .contains(query.toLowerCase())) &&
            (subject.isEmpty || c.subject == subject) &&
            (organization.isEmpty || c.organization == organization) &&
            (status == null || c.status == status),
      )
      .toList();
  List<String> get subjects =>
      courses.map((c) => c.subject).toSet().toList()..sort();
  List<String> get organizations =>
      courses
          .map((c) => c.organization)
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
  void navigate(int value) {
    page = value;
    _notify();
  }

  void leaveDemo() {
    if (!demo) return;
    demo = false;
    courses = [];
    catalog = [];
    subject = '';
    organization = '';
    query = '';
    status = null;
    message = '请连接学校账号';
    _notify();
  }

  void selectDate(DateTime date) {
    calendarDate = date;
    _notify();
  }

  void filter({
    String? query,
    String? subject,
    String? organization,
    int? status,
    bool clearStatus = false,
  }) {
    if (query != null) this.query = query;
    if (subject != null) this.subject = subject;
    if (organization != null) this.organization = organization;
    if (status != null || clearStatus) this.status = status;
    _notify();
  }

  Future<void> prepareLogin() async {
    if (demo) return;
    challenge = await api.prepareLogin();
    connected = false;
    _notify();
  }

  Future<void> authenticate(
    String account,
    String password,
    String captcha,
    bool remember,
  ) async {
    if (busy) return;
    busy = true;
    error = '';
    _notify();
    try {
      await api.login(
        account,
        password,
        captcha: captcha,
        onStage: (stage) {
          message = stage;
          _notify();
        },
      );
      connected = true;
      username = account;
      challenge = null;
      await storage.setSecret('username', account);
      await storage.setSecret('password', remember ? password : '');
      await storage.setSecret('session_token', api.sessionToken);
      courses = [];
      _details.clear();
      message = '登录成功';
    } catch (e) {
      error = e.toString();
      rethrow;
    } finally {
      busy = false;
      _notify();
    }
    await refresh();
  }

  Future<void> tokenLogin(String token) async {
    await api.loginWithToken(token);
    connected = true;
    await storage.setSecret('session_token', api.sessionToken);
    await refresh();
    _notify();
  }

  Future<void> refresh() async {
    if (demo) {
      courses = demoCourses();
      message = '演示课程已刷新';
      _notify();
      return;
    }
    if (!connected || busy) return;
    final generation = _generation;
    busy = true;
    error = '';
    message = '正在读取课程';
    _notify();
    try {
      final data = await api.courses(
        onProgress: (count, total) {
          message = '课程加载 $count / $total';
          _notify();
        },
      );
      if (generation != _generation) return;
      final recordings = <Course>[];
      try {
        catalog = await api.academicCourses();
        for (var offset = 0; offset < catalog.length; offset += 3) {
          if (generation != _generation) return;
          final batch = catalog.skip(offset).take(3).toList();
          message = '正在同步教务课录像 ${offset + 1} / ${catalog.length}';
          _notify();
          final values = await Future.wait(batch.map(api.academicRecordings));
          for (final value in values) {
            recordings.addAll(value);
          }
        }
        await storage.writeJson(
          'catalog.json',
          catalog.map((c) => c.toJson()).toList(),
        );
      } catch (e) {
        error = '直播已读取，教务课录像同步失败：$e';
      }
      if (generation != _generation) return;
      courses = mergeCourseRecords(data, recordings);
      if (subject.isNotEmpty && !subjects.contains(subject)) subject = '';
      _details.clear();
      await storage.writeJson(
        'courses.json',
        courses.map((c) => c.toJson()).toList(),
      );
      message = '已同步 ${courses.length} 条课程记录';
    } catch (e) {
      if (generation == _generation) {
        error = e.toString();
        message = '同步失败，保留已加载课程';
        if (e is ApiException && e.needsLogin) connected = false;
      }
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<CourseDetail> detail(
    Course course, {
    String? accessCode,
    bool refresh = false,
  }) async {
    if (demo) {
      return CourseDetail(
        course: course,
        streams: const [],
        recordings: const [],
        raw: course.raw,
      );
    }
    if (!connected) throw const ApiException('请先登录学校账号。', needsLogin: true);
    if (!refresh && accessCode == null && _details.containsKey(course.id)) {
      return _details[course.id]!;
    }
    if (accessCode == null && _pendingDetails.containsKey(course.id)) {
      return _pendingDetails[course.id]!;
    }
    final generation = _generation;
    final pending = api.detail(course, accessCode: accessCode);
    _pendingDetails[course.id] = pending;
    try {
      final value = await pending;
      if (generation == _generation) _details[course.id] = value;
      return value;
    } finally {
      _pendingDetails.remove(course.id);
    }
  }

  Future<void> play(Course course, List<MediaSource> sources) async {
    await playback.play(course, sources);
    navigate(1);
  }

  Future<void> saveSettings(
    AppSettings updated, {
    String? asrKey,
    String? feishuSecret,
  }) async {
    final changedServer =
        settings.effectiveLiveBase != updated.effectiveLiveBase ||
        settings.effectiveCasBase != updated.effectiveCasBase ||
        settings.effectiveService != updated.effectiveService;
    if (changedServer) await logout();
    settings = updated;
    api.settings = updated;
    jobs.settings = updated;
    qr.settings = updated;
    await storage.saveSettings(updated);
    if (asrKey != null) await storage.setSecret('dashscope_key', asrKey);
    if (feishuSecret != null) {
      await storage.setSecret('feishu_secret', feishuSecret);
    }
    qr.restart();
    message = changedServer ? '服务地址已更新，请重新登录' : '设置已保存';
    _notify();
    await playback.updateLivePolicy(
      updated.liveStrategy,
      updated.liveTransport,
    );
  }

  Future<void> setLivePolicy(
    LivePlaybackStrategy strategy,
    LiveTransport transport,
  ) => saveSettings(
    AppSettings.fromJson({
      ...settings.toJson(),
      'liveStrategy': strategy.name,
      'liveTransport': transport.name,
    }),
  );

  Future<void> logout() async {
    _generation++;
    await playback.clear();
    await api.logout();
    connected = false;
    courses = [];
    catalog = [];
    subject = '';
    organization = '';
    query = '';
    status = null;
    _details.clear();
    challenge = null;
    await storage.setSecret('session_token', '');
    await storage.writeJson('courses.json', []);
    await storage.writeJson('catalog.json', []);
    message = '已退出登录';
    _notify();
  }

  Future<(String, String)> legacyCredentials() async {
    if (!Platform.isWindows) return ('', '');
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      r"[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; $v=Get-ItemProperty -LiteralPath 'HKCU:\Software\HFUTLiveTool' -ErrorAction Stop; @{username=$v.Username;password=$v.Password}|ConvertTo-Json -Compress",
    ]);
    if (result.exitCode != 0) throw const ApiException('未找到原版保存的账号。');
    // Imported only after the user clicks the migration action; never logged.
    final value = jsonMap(jsonDecode('${result.stdout}'));
    return ('${value['username'] ?? ''}', '${value['password'] ?? ''}');
  }

  Future<void> shutdown() async {
    if (_closed) return;
    _closed = true;
    qr.close();
    await jobs.shutdown();
    await playback.shutdown();
    api.close();
    playback.removeListener(_notify);
    jobs.removeListener(_notify);
  }

  static List<Course> demoCourses() {
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day);
    return List.generate(24, (i) {
      final day = start.add(Duration(days: i ~/ 3 - 4));
      final hour = [8, 10, 14][i % 3];
      final time = day.add(Duration(hours: hour));
      final subject = ['程序设计基础', '高等数学', '大学物理', '信号与系统'][i % 4];
      return Course({
        'id': 'demo-$i',
        'name': '$subject-教师-翠一教${101 + i % 4}',
        'classroomName': '翠一教${101 + i % 4}',
        'organizationName': '计算机与信息学院',
        'status': day.isBefore(start)
            ? 3
            : day.isAfter(start)
            ? 1
            : 2,
        'startTime': time.toIso8601String(),
        'endTime': time.add(const Duration(minutes: 100)).toIso8601String(),
      });
    });
  }

  static List<Course> mergeCourseRecords(
    List<Course> live,
    List<Course> recordings,
  ) {
    final result = {for (final course in live) course.id: course};
    String key(Course c) =>
        '${c.raw['scheduleId'] ?? ''}:${c.start?.year}:${c.start?.month}:${c.start?.day}';
    final schedules = {
      for (final c in live.where(
        (c) =>
            c.status == 3 &&
            c.start != null &&
            '${c.raw['scheduleId'] ?? ''}'.isNotEmpty,
      ))
        key(c): c,
    };
    for (final recording in recordings) {
      final old = schedules[key(recording)];
      if (old != null) {
        result[old.id] = Course({
          ...old.raw,
          ...recording.raw,
          'id': old.id,
          'name': old.name,
          'startTime': old.raw['startTime'],
          'endTime': old.raw['endTime'] ?? recording.raw['endTime'],
        });
      } else {
        result[recording.id] = recording;
      }
    }
    return result.values.toList()..sort(
      (a, b) =>
          (a.start ?? DateTime(1970)).compareTo(b.start ?? DateTime(1970)),
    );
  }
}
