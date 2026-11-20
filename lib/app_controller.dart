import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'models/course.dart';
import 'models/appearance.dart';
import 'models/academic_course.dart';
import 'models/settings.dart';
import 'models/live_playback.dart';
import 'services/hfut_api.dart';
import 'services/live_schedule.dart';
import 'services/job_queue.dart';
import 'services/playback.dart';
import 'services/qr_notifier.dart';
import 'services/storage.dart';
import 'services/course_visibility.dart';

class AppController extends ChangeNotifier {
  final AppStorage storage;
  AppSettings settings;
  final appearanceChanges = ValueNotifier<AppearanceSettings>(
    const AppearanceSettings(),
  );
  AppearanceSettings get appearance => appearanceChanges.value;
  set appearance(AppearanceSettings value) => appearanceChanges.value = value;
  final HfutApi api;
  late final PlaybackController playback;
  late final JobQueue jobs;
  late final QrNotifier qr;
  late final PptScanner pptScanner;
  late final LiveSchedule liveSchedule;
  bool _scheduledScan = false;
  DateTime? _lastCodeNotice;
  int _playRequest = 0;
  late CourseVisibility courseVisibility;
  bool showHiddenCourses = false;
  bool demo;
  List<Course> courses = [];
  List<AcademicCourse> catalog = [];
  bool connected = false;
  bool busy = false;
  bool ready = false;
  bool restoringSession = false;
  bool automaticLogin = true;
  bool _closed = false;
  Future<void>? _shutdown;
  Future<void>? _restoring;
  int _generation = 0;
  String username = '';
  String message = '';
  String error = '';
  int page = 0;
  DateTime calendarDate = DateTime.now();
  String query = '';
  String subject = '';
  String libraryQuery = '';
  String librarySubject = '';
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
      liveTransport: settings.effectiveLiveTransport,
    );
    jobs = JobQueue(storage, this.api, settings);
    courseVisibility = CourseVisibility(storage, demo: demo);
    qr = QrNotifier(storage, playback, settings, (text) {
      message = text;
      _notify();
    });
    pptScanner = PptScanner(playback)..addListener(_onPptScan);
    liveSchedule = LiveSchedule(storage, onStart: _startScheduledLive)
      ..addListener(_onScheduleChanged);
    playback.addListener(_onPlaybackChanged);
    jobs.addListener(_onJobsChanged);
  }
  void _onPlaybackChanged() {
    if (page == 1) _notify();
  }

  void _onScheduleChanged() {
    if (_scheduledScan && liveSchedule.active == null) {
      _scheduledScan = false;
      pptScanner.setBackground(false);
    }
    _notify();
  }

  void _onPptScan() {
    if (!pptScanner.background || pptScanner.code == null) return;
    final now = DateTime.now();
    if (_lastCodeNotice case final last?
        when now.difference(last) < const Duration(seconds: 30)) {
      return;
    }
    _lastCodeNotice = now;
    message = '后台识别到 PPT 二维码，可在课堂助手查看';
    _notify();
  }

  void _onJobsChanged() {
    if (page == 3 ||
        (jobs.persistenceError.isNotEmpty && jobs.persistenceError != error)) {
      _notify();
    }
  }

  void _notify() {
    if (!_closed) {
      if (jobs.persistenceError.isNotEmpty) error = jobs.persistenceError;
      notifyListeners();
    }
  }

  Future<void> initialize() async {
    appearance = AppearanceSettings.fromJson(
      await storage.readJson('appearance.json'),
    );
    await courseVisibility.load();
    await jobs.load();
    await liveSchedule.load();
    if (_closed) return;
    if (demo) {
      courses = demoCourses();
      ready = true;
      message = '演示模式 · 不连接学校服务';
      _notify();
      return;
    }
    username = await storage.secret('username');
    automaticLogin = await storage.secret('auto_login') != 'disabled';
    final cache = await storage.readJson('courses.json');
    courses = jsonList(cache).map(Course.fromJson).toList();
    catalog = jsonList(
      await storage.readJson('catalog.json'),
    ).map(AcademicCourse.new).toList();
    if (_closed) return;
    ready = true;
    qr.restart();
    _notify();
    await restoreSession();
    if (connected && !_closed) await refresh();
    unawaited(liveSchedule.check());
  }

  Future<void> restoreSession() {
    final pending = _restoring;
    if (pending != null) return pending;
    final operation = _restoreSession();
    _restoring = operation;
    return operation.whenComplete(() {
      if (identical(_restoring, operation)) _restoring = null;
    });
  }

  Future<void> _restoreSession() async {
    if (_closed || demo || connected) return;
    final generation = _generation;
    restoringSession = true;
    message = '正在恢复登录';
    _notify();
    try {
      if (settings.usingRelay) {
        final token = await storage.secret('relay_token');
        if (token.isEmpty) {
          message = '请扫码连接 Linux 中继。';
          return;
        }
        try {
          await api.restoreToken(token);
          if (_closed || generation != _generation) return;
          connected = true;
          username = 'Linux 中继';
          message = '已连接 Linux 中继';
        } on ApiException catch (error) {
          if (!error.needsLogin) rethrow;
          if (_closed || generation != _generation) return;
          await storage.setSecret('relay_token', '');
          message = '中继配对已失效，请重新扫码。';
        }
        return;
      }
      automaticLogin = await storage.secret('auto_login') != 'disabled';
      if (!automaticLogin) {
        message = '已退出登录，请连接账号。';
        return;
      }
      final token = await storage.secret('session_token');
      if (_closed || generation != _generation) return;
      if (token.isNotEmpty) {
        try {
          await api.restoreToken(token);
          if (_closed || generation != _generation) return;
          connected = true;
          message = '已自动恢复登录';
          return;
        } on ApiException catch (e) {
          if (!e.needsLogin) rethrow;
          // Some sessions need the business login endpoint to renew cookies/token.
          try {
            await api.loginWithToken(token);
            if (_closed || generation != _generation) return;
            await storage.setSecret('session_token', api.sessionToken);
            connected = true;
            message = '已自动续接登录';
            return;
          } on ApiException catch (renewal) {
            if (!renewal.needsLogin) rethrow;
            if (_closed || generation != _generation) return;
            await storage.setSecret('session_token', '');
          }
        }
      }
      username = await storage.secret('username');
      final password = await storage.secret('password');
      if (_closed || generation != _generation) return;
      if (username.isEmpty || password.isEmpty) {
        message = token.isEmpty ? '登录后同步课程；有效会话会在下次启动自动恢复。' : '登录已过期，请重新连接账号。';
        return;
      }
      final next = await api.prepareLogin();
      if (_closed || generation != _generation) return;
      challenge = next;
      if (next.needsSms) {
        message = '学校要求短信认证，请连接账号完成认证。';
        return;
      }
      try {
        await api.login(username, password);
      } on ApiException catch (e) {
        if (_closed || generation != _generation) return;
        if (e.needsCaptcha) {
          message = '服务器要求填写验证码，请连接账号补填，账号密码已保留。';
        } else {
          message = '自动登录未完成，请连接账号重试。';
          error = e.message;
        }
        return;
      }
      if (_closed || generation != _generation) return;
      await storage.setSecret('session_token', api.sessionToken);
      connected = true;
      challenge = null;
      message = '已使用保存的账号自动登录';
    } catch (e) {
      if (_closed || generation != _generation) return;
      // A campus/VPN outage must never delete an otherwise valid credential.
      error = '$e';
      message = '暂时无法恢复登录，已保留会话和课程；网络恢复后点击刷新重试。';
    } finally {
      restoringSession = false;
      _notify();
    }
  }

  List<Course> get visibleCourses => courses
      .where((c) => showHiddenCourses || !courseVisibility.isHidden(c))
      .toList();
  int get hiddenCourseCount => courses.where(courseVisibility.isHidden).length;

  void setShowHiddenCourses(bool value) {
    showHiddenCourses = value;
    _visibilityChanged();
  }

  void _visibilityChanged() {
    if (subject.isNotEmpty && !subjects.contains(subject)) subject = '';
    if (librarySubject.isNotEmpty && !subjects.contains(librarySubject)) {
      librarySubject = '';
    }
    if (organization.isNotEmpty && !organizations.contains(organization)) {
      organization = '';
    }
    _notify();
  }

  Future<void> hideCourse(Course course, {bool singleLesson = false}) async {
    await courseVisibility.hide(course, singleLesson: singleLesson);
    _visibilityChanged();
  }

  Future<void> restoreCourse(Course course) async {
    await courseVisibility.restoreCourse(course);
    _visibilityChanged();
  }

  Future<void> restoreHiddenRule(String id) async {
    await courseVisibility.restoreRule(id);
    _visibilityChanged();
  }

  Future<void> restoreAllCourses() async {
    await courseVisibility.restoreAll();
    _visibilityChanged();
  }

  List<Course> get filteredCourses => visibleCourses
      .where(
        (c) =>
            (query.isEmpty ||
                '${c.name} ${c.teacher} ${c.classroom} ${c.organization}'
                    .toLowerCase()
                    .contains(query.toLowerCase())) &&
            (subject.isEmpty || c.subject == subject) &&
            (organization.isEmpty || c.organization == organization) &&
            (status == null || c.status == status),
      )
      .toList();
  List<String> get subjects =>
      visibleCourses.map((c) => c.subject).toSet().toList()..sort();
  List<String> get organizations =>
      visibleCourses
          .map((c) => c.organization)
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
  void navigate(int value) {
    page = value;
    _notify();
  }

  // Dragging a slider updates the actual scene without writing a file per frame.
  void previewAppearance(AppearanceSettings value) {
    appearance = value;
  }

  Future<void> setAppearance(AppearanceSettings value) async {
    final previous = appearance;
    appearance = value;
    _notify();
    try {
      await storage.writeJson('appearance.json', value.toJson());
    } catch (_) {
      if (identical(appearance, value)) {
        appearance = previous;
        _notify();
      }
      rethrow;
    }
  }

  Future<void> setAutomaticLogin(bool value) async {
    await storage.setSecret('auto_login', value ? 'enabled' : 'disabled');
    automaticLogin = value;
    _notify();
  }

  void filterLibrary({String? query, String? subject}) {
    if (query != null) libraryQuery = query;
    if (subject != null) librarySubject = subject;
    _notify();
  }

  void clearFilters() {
    query = '';
    subject = '';
    organization = '';
    status = null;
    _notify();
  }

  void dismissError() {
    error = '';
    _notify();
  }

  void leaveDemo() {
    if (!demo) return;
    demo = false;
    courseVisibility = CourseVisibility(storage);
    showHiddenCourses = false;
    courses = [];
    catalog = [];
    subject = '';
    organization = '';
    query = '';
    libraryQuery = '';
    librarySubject = '';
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
    await courseVisibility.load();
    challenge = await api.prepareLogin();
    connected = false;
    _notify();
  }

  Future<void> authenticate(
    String account,
    String password,
    String captcha,
    bool remember, {
    bool automaticLogin = true,
  }) async {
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
      await setAutomaticLogin(automaticLogin);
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
    await setAutomaticLogin(true);
    await refresh();
    _notify();
  }

  Future<void> connectRelay(String token, String origin) async {
    final generation = _generation;
    if (!settings.usingRelay || settings.relayBase != origin || _closed) return;
    await api.restoreToken(token);
    if (_closed || generation != _generation) return;
    await storage.setSecret('relay_token', token);
    connected = true;
    username = 'Linux 中继';
    message = 'Linux 中继配对成功';
    _notify();
    await refresh();
  }

  Future<void> refresh() async {
    if (_closed) return;
    await courseVisibility.load();
    if (demo) {
      courses = demoCourses();
      message = '演示课程已刷新';
      _notify();
      return;
    }
    if (busy) return;
    if (!connected) await restoreSession();
    if (!connected || _closed) return;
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
      if (librarySubject.isNotEmpty && !subjects.contains(librarySubject)) {
        librarySubject = '';
      }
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
    _playRequest++;
    if (_scheduledScan) {
      _scheduledScan = false;
      pptScanner.setBackground(false);
    }
    navigate(1);
    await playback.play(course, sources);
  }

  Future<bool> _startScheduledLive(ScheduledLive entry) async {
    if (_closed ||
        demo ||
        !connected ||
        (Platform.isAndroid && !WidgetsBinding.instance.framesEnabled)) {
      return false;
    }
    final request = _playRequest;
    bool busy() =>
        playback.tiles.any((tile) => playback.course?.id != entry.course.id);
    if (busy() || playback.replay.peers.isNotEmpty) return false;
    if (!playback.tiles.any((tile) => tile.source.live)) {
      final course =
          courses.where((c) => c.id == entry.course.id).firstOrNull ??
          entry.course;
      if (course.status == 3) return false;
      final detail = await this.detail(course, refresh: true);
      if (_closed ||
          !connected ||
          !liveSchedule.contains(entry) ||
          _playRequest != request ||
          busy() ||
          playback.replay.peers.isNotEmpty) {
        return false;
      }
      final available = detail.streams;
      if (available.isEmpty) return false;
      final selected = available
          .where((s) => entry.sourceIds.contains(s.id))
          .toList();
      final useDefaults = selected.isEmpty;
      final ppt = available.where((s) => s.isPpt).firstOrNull;
      final teacher = available
          .where(
            (s) =>
                !s.isPpt &&
                RegExp(
                  r'教师|老师|teacher|pgm',
                  caseSensitive: false,
                ).hasMatch(s.name),
          )
          .firstOrNull;
      if (entry.scan && ppt != null && !selected.contains(ppt)) {
        selected.insert(0, ppt);
      }
      if (useDefaults) {
        if (ppt != null && !selected.contains(ppt)) selected.add(ppt);
        if (teacher != null) selected.add(teacher);
        if (selected.isEmpty) selected.add(available.first);
      }
      await play(course, selected);
    }
    if (_closed ||
        !connected ||
        !liveSchedule.contains(entry) ||
        playback.course?.id != entry.course.id ||
        !playback.tiles.any((tile) => tile.source.live)) {
      return false;
    }
    if (entry.scan && !pptScanner.background) {
      _scheduledScan = true;
      pptScanner.setBackground(true);
    }
    return true;
  }

  void setBackgroundScan(bool value) {
    _scheduledScan = false;
    pptScanner.setBackground(value);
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
      updated.effectiveLiveTransport,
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
    _playRequest++;
    connected = false;
    setBackgroundScan(false);
    await liveSchedule.clear();
    if (settings.usingRelay) {
      if (api.authenticated) {
        try {
          await api.relayRequest('/v1/device', method: 'DELETE');
        } catch (_) {
          // The local credential can still be cleared while the relay is offline.
        }
      }
      await storage.setSecret('relay_token', '');
    } else {
      await setAutomaticLogin(false);
      await storage.setSecret('session_token', '');
    }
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

  Future<void> shutdown() => _shutdown ??= _stop();
  @override
  void dispose() {
    appearanceChanges.dispose();
    super.dispose();
  }

  Future<void> _stop() async {
    _closed = true;
    _generation++;
    qr.close();
    pptScanner.removeListener(_onPptScan);
    pptScanner.close();
    liveSchedule.close();
    playback.removeListener(_onPlaybackChanged);
    jobs.removeListener(_onJobsChanged);
    api.close();
    await Future.wait([jobs.shutdown(), playback.shutdown()]);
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
