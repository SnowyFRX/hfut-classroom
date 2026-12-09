import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../app_controller.dart';
import '../classroom_core/auto_sign_engine.dart';
import '../classroom_core/chaoxing_location.dart';
import '../classroom_core/geo_service.dart';
import '../classroom_core/webhook_notifier.dart';
import 'common.dart';
import '../services/campus_time.dart';

/// 全天候自动签到引擎控制面板（智能适配「中继端 24h 托管」与「本机运行」）
class AutoSignEnginePanel extends StatefulWidget {
  final AppController app;

  const AutoSignEnginePanel({super.key, required this.app});

  @override
  State<AutoSignEnginePanel> createState() => _AutoSignEnginePanelState();
}

class _AutoSignEnginePanelState extends State<AutoSignEnginePanel> {
  final _webhookCtrl = TextEditingController();
  final _geoService = GeoService();
  AutoSignConfig _cfg = const AutoSignConfig();
  List<AutoSignEvent> _events = const [];
  bool _running = false;
  bool _allImConnected = false;
  int _effectivePollSec = 180;
  int _imCount = 0;
  int _imOnlineCount = 0;
  List<String> _pollIssues = const [];
  bool _loading = true;
  bool _busy = false;
  bool _lastViaRelay = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _lastViaRelay = widget.app.autoSignViaRelay;
    widget.app.addListener(_onAppChanged);
    if (!_lastViaRelay) {
      _syncPayloadFields(widget.app.localAutoSign.statusPayload());
      if (!widget.app.demo) {
        unawaited(_refresh());
      }
    } else {
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    widget.app.removeListener(_onAppChanged);
    _webhookCtrl.dispose();
    super.dispose();
  }

  void _onAppChanged() {
    final nowViaRelay = widget.app.autoSignViaRelay;
    if (nowViaRelay != _lastViaRelay) {
      _lastViaRelay = nowViaRelay;
      unawaited(_refresh());
    } else if (!nowViaRelay && !_busy) {
      _applyPayload(widget.app.localAutoSign.statusPayload(), updateInput: false);
    }
  }

  void _syncPayloadFields(
    Map<String, dynamic> payload, {
    bool updateInput = true,
  }) {
    final nextCfg = AutoSignConfig.fromJson(payload['config']);
    final rawEvents = payload['events'];
    final nextEvents = rawEvents is List
        ? rawEvents
              .whereType<Map>()
              .map((e) => AutoSignEvent.fromJson(Map<String, dynamic>.from(e)))
              .toList()
        : const <AutoSignEvent>[];

    final rawIm = payload['imClients'];
    var imTotal = 0;
    var imOnline = 0;
    if (rawIm is Map) {
      imTotal = rawIm.length;
      for (final v in rawIm.values.whereType<Map>()) {
        if (v['connected'] == true) imOnline++;
      }
    }

    // 账号轮询健康：连续失败（多为登录失效）时在面板上提示
    final issues = <String>[];
    final health = payload['health'];
    if (health is Map) {
      for (final platform in const ['cx', 'rain']) {
        final accounts = health[platform] is Map
            ? (health[platform] as Map)['accounts']
            : null;
        if (accounts is! Map) continue;
        for (final v in accounts.values.whereType<Map>()) {
          final failures = int.tryParse('${v['failures'] ?? 0}') ?? 0;
          if (v['ok'] == true || failures < 2) continue;
          final label = platform == 'rain' ? '雨课堂' : '学习通';
          issues.add('$label 轮询连续失败 $failures 次：${v['lastError'] ?? ''}');
        }
      }
    }

    _cfg = nextCfg;
    _events = nextEvents;
    _pollIssues = issues;
    _running = payload['running'] == true;
    _allImConnected = payload['allImConnected'] == true;
    _effectivePollSec =
        int.tryParse('${payload['effectiveChaoxingPollSec'] ?? 180}') ?? 180;
    _imCount = imTotal;
    _imOnlineCount = imOnline;
    _loading = false;
    _error = '';
    if (updateInput && _webhookCtrl.text != nextCfg.webhookUrl) {
      _webhookCtrl.text = nextCfg.webhookUrl;
    }
  }

  void _applyPayload(
    Map<String, dynamic> payload, {
    bool updateInput = true,
  }) {
    if (!mounted) return;
    setState(() {
      _syncPayloadFields(payload, updateInput: updateInput);
    });
  }

  Future<void> _refresh() async {
    try {
      final payload = await widget.app.fetchAutoSignStatus();
      _applyPayload(payload);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _saveConfig(AutoSignConfig next, {bool updateInput = false}) async {
    setState(() => _busy = true);
    try {
      final payload = await widget.app.saveAutoSignConfig(next);
      _applyPayload(payload, updateInput: updateInput);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _triggerScan() async {
    setState(() => _busy = true);
    try {
      final res = await widget.app.triggerAutoSignNow();
      final status = res['status'];
      if (status is Map) {
        _applyPayload(Map<String, dynamic>.from(status), updateInput: false);
      } else {
        await _refresh();
      }
      if (mounted) toast(context, '自动签到扫描完成');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testWebhook() async {
    final url = _webhookCtrl.text.trim();
    if (url != _cfg.webhookUrl) {
      await _saveConfig(_cfg.copyWith(webhookUrl: url));
    }
    final res = await widget.app.testAutoSignWebhook(url);
    if (!mounted) return;
    toast(
      context,
      res.ok ? '测试推送成功：${res.detail}' : '测试推送失败：${res.detail}',
      error: !res.ok,
    );
  }

  Future<void> _pickLocalFace() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = picked?.files.firstOrNull?.path ?? '';
    if (path.isEmpty) return;
    await _saveConfig(_cfg.copyWith(localFacePath: path));
    if (mounted) toast(context, '已保存本机人脸底图');
  }

  Future<void> _editLocation({
    required bool isPrimary,
    GeoPoint? current,
  }) async {
    final kwCtrl = TextEditingController();
    final addrCtrl = TextEditingController(text: current?.address ?? '');
    final latCtrl = TextEditingController(
      text: current != null ? '${current.lat}' : '',
    );
    final lngCtrl = TextEditingController(
      text: current != null ? '${current.lng}' : '',
    );
    var hits = <GeoSearchHit>[];
    var searching = false;
    var searchErr = '';

    try {
      final result = await showDialog<GeoPoint?>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDlg) {
            Future<void> runSearch() async {
              final q = kwCtrl.text.trim();
              if (q.isEmpty) return;
              setDlg(() {
                searching = true;
                searchErr = '';
              });
              final res = await _geoService.search(
                q,
                txKey: _cfg.txMapKey,
                amapKey: _cfg.amapKey,
              );
              if (!ctx.mounted) return;
              setDlg(() {
                searching = false;
                hits = res.hits;
                searchErr = res.error;
              });
            }

            return AlertDialog(
              title: Text(isPrimary ? '设置全局主地点' : '设置全局次地点'),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: kwCtrl,
                              decoration: const InputDecoration(
                                labelText: '地名搜索（可选）',
                                hintText: '如：合工大翡翠湖校区',
                              ),
                              onSubmitted: (_) => runSearch(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: searching ? null : runSearch,
                            child: Text(searching ? '搜索中…' : '搜索'),
                          ),
                        ],
                      ),
                      if (searchErr.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          searchErr,
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(ctx).colorScheme.error,
                          ),
                        ),
                      ],
                      if (hits.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 140,
                          child: ListView.builder(
                            itemCount: hits.length,
                            itemBuilder: (_, idx) {
                              final h = hits[idx];
                              return ListTile(
                                dense: true,
                                title: Text(
                                  h.title.isNotEmpty ? h.title : h.address,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${h.displayAddress} (${h.lat.toStringAsFixed(5)}, ${h.lng.toStringAsFixed(5)})',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () {
                                  addrCtrl.text = h.displayAddress;
                                  latCtrl.text = '${h.lat}';
                                  lngCtrl.text = '${h.lng}';
                                },
                              );
                            },
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      TextField(
                        controller: addrCtrl,
                        decoration: const InputDecoration(labelText: '地址描述'),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: latCtrl,
                              decoration: const InputDecoration(
                                labelText: '纬度 (lat)',
                              ),
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                                signed: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: lngCtrl,
                              decoration: const InputDecoration(
                                labelText: '经度 (lng)',
                              ),
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                                signed: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                if (current != null)
                  TextButton(
                    onPressed: () => Navigator.pop(
                      ctx,
                      const GeoPoint(address: '__CLEAR__', lat: 0, lng: 0),
                    ),
                    child: const Text('清空'),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final lat = double.tryParse(latCtrl.text.trim());
                    final lng = double.tryParse(lngCtrl.text.trim());
                    if (lat == null || lng == null) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        const SnackBar(content: Text('请填写有效经纬度')),
                      );
                      return;
                    }
                    Navigator.pop(
                      ctx,
                      GeoPoint(
                        address: addrCtrl.text.trim().isNotEmpty
                            ? addrCtrl.text.trim()
                            : '校区',
                        lat: lat,
                        lng: lng,
                      ),
                    );
                  },
                  child: const Text('保存'),
                ),
              ],
            );
          },
        ),
      );
      if (result == null) return;
      if (result.address == '__CLEAR__') {
        await _saveConfig(
          isPrimary
              ? _cfg.copyWith(clearPrimaryLocation: true)
              : _cfg.copyWith(clearSecondaryLocation: true),
        );
      } else {
        await _saveConfig(
          isPrimary
              ? _cfg.copyWith(primaryLocation: result)
              : _cfg.copyWith(secondaryLocation: result),
        );
      }
    } finally {
      kwCtrl.dispose();
      addrCtrl.dispose();
      latCtrl.dispose();
      lngCtrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final viaRelay = widget.app.autoSignViaRelay;

    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.bolt_outlined, color: p.accent, size: 20),
              const SizedBox(width: 8),
              const Text(
                '全天候自动签到引擎',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  viaRelay ? '中继 24h 托管' : '本机运行',
                  style: TextStyle(
                    fontSize: 11,
                    color: p.accent,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '刷新引擎状态',
                icon: const Icon(Icons.refresh, size: 18),
                onPressed: _busy ? null : _refresh,
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: LinearProgressIndicator(minHeight: 2),
            )
          else if (_error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '状态加载失败：$_error',
                style: TextStyle(color: p.errorColor, fontSize: 12),
              ),
            )
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _chip(
                  p,
                  _running ? '引擎运行中' : '未启用',
                  _running ? p.successColor : p.mutedText,
                ),
                _chip(
                  p,
                  _imCount == 0
                      ? '环信 IM：未配置凭证（走 $_effectivePollSec s 轮询）'
                      : _allImConnected
                      ? '环信 IM 在线 $_imOnlineCount/$_imCount（秒签 + ${_cfg.clampedPollInterval}s 兜底）'
                      : '环信 IM 离线 $_imOnlineCount/$_imCount（收紧至 ${_effectivePollSec}s 轮询）',
                  _allImConnected ? p.successColor : Colors.orange,
                ),
                for (final issue in _pollIssues)
                  _chip(p, issue, p.errorColor),
              ],
            ),
            const SizedBox(height: 10),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('启用全天候后台自动签到'),
              subtitle: Text(
                viaRelay
                    ? '由已配对的中继主机在后台执行，手机关屏/退出也可自动处理普通与位置签到；需手势/签到码/现场扫码时第一时间通知你。'
                    : widget.app.settings.autoSignLocal && widget.app.relayReady
                    ? '已在一键配置中指定由本机运行（中继端引擎已停用），由当前设备维护环信 MSYNC 长连接并低频扫描课程。'
                    : '由当前设备维护环信 MSYNC 长连接并低频扫描课程（未连接中继时生效）。',
                style: TextStyle(color: p.mutedText, fontSize: 12),
              ),
              value: _cfg.enabled,
              onChanged: _busy
                  ? null
                  : (v) => guarded(
                      context,
                      () => _saveConfig(_cfg.copyWith(enabled: v)),
                    ),
            ),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilterChip(
                  label: const Text('学习通'),
                  selected: _cfg.chaoxingEnabled,
                  onSelected: _busy
                      ? null
                      : (v) => guarded(
                          context,
                          () => _saveConfig(_cfg.copyWith(chaoxingEnabled: v)),
                        ),
                ),
                FilterChip(
                  label: const Text('扫未激活课程'),
                  selected: _cfg.scanInactiveCourses,
                  onSelected: _busy || !_cfg.chaoxingEnabled
                      ? null
                      : (v) => guarded(
                          context,
                          () => _saveConfig(
                            _cfg.copyWith(scanInactiveCourses: v),
                          ),
                        ),
                ),
                FilterChip(
                  label: const Text('雨课堂'),
                  selected: _cfg.rainEnabled,
                  onSelected: _busy
                      ? null
                      : (v) => guarded(
                          context,
                          () => _saveConfig(_cfg.copyWith(rainEnabled: v)),
                        ),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => guarded(context, _triggerScan),
                  icon: const Icon(Icons.play_arrow, size: 16),
                  label: const Text('立即扫描一次'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '雨课堂通道：',
                  style: TextStyle(fontSize: 12, color: p.mutedText),
                ),
                for (final entry in const [
                  ('both', 'App 免扫优先'),
                  ('app', '仅 App 通道'),
                  ('scan', '仅扫码通道'),
                ])
                  ChoiceChip(
                    label: Text(entry.$2),
                    selected: _cfg.normalizedRainMode == entry.$1,
                    onSelected: _busy
                        ? null
                        : (selected) {
                            if (selected) {
                              guarded(
                                context,
                                () => _saveConfig(
                                  _cfg.copyWith(rainSignMode: entry.$1),
                                ),
                              );
                            }
                          },
                  ),
              ],
            ),
            const SizedBox(height: 10),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text(
                '位置坐标、人脸底图与高级三角定位',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
              ),
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('全局主地点'),
                  subtitle: Text(
                    _cfg.primaryLocation == null
                        ? '未设置'
                        : '${_cfg.primaryLocation!.address} (${_cfg.primaryLocation!.lat.toStringAsFixed(5)}, ${_cfg.primaryLocation!.lng.toStringAsFixed(5)})',
                    style: TextStyle(fontSize: 12, color: p.mutedText),
                  ),
                  trailing: OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _editLocation(
                            isPrimary: true,
                            current: _cfg.primaryLocation,
                          ),
                    child: Text(_cfg.primaryLocation == null ? '设置' : '修改'),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('全局次地点（主地点超距时自动切换）'),
                  subtitle: Text(
                    _cfg.secondaryLocation == null
                        ? '未设置'
                        : '${_cfg.secondaryLocation!.address} (${_cfg.secondaryLocation!.lat.toStringAsFixed(5)}, ${_cfg.secondaryLocation!.lng.toStringAsFixed(5)})',
                    style: TextStyle(fontSize: 12, color: p.mutedText),
                  ),
                  trailing: OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _editLocation(
                            isPrimary: false,
                            current: _cfg.secondaryLocation,
                          ),
                    child: Text(_cfg.secondaryLocation == null ? '设置' : '修改'),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('本机人脸底图（强制人脸自动签时优先复用）'),
                  subtitle: Text(
                    _cfg.localFacePath.isEmpty
                        ? '未设置（将回退尝试学习通历史人脸）'
                        : _cfg.localFacePath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: p.mutedText),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_cfg.localFacePath.isNotEmpty)
                        IconButton(
                          tooltip: '清除底图',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: _busy
                              ? null
                              : () => guarded(
                                  context,
                                  () => _saveConfig(
                                    _cfg.copyWith(localFacePath: ''),
                                  ),
                                ),
                        ),
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => guarded(context, _pickLocalFace),
                        child: const Text('选图'),
                      ),
                    ],
                  ),
                ),
                if (_cfg.courseLocations.isNotEmpty) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '课程位置记忆（${_cfg.courseLocations.length} 门）',
                      style: TextStyle(fontSize: 12, color: p.mutedText),
                    ),
                  ),
                  for (final entry in _cfg.courseLocations.entries)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('课程 ID: ${entry.key}'),
                      subtitle: Text(
                        '${entry.value.address} (${entry.value.lat.toStringAsFixed(5)}, ${entry.value.lng.toStringAsFixed(5)})',
                        style: TextStyle(fontSize: 11, color: p.mutedText),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: _busy
                            ? null
                            : () {
                                final nextLocs = Map<String, GeoPoint>.from(
                                  _cfg.courseLocations,
                                )..remove(entry.key);
                                guarded(
                                  context,
                                  () => _saveConfig(
                                    _cfg.copyWith(courseLocations: nextLocs),
                                  ),
                                );
                              },
                      ),
                    ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('超距自动三角定位校准（高级 · 默认关闭）'),
                  subtitle: Text(
                    '开启后超出签到范围时将提交 2 次偏移坐标反算目标中心；老师后台可见多次试探提交记录（失败单课自动冷却 30 分钟）。',
                    style: TextStyle(fontSize: 12, color: Colors.orange.shade800),
                  ),
                  value: _cfg.triangulationEnabled,
                  onChanged: _busy
                      ? null
                      : (v) => guarded(
                          context,
                          () => _saveConfig(
                            _cfg.copyWith(triangulationEnabled: v),
                          ),
                        ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _webhookCtrl,
                    decoration: InputDecoration(
                      labelText: 'Webhook 推送地址（可选）',
                      hintText: '钉钉 / 企微 / 飞书 / Server酱 / PushPlus / Bark',
                      helperText:
                          '识别渠道：${WebhookNotifier.detectChannelLabel(_webhookCtrl.text)}',
                      isDense: true,
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (val) => guarded(
                      context,
                      () => _saveConfig(_cfg.copyWith(webhookUrl: val.trim())),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => guarded(
                          context,
                          () => _saveConfig(
                            _cfg.copyWith(webhookUrl: _webhookCtrl.text.trim()),
                          ),
                        ),
                  child: const Text('保存'),
                ),
                const SizedBox(width: 6),
                FilledButton.tonal(
                  onPressed: _busy || _webhookCtrl.text.trim().isEmpty
                      ? null
                      : () => guarded(context, _testWebhook),
                  child: const Text('测试'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '自动签到事件流（${_events.length}）',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                if (_events.isNotEmpty)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => guarded(context, () async {
                            final payload =
                                await widget.app.clearAutoSignEvents();
                            _applyPayload(payload, updateInput: false);
                          }),
                    child: const Text('清空'),
                  ),
              ],
            ),
            if (_events.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  '暂无自动签到事件。',
                  style: TextStyle(fontSize: 12, color: p.mutedText),
                ),
              )
            else
              SizedBox(
                height: 200,
                child: ListView.separated(
                  itemCount: _events.length,
                  separatorBuilder: (_, __) => Divider(
                    color: p.lineColor.withValues(alpha: .5),
                    height: 1,
                  ),
                  itemBuilder: (_, idx) {
                    final ev = _events[idx];
                    final color = switch (ev.status) {
                      'signed' => p.successColor,
                      'already' => p.accent,
                      'joined' => Colors.teal,
                      'need_action' => Colors.orange,
                      _ => p.errorColor,
                    };
                    final icon = switch (ev.status) {
                      'signed' || 'already' => Icons.check_circle_outline,
                      'joined' => Icons.timelapse,
                      'need_action' => Icons.warning_amber_rounded,
                      _ => Icons.error_outline,
                    };
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(icon, color: color, size: 18),
                      title: Text(
                        '[${ev.platform == 'rain' ? '雨课堂' : '学习通'}] ${ev.title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${ev.accountName} · ${ev.detail}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: p.mutedText),
                      ),
                      trailing: Text(
                        DateFormat('HH:mm:ss').format(toCampus(ev.time)),
                        style: TextStyle(fontSize: 11, color: p.mutedText),
                      ),
                    );
                  },
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _chip(AppPalette p, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          color: color,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
