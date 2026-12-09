import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../app_controller.dart';
import '../../models/course.dart' as live_model;
import '../../services/qr_decode.dart';
import '../../ui/auto_sign_engine_panel.dart';
import '../../ui/common.dart';
import '../../ui/live_schedule_dialog.dart';
import '../../services/campus_time.dart';

/// 课程助手「扫签到」页面：
/// 负责展示全局自动签到控制器状态、控制本页实时检测/后台持续检测、
/// 本地图片测试扫签到与课堂定时预约。
class AutoScanPage extends StatefulWidget {
  final AppController app;
  const AutoScanPage({super.key, required this.app});

  @override
  State<AutoScanPage> createState() => _AutoScanPageState();
}

class _AutoScanPageState extends State<AutoScanPage> {
  /// 是否正在本页进行每秒 1 帧的实时检测
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    widget.app.pptScanner.addListener(_onChanged);
    widget.app.playback.addListener(_onChanged);
    widget.app.autoSign.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.app.pptScanner.removeListener(_onChanged);
    widget.app.playback.removeListener(_onChanged);
    widget.app.autoSign.removeListener(_onChanged);
    if (_scanning) {
      widget.app.pptScanner.setVisible(false);
    }
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _toggleRealtimeScan() {
    final next = !_scanning;
    setState(() => _scanning = next);
    widget.app.pptScanner.setVisible(next);
  }

  /// 选择本地图片测试扫签到
  Future<void> _pickLocalImageAndScan() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.first;
    Uint8List? bytes = file.bytes;
    if (bytes == null && file.path != null) {
      bytes = await File(file.path!).readAsBytes();
    }
    if (bytes == null || bytes.isEmpty) {
      if (mounted) toast(context, '无法读取所选图片文件。', error: true);
      return;
    }

    final pptCode = await compute(decodePptCode, bytes);
    final text = pptCode?.text ?? await compute(decodeQr, bytes);
    if (!mounted) return;

    if (text == null || text.isEmpty) {
      toast(context, '未在所选图片中识别到二维码。', error: true);
      return;
    }

    final autoSign = widget.app.autoSign;
    await autoSign.applyLocalScanResult(text, pptCode?.preview ?? bytes);
    if (!mounted) return;
    if (!autoSign.autoSign) {
      toast(context, '已识别二维码，请点击「立即签到」提交。');
    }
  }

  Future<void> _manualSign(String qrText) async {
    final errorMsg = await widget.app.autoSign.handleDetectedQr(qrText);
    if (errorMsg != null && mounted) {
      toast(context, errorMsg, error: true);
    }
  }

  /// 弹窗选择一门校园直播课程并调用现有 scheduleCourse 添加定时预约
  Future<void> _addScheduleEntry() async {
    final now = campusNow();
    final candidates = widget.app.courses
        .where(
          (c) =>
              c.start != null &&
              c.status != 3 &&
              (c.end == null || c.end!.isAfter(now)),
        )
        .toList()
      ..sort((a, b) => a.start!.compareTo(b.start!));
    if (candidates.isEmpty) {
      if (mounted) {
        toast(context, '暂无未结束的直播课程可预约，请先刷新课程日历。', error: true);
      }
      return;
    }

    final selected = await showDialog<live_model.Course>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('选择预约直播课程'),
        content: SizedBox(
          width: 420,
          height: 320,
          child: ListView.builder(
            itemCount: candidates.length,
            itemBuilder: (context, index) {
              final course = candidates[index];
              return ListTile(
                title: Text(course.subject),
                subtitle: Text(
                  DateFormat('MM-dd HH:mm').format(course.start!),
                ),
                onTap: () => Navigator.pop(context, course),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    await scheduleCourse(context, widget.app, selected, const []);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final scanner = widget.app.pptScanner;
    final playback = widget.app.playback;
    final autoSign = widget.app.autoSign;
    final courseTitle = playback.course?.subject ?? '当前未播放直播';
    final cooldown = widget.app.settings.qrCooldown;

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        // 1. 实时 PPT 二维码检测面板
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.qr_code_scanner, color: p.accent, size: 20),
                  const SizedBox(width: 8),
                  const Text(
                    '实时 PPT 二维码检测',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: (_scanning || scanner.background
                              ? p.successColor
                              : p.mutedText)
                          .withValues(alpha: .12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      _scanning
                          ? '本页实时检测中'
                          : scanner.background
                          ? '后台检测中'
                          : '未启动',
                      style: TextStyle(
                        fontSize: 12,
                        color: _scanning || scanner.background
                            ? p.successColor
                            : p.mutedText,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '当前直播：$courseTitle',
                style: TextStyle(color: p.ink, fontSize: 13),
              ),
              const SizedBox(height: 4),
              Text(
                '检测状态：${scanner.status}',
                style: TextStyle(color: p.mutedText, fontSize: 12),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: _toggleRealtimeScan,
                    icon: Icon(
                      _scanning ? Icons.stop_outlined : Icons.play_arrow,
                      size: 18,
                    ),
                    label: Text(
                      _scanning ? '停止本页实时检测' : '开始本页实时检测（每秒 1 帧）',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () =>
                        guarded(context, _pickLocalImageAndScan),
                    icon: const Icon(Icons.image_search_outlined, size: 18),
                    label: const Text('选择本地图片测试扫签到'),
                  ),
                  if (!autoSign.autoSign && autoSign.detectedText != null)
                    FilledButton.tonalIcon(
                      onPressed: autoSign.signing
                          ? null
                          : () => guarded(
                              context,
                              () => _manualSign(autoSign.detectedText!),
                            ),
                      icon: const Icon(Icons.how_to_reg_outlined, size: 18),
                      label: Text(autoSign.signing ? '签到中…' : '立即签到'),
                    ),
                ],
              ),
              if (autoSign.detectedText != null ||
                  autoSign.detectedPreview != null) ...[
                const SizedBox(height: 16),
                Divider(color: p.lineColor.withValues(alpha: .6), height: 1),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (autoSign.detectedPreview != null) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.memory(
                          autoSign.detectedPreview!,
                          width: 96,
                          height: 96,
                          fit: BoxFit.contain,
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '最近识别二维码内容',
                            style: TextStyle(
                              fontSize: 12,
                              color: p.mutedText,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 6),
                          SelectableText(
                            autoSign.detectedText ?? '',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 2. 自动签到策略控制
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.tune, color: p.accent, size: 20),
                  const SizedBox(width: 8),
                  const Text(
                    '自动签到策略',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('识别到签到码后自动提交'),
                subtitle: Text(
                  '识别到学习通或雨课堂签到二维码后自动提交（同一二维码 ${cooldown}s 内不重复）；关闭后仅展示预览，需手动点「立即签到」。',
                  style: TextStyle(color: p.mutedText, fontSize: 12),
                ),
                value: autoSign.autoSign,
                onChanged: autoSign.setAutoSign,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Text('签到账号范围', style: TextStyle(fontSize: 14)),
                  const Spacer(),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment<bool>(value: false, label: Text('仅当前账号')),
                      ButtonSegment<bool>(value: true, label: Text('全部已登录账号')),
                    ],
                    selected: {autoSign.allAccounts},
                    onSelectionChanged: (s) {
                      if (s.isNotEmpty) {
                        autoSign.setAllAccounts(s.first);
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('后台持续检测直播 PPT（每 2 秒截一帧）'),
                subtitle: Text(
                  '持续从播放工作台正在播放的直播 PPT 通道截帧识别，切到其他页面后仍会按上方策略自动提交签到；直播停止时自动关闭。',
                  style: TextStyle(color: p.mutedText, fontSize: 12),
                ),
                value: scanner.background,
                onChanged: widget.app.setBackgroundScan,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 3. 课堂定时预约列表
        Panel(
          child: ListenableBuilder(
            listenable: widget.app.liveSchedule,
            builder: (context, _) {
              final entries = widget.app.liveSchedule.entries;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.event_available_outlined,
                        color: p.accent,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        '定时进入直播并自动扫签到',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      OutlinedButton.icon(
                        onPressed: () => guarded(context, _addScheduleEntry),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加预约'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (widget.app.liveSchedule.status.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        widget.app.liveSchedule.status,
                        style: TextStyle(color: p.mutedText, fontSize: 12),
                      ),
                    ),
                  if (entries.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        '暂无定时预约，可点击右上角「添加预约」或在课程详情中设置。',
                        style: TextStyle(color: p.mutedText, fontSize: 13),
                      ),
                    )
                  else
                    for (final entry in entries)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(entry.course.subject),
                        subtitle: Text(
                          '${DateFormat('MM-dd HH:mm').format(entry.at)}'
                          '${entry.scan ? ' · 自动识别二维码' : ''}',
                          style: TextStyle(color: p.mutedText, fontSize: 12),
                        ),
                        trailing: IconButton(
                          tooltip: '删除预约',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () => guarded(
                            context,
                            () => widget.app.liveSchedule.remove(
                              entry.course.id,
                            ),
                          ),
                        ),
                      ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 14),

        // 4. 签到记录面板
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.receipt_long_outlined, color: p.accent, size: 20),
                  const SizedBox(width: 8),
                  const Text(
                    '签到记录',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  if (autoSign.logs.isNotEmpty)
                    TextButton(
                      onPressed: autoSign.clearLogs,
                      child: const Text('清空记录'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (autoSign.logs.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '暂无签到记录。',
                    style: TextStyle(color: p.mutedText, fontSize: 13),
                  ),
                )
              else
                SizedBox(
                  height: 220,
                  child: ListView.separated(
                    itemCount: autoSign.logs.length,
                    separatorBuilder: (_, __) => Divider(
                      color: p.lineColor.withValues(alpha: .5),
                      height: 1,
                    ),
                    itemBuilder: (context, index) {
                      final log = autoSign.logs[index];
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          log.success
                              ? Icons.check_circle_outline
                              : Icons.error_outline,
                          color: log.success ? p.successColor : p.errorColor,
                          size: 18,
                        ),
                        title: Text('${log.platform} · ${log.accountName}'),
                        subtitle: Text(log.detail),
                        trailing: Text(
                          DateFormat('HH:mm:ss').format(toCampus(log.time)),
                          style: TextStyle(color: p.mutedText, fontSize: 11),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 5. 全天候自动签到引擎控制面板
        AutoSignEnginePanel(app: widget.app),
      ],
    );
  }
}
