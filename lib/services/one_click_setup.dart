import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../app_controller.dart';
import '../classroom_core/auto_sign_engine.dart';
import '../classroom_core/chaoxing_location.dart';
import '../models/course.dart';
import 'live_schedule.dart';
import 'mobile_services.dart';
import 'relay_push.dart';

/// 一键配置的执行端
enum SetupTarget { local, remote }

/// 合工大校区位置预设（BD-09 坐标，与学习通位置签到一致；为校区中心近似值）
class CampusPreset {
  final String id;
  final String name;
  final GeoPoint point;

  const CampusPreset(this.id, this.name, this.point);
}

const hfutCampusPresets = <CampusPreset>[
  CampusPreset(
    'feicuihu',
    '翡翠湖校区',
    GeoPoint(address: '合肥工业大学翡翠湖校区', lat: 31.771234, lng: 117.201234),
  ),
  CampusPreset(
    'tunxilu',
    '屯溪路校区',
    GeoPoint(address: '合肥工业大学屯溪路校区', lat: 31.849500, lng: 117.304800),
  ),
  CampusPreset(
    'xuancheng',
    '宣城校区',
    GeoPoint(address: '合肥工业大学宣城校区', lat: 30.925600, lng: 118.722000),
  ),
];

/// 学校课表时间均为北京时间（UTC+8），与设备时区无关
const campusUtcOffset = Duration(hours: 8);

/// 当前的北京时间墙钟（不带时区的本地 DateTime，可直接与课表时间比较）
DateTime campusNow() {
  final t = DateTime.now().toUtc().add(campusUtcOffset);
  return DateTime(
    t.year,
    t.month,
    t.day,
    t.hour,
    t.minute,
    t.second,
    t.millisecond,
  );
}

/// 把课表墙钟时间（北京时间）换算为 UTC，避免设备时区不是 UTC+8 时预约错位
DateTime campusToUtc(DateTime wall) => wall.isUtc
    ? wall
    : DateTime.utc(
        wall.year,
        wall.month,
        wall.day,
        wall.hour,
        wall.minute,
        wall.second,
        wall.millisecond,
      ).subtract(campusUtcOffset);

/// 一次「上课扫直播 PPT 二维码」预约计划
class ScanBookingPlan {
  final Course course;
  final DateTime at;
  final DateTime until;

  const ScanBookingPlan(this.course, this.at, this.until);
}

/// 从课表中挑出未来 [horizonDays] 天内未结束的直播课，按开课时间排序。
/// 已开课但未结束的课次会立即开始（at = now）。
List<ScanBookingPlan> planScanBookings(
  Iterable<Course> courses, {
  required DateTime now,
  int horizonDays = 3,
  int leadMinutes = 1,
}) {
  final horizon = now.add(Duration(days: horizonDays.clamp(1, 7)));
  final seen = <String>{};
  final result = <ScanBookingPlan>[];
  for (final course in courses) {
    final start = course.start;
    if (start == null ||
        course.id.isEmpty ||
        course.status == 3 ||
        course.raw['_recordingResource'] == true ||
        !seen.add(course.id)) {
      continue;
    }
    final end = course.end ?? start.add(const Duration(hours: 2));
    if (!end.isAfter(now) || start.isAfter(horizon)) continue;
    var at = start.subtract(Duration(minutes: leadMinutes.clamp(0, 30)));
    if (at.isBefore(now)) at = now;
    result.add(ScanBookingPlan(course, at, end));
  }
  result.sort((a, b) => a.at.compareTo(b.at));
  return result;
}

class OneClickSetupOptions {
  final SetupTarget target;
  final bool autoSign;
  final bool scanBooking;
  final bool pushKeepAlive;

  /// 为 null 时保留现有全局主地点
  final CampusPreset? campus;
  final int horizonDays;
  final int leadMinutes;

  /// 为空时保留现有 Webhook
  final String webhookUrl;

  const OneClickSetupOptions({
    required this.target,
    this.autoSign = true,
    this.scanBooking = true,
    this.pushKeepAlive = true,
    this.campus,
    this.horizonDays = 3,
    this.leadMinutes = 1,
    this.webhookUrl = '',
  });
}

enum SetupStepState { pending, running, done, warning, skipped, failed }

class SetupStep {
  final String id;
  final String title;
  SetupStepState state = SetupStepState.pending;
  String detail = '';

  /// Android 待授予的保活权限：notification / battery
  List<String> permissionTargets = const [];

  SetupStep(this.id, this.title);
}

/// 一键配置执行器：按清单顺序执行并实时回报每一步状态，单步失败不中断后续步骤。
class OneClickSetupRun extends ChangeNotifier {
  final AppController app;
  final OneClickSetupOptions options;
  final DateTime Function() clock;
  late final List<SetupStep> steps;
  bool running = false;
  bool finished = false;

  OneClickSetupRun(this.app, this.options, {DateTime Function()? clock})
    : clock = clock ?? campusNow {
    final remote = options.target == SetupTarget.remote;
    steps = [
      SetupStep('target', remote ? '切换到中继端并停用本机引擎' : '切换到本机并停用中继端引擎'),
      if (options.autoSign) ...[
        SetupStep(
          'accounts',
          remote ? '同步已登录账号与双槽 Cookie 到中继' : '同步已登录账号与双槽 Cookie',
        ),
        SetupStep('engine', '开启全天候自动签到（学习通 + 雨课堂）'),
      ],
      if (options.scanBooking)
        SetupStep('booking', '预约未来 ${options.horizonDays} 天直播 PPT 扫码签到'),
      if (options.pushKeepAlive) ...[
        SetupStep('push', remote ? '开启中继签到 / 开课推送' : '配置签到提醒推送'),
        SetupStep('keepalive', '检查后台保活'),
      ],
      if (options.autoSign) SetupStep('verify', '立即巡检一次签到活动'),
    ];
  }

  bool get remote => options.target == SetupTarget.remote;

  int get problemCount => steps
      .where(
        (s) =>
            s.state == SetupStepState.failed ||
            s.state == SetupStepState.warning,
      )
      .length;

  Future<void> run() async {
    if (running) return;
    running = true;
    finished = false;
    for (final step in steps) {
      step
        ..state = SetupStepState.pending
        ..detail = ''
        ..permissionTargets = const [];
    }
    notifyListeners();
    for (final step in steps) {
      step.state = SetupStepState.running;
      notifyListeners();
      try {
        await _execute(step);
        if (step.state == SetupStepState.running) {
          step.state = SetupStepState.done;
        }
      } catch (error) {
        step
          ..state = SetupStepState.failed
          ..detail = _describe(error);
      }
      notifyListeners();
      if (step.id == 'target' &&
          step.state == SetupStepState.failed &&
          remote) {
        for (final rest in steps.skip(1)) {
          rest
            ..state = SetupStepState.skipped
            ..detail = '中继不可用，已跳过';
        }
        break;
      }
    }
    running = false;
    finished = true;
    notifyListeners();
  }

  /// 重新检查 Android 保活权限（用户从系统设置返回后调用）
  Future<void> recheckKeepAlive() async {
    final step = steps.where((s) => s.id == 'keepalive').firstOrNull;
    if (step == null) return;
    await _keepAlive(step);
    notifyListeners();
  }

  Future<void> _execute(SetupStep step) => switch (step.id) {
    'target' => _target(step),
    'accounts' => _accounts(step),
    'engine' => _engine(step),
    'booking' => _booking(step),
    'push' => _push(step),
    'keepalive' => _keepAlive(step),
    'verify' => _verify(step),
    _ => Future.value(),
  };

  Future<void> _target(SetupStep step) async {
    if (remote) {
      if (!app.relayReady) throw StateError('尚未连接中继，请先在设置中配对中继主机。');
      await app.setAutoSignLocal(false);
      var removed = 0;
      if (options.scanBooking) {
        for (final entry in app.liveSchedule.entries.where((e) => e.scan)) {
          await app.liveSchedule.remove(entry.course.id);
          removed++;
        }
      }
      step.detail = [
        '自动签到由中继主机 24h 托管，本机引擎已停止',
        if (removed > 0) '已移除 $removed 个本机扫码预约',
      ].join('；');
      return;
    }
    final relay = app.relayReady;
    await app.setAutoSignLocal(relay);
    var cancelled = 0;
    if (relay && options.scanBooking) {
      for (final job in await _remoteJobs()) {
        if (job['kind'] == 'auto_scan' && job['state'] == 'queued') {
          await app.api.relayRequest('/v1/jobs/${job['id']}', method: 'DELETE');
          cancelled++;
        }
      }
    }
    step.detail = [
      relay ? '自动签到改由本机运行，中继端引擎已停用' : '自动签到由本机运行',
      if (cancelled > 0) '已取消 $cancelled 个中继扫码预约',
    ].join('；');
  }

  Future<void> _accounts(SetupStep step) async {
    final snapshots = await app.collectClientHelperAccounts();
    await app.syncClientAccountsToLocalHelperStore();
    if (snapshots.isEmpty) {
      step
        ..state = SetupStepState.warning
        ..detail = '未发现已登录的学习通 / 雨课堂账号，请先在「账号」页登录后重新运行';
      return;
    }
    final appSlots = snapshots.where((s) => s.appCookies.isNotEmpty).length;
    if (remote) {
      final count = await app.syncClientAccountsToRelay();
      step.detail = '已同步 $count 个账号到中继（含 $appSlots 个雨课堂 App 槽）';
    } else {
      step.detail = '已同步 ${snapshots.length} 个账号（含 $appSlots 个雨课堂 App 槽）';
    }
  }

  Future<void> _engine(SetupStep step) async {
    final status = await app.fetchAutoSignStatus();
    var cfg = AutoSignConfig.fromJson(status['config']).copyWith(
      enabled: true,
      chaoxingEnabled: true,
      rainEnabled: true,
      rainSignMode: 'both',
    );
    final campus = options.campus;
    if (campus != null) cfg = cfg.copyWith(primaryLocation: campus.point);
    final webhook = options.webhookUrl.trim();
    if (options.pushKeepAlive && webhook.isNotEmpty) {
      cfg = cfg.copyWith(webhookUrl: webhook);
    }
    final payload = await app.saveAutoSignConfig(cfg);
    final saved = AutoSignConfig.fromJson(payload['config']);
    final location = saved.primaryLocation;
    step.detail = [
      payload['running'] == true ? '引擎运行中' : '已启用，引擎启动中',
      '雨课堂 App 免扫优先',
      location == null ? '未设置位置签到地点' : '位置签到：${location.address}',
    ].join(' · ');
    if (location == null) step.state = SetupStepState.warning;
  }

  Future<void> _booking(SetupStep step) async {
    final plans = planScanBookings(
      app.courses,
      now: clock(),
      horizonDays: options.horizonDays,
      leadMinutes: options.leadMinutes,
    );
    if (plans.isEmpty) {
      step
        ..state = SetupStepState.warning
        ..detail = '未来 ${options.horizonDays} 天课表中没有未结束的直播课，请先刷新课程日历';
      return;
    }
    if (remote) return _bookRemote(step, plans);
    var added = 0, kept = 0;
    final existing = {for (final e in app.liveSchedule.entries) e.course.id: e};
    for (final plan in plans) {
      final old = existing[plan.course.id];
      if (old != null && old.scan) {
        kept++;
        continue;
      }
      await app.liveSchedule.add(
        ScheduledLive(plan.course, plan.at, plan.until, const [], true),
      );
      added++;
    }
    step.detail = [
      '新增 $added 节',
      if (kept > 0) '已存在 $kept 节',
      Platform.isAndroid ? '开课时需保持应用在前台打开直播' : '保持应用运行即可自动进直播截帧',
    ].join(' · ');
  }

  Future<void> _bookRemote(SetupStep step, List<ScanBookingPlan> plans) async {
    final jobs = await _remoteJobs();
    final booked = {
      for (final job in jobs)
        if (job['kind'] == 'auto_scan' &&
            (job['state'] == 'queued' || job['state'] == 'running'))
          '${job['courseId']}',
    };
    var slots = max(0, 20 - jobs.where((j) => j['state'] == 'queued').length);
    var added = 0, kept = 0, noPpt = 0, full = 0;
    final random = Random.secure();
    for (final plan in plans) {
      if (booked.contains(plan.course.id)) {
        kept++;
        continue;
      }
      if (slots <= 0) {
        full++;
        continue;
      }
      final detail = await app.detail(plan.course, refresh: true);
      final ppt = detail.streams.where((s) => s.isPpt).firstOrNull;
      if (ppt == null) {
        noPpt++;
        continue;
      }
      final now = clock();
      final startAt = plan.at.isAfter(now) ? plan.at : now;
      final duration = plan.until.difference(startAt).inSeconds + 300;
      final requestId =
          'setup-${List.generate(12, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
      await app.api.relayRequest(
        '/v1/jobs',
        method: 'POST',
        data: {
          'requestId': requestId,
          'kind': 'auto_scan',
          'courseId': plan.course.id,
          'sourceId': ppt.id,
          if (plan.at.isAfter(now))
            'notBefore': campusToUtc(plan.at).toIso8601String(),
          'intervalSec': 10,
          'durationSec': duration.clamp(30, 14400),
          'autoSign': true,
        },
      );
      added++;
      slots--;
    }
    step.detail = [
      '中继新增 $added 节',
      if (kept > 0) '已存在 $kept 节',
      if (noPpt > 0) '$noPpt 节暂无 PPT 通道（开课后可再运行一次）',
      if (full > 0) '$full 节因中继队列已满未预约',
    ].join(' · ');
    if (added == 0 && kept == 0) step.state = SetupStepState.warning;
  }

  Future<void> _push(SetupStep step) async {
    final parts = <String>[];
    var warn = false;
    if (remote) {
      final prefs = app.relayPush.prefs;
      await app.relayPush.updatePrefs(
        prefs.copyWith(
          enabled: true,
          categories: {
            ...prefs.categories,
            RelayPushCategory.qrSign,
            RelayPushCategory.autoSign,
            RelayPushCategory.lessonStart,
            RelayPushCategory.system,
          },
        ),
      );
      if (app.relayPush.lastError case final error?) {
        warn = true;
        parts.add('中继推送偏好同步失败：$error');
      } else {
        parts.add('已开启签到 / 扫码 / 开课 / 系统推送');
      }
    } else {
      parts.add('签到结果与需人工处理时发送系统通知');
    }
    final webhook = options.webhookUrl.trim();
    if (webhook.isNotEmpty) {
      final result = await app.testAutoSignWebhook(webhook);
      if (result.ok) {
        parts.add('Webhook 测试成功');
      } else {
        warn = true;
        parts.add('Webhook 测试失败：${result.detail}');
      }
    }
    step.detail = parts.join(' · ');
    if (warn) step.state = SetupStepState.warning;
  }

  Future<void> _keepAlive(SetupStep step) async {
    if (!Platform.isAndroid) {
      step
        ..state = SetupStepState.done
        ..detail = remote ? '由中继主机托管，本机无需常驻' : '请保持本应用运行（可最小化）';
      return;
    }
    final status = await MobileServices.getPermissionStatus();
    final missing = [
      if (!status.notificationGranted) 'notification',
      if (!status.ignoringBatteryOptimizations) 'battery',
    ];
    step.permissionTargets = missing;
    if (missing.isEmpty) {
      step
        ..state = SetupStepState.done
        ..detail = '通知权限与电池优化白名单均已就绪';
      return;
    }
    step
      ..state = remote && !missing.contains('notification')
          ? SetupStepState.done
          : SetupStepState.warning
      ..detail = [
        if (missing.contains('notification')) '未授予通知权限',
        if (missing.contains('battery'))
          remote ? '未加入电池白名单（仅影响推送及时性）' : '未加入电池优化白名单，后台可能被系统杀掉',
      ].join('；');
  }

  Future<void> _verify(SetupStep step) async {
    final result = await app.triggerAutoSignNow();
    step.detail = describeTriggerSummary(result['summary']);
  }

  @visibleForTesting
  static String describeTriggerSummary(Object? summary) {
    if (summary is! Map || summary.isEmpty) return '巡检完成';
    final parts = <String>[];
    for (final (key, label) in const [('cx', '学习通'), ('rain', '雨课堂')]) {
      final item = summary[key];
      if (item is! Map) continue;
      if (item['skipped'] == true) {
        parts.add('$label 正在后台巡检');
      } else {
        parts.add(
          '$label 扫描 ${item['scanned'] ?? 0} 项、处理 ${item['handled'] ?? 0} 个签到',
        );
      }
    }
    return parts.isEmpty ? '巡检完成' : '巡检完成：${parts.join('；')}';
  }

  Future<List<Map<String, dynamic>>> _remoteJobs() async {
    final result = await app.api.relayRequest('/v1/jobs');
    final list = result['list'];
    return list is List
        ? list.whereType<Map>().map(Map<String, dynamic>.from).toList()
        : const [];
  }

  static String _describe(Object error) => switch (error) {
    StateError() => error.message,
    _ => '$error'.replaceFirst('Exception: ', ''),
  };
}
