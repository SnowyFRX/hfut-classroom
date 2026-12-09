import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:zxing2/qrcode.dart' show ErrorCorrectionLevel;

import '../app_controller.dart';
import '../models/settings.dart';
import '../relay/tunnel_models.dart';
import '../services/desktop_host_service.dart';
import '../services/qr_decode.dart';
import 'common.dart';
import 'pair_code_dialogs.dart';
import '../services/quick_connect.dart';

/// 显示隧道运行日志与对端节点状态弹窗
Future<void> showTunnelStatusDialog(
  BuildContext context, {
  required String title,
  required TunnelRuntimeStatus status,
  TunnelRuntimeStatus? secondaryStatus,
  String? secondaryTitle,
}) {
  return showDialog<void>(
    context: context,
    useRootNavigator: false,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      scrollable: true,
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusSummaryTile(label: '主隧道', status: status),
            if (status.peers.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text(
                '组网节点实时状态：',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
              const SizedBox(height: 6),
              for (final peer in status.peers)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '• ${peer.hostname.isEmpty ? peer.ipv4 : peer.hostname} (${peer.ipv4}) — '
                    '${peer.isLocal ? "本机" : (peer.isP2p ? "P2P直连" : "中转")} '
                    '${peer.tunnelProto != "-" ? "[${peer.tunnelProto}] " : ""}'
                    '${peer.latencyMs != null ? "${peer.latencyMs!.toStringAsFixed(1)}ms" : ""}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
            ],
            if (secondaryStatus != null) ...[
              const SizedBox(height: 12),
              _StatusSummaryTile(
                label: secondaryTitle ?? 'frp 公网隧道',
                status: secondaryStatus,
              ),
            ],
            const SizedBox(height: 12),
            const Text(
              '最近日志（已自动脱敏）：',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            const SizedBox(height: 6),
            Container(
              constraints: const BoxConstraints(maxHeight: 220),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  [
                        ...status.logs,
                        if (secondaryStatus != null) ...secondaryStatus.logs,
                      ].isEmpty
                      ? '暂无运行日志。'
                      : [
                          ...status.logs,
                          if (secondaryStatus != null) ...secondaryStatus.logs,
                        ].join('\n'),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

class _StatusSummaryTile extends StatelessWidget {
  final String label;
  final TunnelRuntimeStatus status;
  const _StatusSummaryTile({required this.label, required this.status});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = status.hasDirectP2p || status.state == 'connected'
        ? p.successColor
        : (status.state == 'error' ? p.errorColor : p.accent);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$label · ${status.summary}',
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 12.5,
              color: color,
            ),
          ),
          if (status.lastError != null && status.lastError!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              status.lastError!,
              style: TextStyle(fontSize: 11.5, color: p.errorColor),
            ),
          ],
        ],
      ),
    );
  }
}

/// 桌面端（Windows / Linux）胖客户端主机控制与配置区块
class DesktopHostSection extends StatelessWidget {
  final AppController app;
  final Map<String, TextEditingController> fields;
  final Set<String> visibleSecrets;
  final VoidCallback onToggleSecretChanged;
  final bool saving;
  final bool secretsReady;
  final bool hostAutoStart;
  final bool hostP2pEnabled;
  final bool hostFrpEnabled;
  final ValueChanged<bool> onHostAutoStartChanged;
  final ValueChanged<bool> onHostP2pEnabledChanged;
  final ValueChanged<bool> onHostFrpEnabledChanged;
  final Future<void> Function() onSaveAndStart;

  /// 一键开启主机会改写设置，完成后让设置页刷新表单
  final VoidCallback? onSettingsReloaded;

  const DesktopHostSection({
    super.key,
    required this.app,
    required this.fields,
    required this.visibleSecrets,
    required this.onToggleSecretChanged,
    required this.saving,
    required this.secretsReady,
    required this.hostAutoStart,
    required this.hostP2pEnabled,
    required this.hostFrpEnabled,
    required this.onHostAutoStartChanged,
    required this.onHostP2pEnabledChanged,
    required this.onHostFrpEnabledChanged,
    required this.onSaveAndStart,
    this.onSettingsReloaded,
  });

  Widget _field(
    String key,
    String label, {
    bool secret = false,
    String? hint,
    String? helper,
    Widget? extraSuffix,
  }) {
    final showSecret = visibleSecrets.contains(key);
    return TextField(
      controller: fields[key],
      obscureText: secret && !showSecret,
      enabled: !saving,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
        helperMaxLines: 2,
        isDense: true,
        suffixIcon: (secret || extraSuffix != null)
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (secret)
                    IconButton(
                      tooltip: showSecret ? '隐藏内容' : '显示内容',
                      onPressed: () {
                        if (!visibleSecrets.add(key)) {
                          visibleSecrets.remove(key);
                        }
                        onToggleSecretChanged();
                      },
                      icon: Icon(
                        showSecret
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 18,
                      ),
                    ),
                  if (extraSuffix != null) extraSuffix,
                ],
              )
            : null,
      ),
    );
  }

  Widget _responsiveRow(List<Widget> children) => LayoutBuilder(
    builder: (_, bounds) => bounds.maxWidth < 540
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children.indexed
                .expand((e) => [if (e.$1 > 0) const SizedBox(height: 12), e.$2])
                .toList(),
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children.indexed
                .expand(
                  (e) => [
                    if (e.$1 > 0) const SizedBox(width: 12),
                    Expanded(child: e.$2),
                  ],
                )
                .toList(),
          ),
  );

  void _fillRandomSecret(BuildContext context, String key, int bytes) {
    fields[key]!.text = DesktopRelayHostService.generateRandomHex(bytes);
    toast(context, '已生成高强度随机密钥（保存设置后生效）');
  }

  Future<void> _copyField(BuildContext context, String key, String name) async {
    final text = fields[key]!.text.trim();
    if (text.isEmpty) {
      toast(context, '$name为空，无需复制', error: true);
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) toast(context, '已复制$name到剪贴板');
  }

  Future<void> _pickExecutable(BuildContext context, String key) async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = picked?.files.single.path;
    if (path != null && path.isNotEmpty) {
      fields[key]!.text = path;
    }
  }

  Future<void> _showMobilePairQrDialog(BuildContext context) async {
    if (!app.desktopHost.running) {
      toast(context, '请先点击「保存并启动本机主机」后再生成手机扫码配对码。', error: true);
      return;
    }
    var code = await app.desktopHost.createMobilePairBundle(app.settings);
    var qrBytes = encodeQrPreview(code, level: ErrorCorrectionLevel.l);
    if (!context.mounted) return;
    final hasHttps = relayOrigin(app.settings.hostPublicUrl) != null;
    final hasP2p =
        app.settings.hostP2pEnabled &&
        app.settings.hostP2pNetworkName.trim().isNotEmpty;
    final channelSummary = [
      if (hasHttps) '公网 HTTPS：${app.settings.hostPublicUrl}',
      if (hasP2p)
        'P2P 网络：${app.settings.hostP2pNetworkName} (${app.settings.hostP2pVirtualIp}:${app.settings.hostPort})',
      '已自动签发专属设备凭证',
    ].join('\n');

    var refreshing = false;
    await showDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (_, setState) => AlertDialog(
          title: const Text('手机扫码配对本机主机'),
          scrollable: true,
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: dialogContext.palette.lineColor,
                      ),
                    ),
                    child: Image.memory(
                      qrBytes,
                      width: 240,
                      height: 240,
                      filterQuality: FilterQuality.none,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: dialogContext.palette.successColor.withValues(
                      alpha: 0.08,
                    ),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: dialogContext.palette.successColor.withValues(
                        alpha: 0.28,
                      ),
                    ),
                  ),
                  child: Text(
                    channelSummary,
                    style: const TextStyle(fontSize: 12, height: 1.45),
                  ),
                ),
                const SizedBox(height: 10),
                const SettingGuideCard(
                  title: '手机端配对操作步骤',
                  lines: [
                    '1. 在手机打开「设置 → 连接学校平台」；',
                    '2. 点击「扫主机二维码配对」；',
                    '3. 对准此二维码扫描，将自动写入参数、保存设置并连接本机主机。',
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '安全提示：本二维码内含网关/P2P 密钥与专属设备凭证，请勿向他人泄露或随意截图外传。',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: dialogContext.palette.errorColor,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('关闭'),
            ),
            OutlinedButton.icon(
              onPressed: refreshing
                  ? null
                  : () async {
                      setState(() => refreshing = true);
                      try {
                        final nextCode = await app.desktopHost
                            .createMobilePairBundle(app.settings);
                        final nextBytes = encodeQrPreview(
                          nextCode,
                          level: ErrorCorrectionLevel.l,
                        );
                        if (dialogContext.mounted) {
                          setState(() {
                            code = nextCode;
                            qrBytes = nextBytes;
                          });
                          toast(dialogContext, '已刷新手机配对二维码与设备凭证');
                        }
                      } catch (e) {
                        if (dialogContext.mounted) {
                          toast(dialogContext, '$e', error: true);
                        }
                      } finally {
                        if (dialogContext.mounted) {
                          setState(() => refreshing = false);
                        }
                      }
                    },
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('刷新配对码'),
            ),
            FilledButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code));
                toast(dialogContext, '配对口令已复制到剪贴板');
              },
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('复制配对口令'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showExportDialog(BuildContext context) async {
    var includeSecrets = true;
    final bundleWithSecrets = await app.desktopHost.exportShareBundle(
      app.settings,
      includeSecrets: true,
    );
    final bundleRedacted = await app.desktopHost.exportShareBundle(
      app.settings,
      includeSecrets: false,
    );
    final qrWithSecrets = encodeQrPreview(
      bundleWithSecrets,
      level: ErrorCorrectionLevel.l,
    );
    final qrRedacted = encodeQrPreview(
      bundleRedacted,
      level: ErrorCorrectionLevel.l,
    );
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (_, setState) {
          final code = includeSecrets ? bundleWithSecrets : bundleRedacted;
          final qr = includeSecrets ? qrWithSecrets : qrRedacted;
          return AlertDialog(
            title: const Text('导出客户端连接口令'),
            scrollable: true,
            content: SizedBox(
              width: 480,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('包含网关访问密钥与 P2P 网络密钥'),
                    subtitle: const Text('关闭后仅导出地址与网络名，需手动输入密钥'),
                    value: includeSecrets,
                    onChanged: (v) => setState(() => includeSecrets = v),
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: dialogContext.palette.lineColor,
                        ),
                      ),
                      child: Image.memory(
                        qr,
                        width: 210,
                        height: 210,
                        filterQuality: FilterQuality.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SelectableText(
                    code,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('关闭'),
              ),
              FilledButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: code));
                  toast(dialogContext, '连接口令已复制到剪贴板');
                },
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制口令'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final host = app.desktopHost;
    final p = context.palette;

    return AnimatedBuilder(
      animation: host,
      builder: (context, _) {
        final running = host.running;
        final badgeColor = running ? p.successColor : p.mutedText;
        final etStatus = host.easytierStatus;
        final frpStatus = host.frpcStatus;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: badgeColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: badgeColor.withValues(alpha: 0.35)),
              ),
              child: Wrap(
                spacing: 12,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        running ? Icons.cloud_done_outlined : Icons.cloud_off,
                        size: 18,
                        color: badgeColor,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        running
                            ? '主机运行中 · 127.0.0.1:${host.listeningPort} · 已配对 ${host.pairedDeviceCount} 台设备 · 已同步 ${host.syncedAccountCount} 个助手账号'
                            : '主机未启动（桌面端可随时开启并作为中继服务端）',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 12.5,
                          color: running ? p.successColor : p.ink,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (host.lastError != null && host.lastError!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '主机提示：${host.lastError}',
                style: TextStyle(color: p.errorColor, fontSize: 12),
              ),
            ],
            const SizedBox(height: 10),
            const SettingGuideCard(
              title: '本机中继主机使用指南（桌面胖客户端）',
              lines: [
                '作用：将当前电脑变为校园网中继服务端，让外网手机/平板代理访问校内直播、回放，并代挂课程助手自动签到/答题/转写。',
                '步骤 1（鉴权）：点击「本机管理密钥」右侧骰子图标生成高强度随机密钥（必填 ≥ 32 位）。',
                '步骤 2（选通路）：开启「EasyTier P2P 打洞」（零公网成本直连）和/或「frp 公网代理」（公网 HTTPS 入口，最适合手机一键扫码）。',
                '步骤 3（连手机）：点击底部「保存并启动本机主机」→ 再点「手机扫码配对」展示二维码，手机扫一扫即可完成配置并自动上线。',
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('随桌面应用启动自动开启本机中继主机'),
              subtitle: const Text('适合校园网内的 Windows / Linux 设备长期挂载供外网访问'),
              value: hostAutoStart,
              onChanged: saving ? null : onHostAutoStartChanged,
            ),
            _responsiveRow([
              _field(
                'hostPort',
                '本机中继监听端口（1024–65535）',
                hint: '8765',
                helper: '本机 HTTP 监听端口，默认 8765；需确保未与其它程序冲突',
              ),
              _field(
                'hostPublicUrl',
                '公网 HTTPS 入口地址（可选，frp 模式下填写）',
                hint: 'https://livekit.acgzjd.cn',
                helper: '通过 Nginx / frp 暴露的公网 HTTPS 入口（不含末尾路径）；仅用 P2P 时可留空',
              ),
            ]),
            const SizedBox(height: 12),
            _field(
              'hostOwnerKey',
              '本机管理密钥（>= 32 位，配对网页审批用）',
              secret: true,
              helper: '网页/手机浏览器审批配对时输入的管理密码；至少 32 位字符，建议点右侧骰子随机生成',
              extraSuffix: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: '随机生成 64 位管理密钥',
                    onPressed: saving
                        ? null
                        : () => _fillRandomSecret(context, 'hostOwnerKey', 32),
                    icon: const Icon(Icons.casino_outlined, size: 18),
                  ),
                  IconButton(
                    tooltip: '复制管理密钥',
                    onPressed: () =>
                        _copyField(context, 'hostOwnerKey', '本机管理密钥'),
                    icon: const Icon(Icons.copy_outlined, size: 18),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _field(
              'hostAccessKey',
              '入口网关鉴权密钥（可选，非空时校验 X-Relay-Access-Key）',
              secret: true,
              helper: '反代入口额外校验头 X-Relay-Access-Key；留空不校验，开放公网反代时建议生成',
              extraSuffix: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: '随机生成访问密钥',
                    onPressed: saving
                        ? null
                        : () => _fillRandomSecret(context, 'hostAccessKey', 24),
                    icon: const Icon(Icons.casino_outlined, size: 18),
                  ),
                  IconButton(
                    tooltip: '复制访问密钥',
                    onPressed: () =>
                        _copyField(context, 'hostAccessKey', '入口访问密钥'),
                    icon: const Icon(Icons.copy_outlined, size: 18),
                  ),
                ],
              ),
            ),
            const Divider(height: 24),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('启用 EasyTier P2P 打洞发布（--no-tun 免虚拟网卡）'),
              subtitle: Text('状态：${etStatus.summary}'),
              value: hostP2pEnabled,
              onChanged: saving ? null : onHostP2pEnabledChanged,
            ),
            if (hostP2pEnabled) ...[
              _responsiveRow([
                _field(
                  'hostNodeName',
                  '本机节点名',
                  hint: 'desktop-host',
                  helper: '在 P2P 网络中显示的设备名称（建议使用英文/数字/连字符）',
                ),
                _field(
                  'hostP2pVirtualIp',
                  '本机虚拟 IP',
                  hint: '10.144.144.20',
                  helper: '本机在 EasyTier 虚拟局域网内的 IP；避免与主服务器 .10 冲突，默认 .20',
                ),
              ]),
              const SizedBox(height: 12),
              _responsiveRow([
                _field(
                  'hostP2pPeerUrl',
                  'EasyTier 公网引导节点',
                  hint: 'wss://livekit.acgzjd.cn:443/et-ws',
                  helper: '帮助跨 NAT 握手的中继引导地址（如 wss://公网域名:443/et-ws）',
                ),
                _field(
                  'hostP2pNetworkName',
                  'P2P 网络名称',
                  hint: 'hfut-classroom-p2p',
                  helper: '同一组网内所有设备（本机与手机/客户端）需填写相同名称',
                ),
              ]),
              const SizedBox(height: 12),
              _field(
                'hostP2pSecret',
                'P2P 网络密钥（与客户端保持一致）',
                secret: true,
                helper: '加密通道与准入密钥，仅知晓该密钥的设备可加入组网；须与客户端保持一致',
                extraSuffix: IconButton(
                  tooltip: '随机生成网络密钥',
                  onPressed: saving
                      ? null
                      : () => _fillRandomSecret(context, 'hostP2pSecret', 16),
                  icon: const Icon(Icons.casino_outlined, size: 18),
                ),
              ),
            ],
            const Divider(height: 24),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('启用 frp 公网代理发布（frpc -> 公网 frps）'),
              subtitle: Text('状态：${frpStatus.summary}'),
              value: hostFrpEnabled,
              onChanged: saving ? null : onHostFrpEnabledChanged,
            ),
            if (hostFrpEnabled) ...[
              _responsiveRow([
                _field(
                  'hostFrpServer',
                  'frps 服务器地址',
                  hint: '47.104.217.206',
                  helper: '运行 frps 的公网云服务器 IP 或域名',
                ),
                _field(
                  'hostFrpPort',
                  'frps 端口',
                  hint: '7000',
                  helper: 'frps 服务端控制端口，通常为 7000',
                ),
                _field(
                  'hostFrpRemotePort',
                  '远端映射端口',
                  hint: '18765',
                  helper: '公网服务器上对外转发的 TCP 端口，需与公网 Nginx 上游一致',
                ),
              ]),
              const SizedBox(height: 12),
              _responsiveRow([
                _field(
                  'hostFrpToken',
                  'frps Auth Token',
                  secret: true,
                  helper: '与公网 frps.toml 中 auth.token 保持完全一致',
                ),
                _field(
                  'frpcPath',
                  'frpc 可执行路径（留空自动查找）',
                  helper: '需使用官方 frpc 程序；留空时自动从应用目录或系统 PATH 查找',
                  extraSuffix: IconButton(
                    tooltip: '选择 frpc',
                    onPressed: saving
                        ? null
                        : () => _pickExecutable(context, 'frpcPath'),
                    icon: const Icon(Icons.folder_open, size: 18),
                  ),
                ),
              ]),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton.icon(
                  onPressed: (!secretsReady || host.busy || saving)
                      ? null
                      : () => guarded(context, () async {
                          if (running) {
                            await host.stopHost();
                            if (context.mounted) toast(context, '已停止本机中继主机');
                          } else {
                            await onSaveAndStart();
                            if (context.mounted) toast(context, '本机中继主机已启动');
                          }
                        }),
                  icon: host.busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          running
                              ? Icons.stop_circle_outlined
                              : Icons.play_arrow,
                          size: 18,
                        ),
                  label: Text(running ? '停止本机主机' : '保存并启动本机主机'),
                ),
                if (!running)
                  FilledButton.tonalIcon(
                    onPressed: (!secretsReady || host.busy || saving)
                        ? null
                        : () => guarded(context, () async {
                            await app.startHostQuick();
                            onSettingsReloaded?.call();
                            if (context.mounted) {
                              toast(context, '主机已开启，点「生成配对码」邀请其他设备');
                            }
                          }),
                    icon: const Icon(Icons.bolt, size: 18),
                    label: const Text('一键开启主机'),
                  ),
                if (running)
                  FilledButton.tonalIcon(
                    onPressed: saving
                        ? null
                        : () => showCreatePairCode(context, app),
                    icon: const Icon(Icons.pin_outlined, size: 18),
                    label: const Text('生成配对码'),
                  ),
                OutlinedButton.icon(
                  onPressed: saving
                      ? null
                      : () => guarded(
                          context,
                          () => _showMobilePairQrDialog(context),
                        ),
                  icon: const Icon(Icons.qr_code_2, size: 18),
                  label: const Text('手机扫码配对'),
                ),
                OutlinedButton.icon(
                  onPressed: () => guarded(context, () async {
                    final n = await host.syncCourseHelperAccounts();
                    if (context.mounted) {
                      toast(context, '已同步 $n 个学习通/雨课堂账号到本机中继');
                    }
                  }),
                  icon: const Icon(Icons.sync, size: 18),
                  label: const Text('同步助手账号'),
                ),
                OutlinedButton.icon(
                  onPressed: running && hostP2pEnabled
                      ? () => guarded(context, () async {
                          await host.refreshTunnelStatus();
                          if (context.mounted) toast(context, '已刷新主机 P2P 节点状态');
                        })
                      : null,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('刷新对端状态'),
                ),
                OutlinedButton.icon(
                  onPressed: () =>
                      guarded(context, () => _showExportDialog(context)),
                  icon: const Icon(Icons.ios_share_outlined, size: 18),
                  label: const Text('导出连接口令'),
                ),
                OutlinedButton.icon(
                  onPressed: running
                      ? () => guarded(context, () async {
                          final tok = await host.issueLocalDeviceToken();
                          if (tok == null || !context.mounted) return;
                          await Clipboard.setData(ClipboardData(text: tok));
                          if (context.mounted) {
                            toast(context, '已生成一次性设备 Token 并复制到剪贴板');
                          }
                        })
                      : null,
                  icon: const Icon(Icons.vpn_key_outlined, size: 18),
                  label: const Text('生成设备 Token'),
                ),
                TextButton.icon(
                  onPressed: () => showTunnelStatusDialog(
                    context,
                    title: '本机主机隧道与日志',
                    status: etStatus,
                    secondaryStatus: frpStatus,
                    secondaryTitle: 'frpc 公网隧道',
                  ),
                  icon: const Icon(Icons.article_outlined, size: 18),
                  label: const Text('查看隧道日志'),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
