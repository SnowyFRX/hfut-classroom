import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/relay_push.dart';
import 'common.dart';
import '../services/campus_time.dart';

/// 独立可嵌入的中继消息推送设置与历史记录面板
class RelayPushSection extends StatefulWidget {
  final RelayPushService service;
  final bool connectedToRelay;
  final bool phoneLayout;

  const RelayPushSection({
    super.key,
    required this.service,
    required this.connectedToRelay,
    this.phoneLayout = false,
  });

  @override
  State<RelayPushSection> createState() => _RelayPushSectionState();
}

class _RelayPushSectionState extends State<RelayPushSection> {
  static const _intervals = <int>[5, 10, 30, 60];
  bool _testing = false;
  bool _historyExpanded = false;

  RelayPushService get _service => widget.service;

  Future<void> _toggleEnabled(bool enabled) async {
    await guarded(
      context,
      () => _service.updatePrefs(_service.prefs.copyWith(enabled: enabled)),
    );
  }

  Future<void> _toggleCategory(String category, bool selected) async {
    final next = Set<String>.from(_service.prefs.categories);
    if (selected) {
      next.add(category);
    } else {
      next.remove(category);
    }
    await guarded(
      context,
      () => _service.updatePrefs(_service.prefs.copyWith(categories: next)),
    );
  }

  Future<void> _setInterval(int seconds) async {
    await guarded(
      context,
      () => _service.updatePrefs(
        _service.prefs.copyWith(pollIntervalSec: seconds),
      ),
    );
  }

  Future<void> _sendTestPush() async {
    if (_testing) return;
    setState(() => _testing = true);
    try {
      final msg = await _service.sendTestPush();
      if (!mounted) return;
      toast(
        context,
        msg == null ? '已发送测试推送请求' : '测试推送已送达：${msg.title}',
      );
    } catch (e) {
      if (mounted) toast(context, '测试推送失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final prefs = _service.prefs;
        final history = _service.history;
        final connected = widget.connectedToRelay;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SettingGuideCard(
              title: '消息推送说明',
              lines: [
                '• 当中继服务端（校园网 Linux 或桌面胖客户端）出现签到码、课堂异动、挂机任务或定时作业结果时，自动推送到当前设备。',
                '• 支持按分类筛选推送内容；Android 端开启后将自动维持后台保活，以免切屏漏收重要提醒。',
                '• 连接中继后可点击下方「发送测试推送」，快速验证通知通道是否畅通。',
              ],
            ),
            const SizedBox(height: 12),
            if (!connected)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: palette.canvas,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: palette.lineColor),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 16,
                      color: palette.mutedText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '尚未连接中继主机（Linux 服务器或桌面胖客户端），开启后将在连接中继时自动生效并同步配置。',
                        style: TextStyle(
                          fontSize: 12,
                          color: palette.mutedText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '接收内网中继消息推送（Android 后台保活）',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                prefs.enabled
                    ? (connected
                          ? '正在按 ${prefs.pollIntervalSec}s 间隔接收中继推送，Android 将保持后台存活'
                          : '已启用，等待连接中继后开始接收推送')
                    : '关闭时不会向中继轮询推送，也不占用 Android 后台保活',
                style: TextStyle(fontSize: 12, color: palette.mutedText),
              ),
              value: prefs.enabled,
              onChanged: _toggleEnabled,
            ),
            const SizedBox(height: 14),
            Text(
              '自定义推送内容',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: palette.ink,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final category in RelayPushCategory.all)
                  FilterChip(
                    label: Text(RelayPushCategory.labelOf(category)),
                    selected: prefs.categories.contains(category),
                    onSelected: (selected) =>
                        _toggleCategory(category, selected),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            Text(
              '轮询间隔与链路测试',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: palette.ink,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final sec in _intervals)
                  ChoiceChip(
                    label: Text('${sec}s'),
                    selected: prefs.pollIntervalSec == sec,
                    onSelected: (selected) {
                      if (selected) _setInterval(sec);
                    },
                  ),
                const SizedBox(width: 4),
                OutlinedButton.icon(
                  onPressed: connected && !_testing ? _sendTestPush : null,
                  icon: _testing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(
                          Icons.notifications_active_outlined,
                          size: 16,
                        ),
                  label: Text(_testing ? '发送中...' : '发送测试推送'),
                ),
              ],
            ),
            if (_service.lastError != null &&
                _service.lastError!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                '最近同步提示：${_service.lastError}',
                style: TextStyle(fontSize: 12, color: palette.errorColor),
              ),
            ],
            const SizedBox(height: 16),
            Container(
              decoration: BoxDecoration(
                color: palette.canvas,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: palette.lineColor),
              ),
              child: Column(
                children: [
                  InkWell(
                    onTap: () =>
                        setState(() => _historyExpanded = !_historyExpanded),
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _historyExpanded
                                ? Icons.expand_less
                                : Icons.expand_more,
                            size: 18,
                            color: palette.mutedText,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '最近收到的中继推送（${history.length}）',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: palette.ink,
                              ),
                            ),
                          ),
                          if (history.isNotEmpty)
                            TextButton(
                              onPressed: () => guarded(
                                context,
                                () => _service.clearHistory(),
                              ),
                              style: TextButton.styleFrom(
                                minimumSize: Size.zero,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: const Text('清空'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (_historyExpanded) ...[
                    Divider(height: 1, color: palette.lineColor),
                    if (history.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          '暂无中继推送记录',
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.mutedText,
                          ),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: widget.phoneLayout ? 220 : 260,
                        ),
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: history.length,
                          separatorBuilder: (_, _) =>
                              Divider(height: 1, color: palette.lineColor),
                          itemBuilder: (context, index) {
                            final msg = history[index];
                            final timeText = DateFormat(
                              'MM-dd HH:mm:ss',
                            ).format(toCampus(msg.at));
                            return ListTile(
                              dense: true,
                              title: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.accent.withValues(
                                        alpha: 0.12,
                                      ),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      RelayPushCategory.labelOf(msg.category),
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                        color: palette.accent,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      msg.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    timeText,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: palette.mutedText,
                                    ),
                                  ),
                                ],
                              ),
                              subtitle: Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  msg.body,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: palette.mutedText,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
