import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../classroom_core/auto_sign_engine.dart';
import '../classroom_core/chaoxing_location.dart';
import '../classroom_core/webhook_notifier.dart';
import '../services/mobile_services.dart';
import '../services/one_click_setup.dart';
import 'common.dart';

/// 课程助手「一键配置」向导：选择运行端与配置项后，按清单逐项执行并实时反馈。
Future<void> showOneClickSetup(BuildContext context, AppController app) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => OneClickSetupDialog(app: app),
    );

class OneClickSetupDialog extends StatefulWidget {
  final AppController app;
  const OneClickSetupDialog({super.key, required this.app});

  @override
  State<OneClickSetupDialog> createState() => _OneClickSetupDialogState();
}

class _OneClickSetupDialogState extends State<OneClickSetupDialog>
    with WidgetsBindingObserver {
  final _webhook = TextEditingController();
  late SetupTarget _target = widget.app.relayReady
      ? SetupTarget.remote
      : SetupTarget.local;
  bool _autoSign = true;
  bool _scanBooking = true;
  bool _pushKeepAlive = true;

  /// null 表示保留现有地点
  CampusPreset? _campus = hfutCampusPresets.first;
  GeoPoint? _currentLocation;
  int _horizonDays = 3;
  int _leadMinutes = 1;
  bool _loadingConfig = true;
  OneClickSetupRun? _run;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadCurrent());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _run?.dispose();
    _webhook.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从系统权限设置返回后自动复查保活状态
    final run = _run;
    if (state == AppLifecycleState.resumed && run != null && run.finished) {
      unawaited(run.recheckKeepAlive());
    }
  }

  Future<void> _loadCurrent() async {
    try {
      final status = await widget.app.fetchAutoSignStatus();
      final cfg = AutoSignConfig.fromJson(status['config']);
      if (!mounted) return;
      setState(() {
        _currentLocation = cfg.primaryLocation;
        if (cfg.primaryLocation != null) _campus = null;
        if (_webhook.text.isEmpty) _webhook.text = cfg.webhookUrl;
      });
    } catch (_) {
      // 读取失败时沿用默认预设
    } finally {
      if (mounted) setState(() => _loadingConfig = false);
    }
  }

  bool get _anySelected => _autoSign || _scanBooking || _pushKeepAlive;

  void _start() {
    final run = OneClickSetupRun(
      widget.app,
      OneClickSetupOptions(
        target: _target,
        autoSign: _autoSign,
        scanBooking: _scanBooking,
        pushKeepAlive: _pushKeepAlive,
        campus: _campus,
        horizonDays: _horizonDays,
        leadMinutes: _leadMinutes,
        webhookUrl: _webhook.text.trim(),
      ),
    );
    setState(() => _run = run);
    unawaited(run.run());
  }

  @override
  Widget build(BuildContext context) {
    final run = _run;
    if (run == null) return _configure(context);
    return ListenableBuilder(
      listenable: run,
      builder: (context, _) => _progress(context, run),
    );
  }

  Widget _configure(BuildContext context) {
    final p = context.palette;
    final relayReady = widget.app.relayReady;
    final muted = TextStyle(fontSize: 12, color: p.mutedText);
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.auto_fix_high_outlined),
          SizedBox(width: 8),
          Text('一键配置上课自动签到'),
        ],
      ),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _SectionLabel('运行端'),
            SegmentedButton<SetupTarget>(
              segments: [
                ButtonSegment(
                  value: SetupTarget.remote,
                  enabled: relayReady,
                  icon: const Icon(Icons.dns_outlined, size: 18),
                  label: const Text('中继端 24h 托管'),
                ),
                const ButtonSegment(
                  value: SetupTarget.local,
                  icon: Icon(Icons.computer_outlined, size: 18),
                  label: Text('本机'),
                ),
              ],
              selected: {_target},
              onSelectionChanged: (v) => setState(() => _target = v.first),
            ),
            const SizedBox(height: 6),
            Text(
              relayReady
                  ? '两端互斥：选择后会自动停用另一端的签到引擎与扫码预约。'
                  : '尚未连接中继，将在本机运行。在设置中配对中继后可改为 24h 托管。',
              style: muted,
            ),
            const SizedBox(height: 12),
            const _SectionLabel('配置项'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _autoSign,
              onChanged: (v) => setState(() => _autoSign = v ?? false),
              title: const Text('全天候自动签到引擎'),
              subtitle: Text(
                '学习通 IM 秒签 / 轮询 + 雨课堂 App 免扫 / 位置签，自动同步已登录账号与双槽 Cookie',
                style: muted,
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _scanBooking,
              onChanged: (v) => setState(() => _scanBooking = v ?? false),
              title: const Text('按课表预约「上课扫直播 PPT 二维码签到」'),
              subtitle: Text(
                _target == SetupTarget.remote
                    ? '中继在开课时挂机截帧识别，覆盖动态二维码签到'
                    : '本机到点自动进入直播并后台识别 PPT 二维码',
                style: muted,
              ),
            ),
            if (_scanBooking)
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 4),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DropdownButton<int>(
                      value: _horizonDays,
                      items: const [
                        DropdownMenuItem(value: 1, child: Text('未来 1 天')),
                        DropdownMenuItem(value: 3, child: Text('未来 3 天')),
                        DropdownMenuItem(value: 7, child: Text('未来 7 天')),
                      ],
                      onChanged: (v) => setState(() => _horizonDays = v ?? 3),
                    ),
                    DropdownButton<int>(
                      value: _leadMinutes,
                      items: const [
                        DropdownMenuItem(value: 0, child: Text('准点开始')),
                        DropdownMenuItem(value: 1, child: Text('提前 1 分钟')),
                        DropdownMenuItem(value: 5, child: Text('提前 5 分钟')),
                      ],
                      onChanged: (v) => setState(() => _leadMinutes = v ?? 1),
                    ),
                  ],
                ),
              ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _pushKeepAlive,
              onChanged: (v) => setState(() => _pushKeepAlive = v ?? false),
              title: const Text('消息推送与保活'),
              subtitle: Text(
                _target == SetupTarget.remote
                    ? '开启中继签到 / 开课推送，可选配置 Webhook，Android 检查保活权限'
                    : '签到结果系统通知，可选配置 Webhook，Android 检查保活权限',
                style: muted,
              ),
            ),
            if (_pushKeepAlive)
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 4),
                child: TextField(
                  controller: _webhook,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'Webhook 地址（可选）',
                    hintText: '钉钉 / 企微 / 飞书 / Server酱 / PushPlus / Bark',
                    helperText: _webhook.text.trim().isEmpty
                        ? '留空则不配置 Webhook'
                        : '识别渠道：${WebhookNotifier.detectChannelLabel(_webhook.text)}',
                  ),
                ),
              ),
            if (_autoSign) ...[
              const SizedBox(height: 12),
              const _SectionLabel('位置签到地点'),
              if (_loadingConfig)
                const LinearProgressIndicator(minHeight: 2)
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (_currentLocation != null)
                      ChoiceChip(
                        label: const Text('保留现有'),
                        selected: _campus == null,
                        onSelected: (_) => setState(() => _campus = null),
                      ),
                    for (final preset in hfutCampusPresets)
                      ChoiceChip(
                        label: Text(preset.name),
                        selected: _campus?.id == preset.id,
                        onSelected: (_) => setState(() => _campus = preset),
                      ),
                  ],
                ),
              const SizedBox(height: 4),
              Text(_locationHint(), style: muted),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _anySelected ? _start : null,
          icon: const Icon(Icons.play_arrow),
          label: const Text('开始一键配置'),
        ),
      ],
    );
  }

  String _locationHint() {
    final point = _campus?.point ?? _currentLocation;
    if (point == null) return '未设置时位置签到将无法自动提交。';
    final coords =
        '${point.lat.toStringAsFixed(5)}, ${point.lng.toStringAsFixed(5)}';
    return _campus == null
        ? '当前：${point.address}（$coords）'
        : '校区中心近似坐标（BD-09：$coords），可稍后在签到面板中微调。';
  }

  Widget _progress(BuildContext context, OneClickSetupRun run) {
    final p = context.palette;
    final summary = !run.finished
        ? '正在配置…'
        : run.problemCount == 0
        ? '配置完成，${run.remote ? '中继端' : '本机'}已接管上课自动签到。'
        : '配置完成，有 ${run.problemCount} 项需要留意。';
    return PopScope(
      canPop: !run.running,
      child: AlertDialog(
        title: Text(run.remote ? '一键配置 · 中继端' : '一键配置 · 本机'),
        scrollable: true,
        content: SizedBox(
          width: 520,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (run.running) const LinearProgressIndicator(minHeight: 2),
              for (final step in run.steps) _stepTile(context, run, step),
              const SizedBox(height: 8),
              Text(
                summary,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: run.finished && run.problemCount == 0
                      ? p.successColor
                      : null,
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (run.finished)
            TextButton.icon(
              onPressed: () => unawaited(run.run()),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('重新运行'),
            ),
          FilledButton(
            onPressed: run.running ? null : () => Navigator.pop(context),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  Widget _stepTile(BuildContext context, OneClickSetupRun run, SetupStep step) {
    final p = context.palette;
    final (icon, color) = switch (step.state) {
      SetupStepState.pending => (Icons.radio_button_unchecked, p.mutedText),
      SetupStepState.running => (Icons.timelapse, p.accent),
      SetupStepState.done => (Icons.check_circle, p.successColor),
      SetupStepState.warning => (Icons.warning_amber_rounded, Colors.orange),
      SetupStepState.skipped => (Icons.remove_circle_outline, p.mutedText),
      SetupStepState.failed => (Icons.error_outline, p.errorColor),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 22,
            height: 22,
            child: step.state == SetupStepState.running
                ? Padding(
                    padding: const EdgeInsets.all(3),
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: color,
                    ),
                  )
                : Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(step.title),
                if (step.detail.isNotEmpty)
                  Text(
                    step.detail,
                    style: TextStyle(
                      fontSize: 12,
                      color: step.state == SetupStepState.failed
                          ? p.errorColor
                          : p.mutedText,
                    ),
                  ),
                if (Platform.isAndroid &&
                    step.permissionTargets.isNotEmpty &&
                    run.finished)
                  Wrap(
                    spacing: 8,
                    children: [
                      if (step.permissionTargets.contains('notification'))
                        TextButton(
                          onPressed: () => MobileServices.openPermissionSettings(
                            'notification',
                          ),
                          child: const Text('开启通知权限'),
                        ),
                      if (step.permissionTargets.contains('battery'))
                        TextButton(
                          onPressed: () =>
                              MobileServices.openPermissionSettings('battery'),
                          child: const Text('加入电池白名单'),
                        ),
                      TextButton(
                        onPressed: () => unawaited(run.recheckKeepAlive()),
                        child: const Text('重新检测'),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
  );
}
