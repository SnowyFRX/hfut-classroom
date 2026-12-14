import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../app_controller.dart';
import '../course_helper/widgets/scan.dart';
import '../models/settings.dart';
import '../models/live_playback.dart';
import '../relay/tunnel_models.dart';
import '../services/desktop_host_service.dart';
import '../services/mobile_services.dart';
import '../services/platform_support.dart';
import 'common.dart';
import 'desktop_host_section.dart';
import 'pair_code_dialogs.dart';
import '../services/quick_connect.dart';
import 'relay_dialogs.dart';
import 'relay_push_section.dart';
import 'appearance_section.dart';
import 'phone_ui.dart';

class SettingsPage extends StatefulWidget {
  final AppController app;
  const SettingsPage({super.key, required this.app});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final fields = <String, TextEditingController>{};
  final visibleSecrets = <String>{};
  bool external = false;
  bool saving = false;
  bool secretsReady = false;
  bool policyEdited = false;
  bool hostAutoStart = false;
  bool hostP2pEnabled = true;
  bool hostFrpEnabled = false;
  late AppSettings lastSettings;
  late LivePlaybackStrategy liveStrategy;
  late LiveTransport liveTransport;
  late RelayConnectionMode _netMode;
  @override
  void initState() {
    super.initState();
    final s = widget.app.settings;
    lastSettings = s;
    liveStrategy = s.liveStrategy;
    liveTransport = s.liveTransport;
    external = s.external;
    _netMode = s.relayMode;
    hostAutoStart = s.hostAutoStart;
    hostP2pEnabled = s.hostP2pEnabled;
    hostFrpEnabled = s.hostFrpEnabled;
    final values = s.toJson();
    for (final key in [
      'liveBase',
      'casBase',
      'ssoService',
      'externalHost',
      'relayBase',
      'easytierCorePath',
      'easytierCliPath',
      'frpcPath',
      'p2pPeerUrl',
      'p2pNetworkName',
      'p2pTargetVirtualIp',
      'p2pTargetPort',
      'p2pLocalPort',
      'hostPort',
      'hostPublicUrl',
      'hostFrpServer',
      'hostFrpPort',
      'hostFrpRemotePort',
      'hostP2pPeerUrl',
      'hostP2pNetworkName',
      'hostP2pVirtualIp',
      'hostNodeName',
      'downloadDirectory',
      'ffmpegPath',
      'ffprobePath',
      'cloudflaredPath',
      'asrBase',
      'asrModel',
      'asrLanguage',
      'audioTargetMb',
      'qrCooldown',
    ]) {
      fields[key] = TextEditingController(text: '${values[key]}');
    }
    for (final secretKey in [
      'asrKey',
      'relayAccessKey',
      'p2pSecret',
      'hostOwnerKey',
      'hostAccessKey',
      'hostP2pSecret',
      'hostFrpToken',
    ]) {
      fields[secretKey] = TextEditingController();
    }
    _loadSecrets();
  }

  @override
  void didUpdateWidget(SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(lastSettings, widget.app.settings)) {
      if (!policyEdited) {
        liveStrategy = widget.app.settings.liveStrategy;
        liveTransport = widget.app.settings.liveTransport;
      }
      lastSettings = widget.app.settings;
    }
  }

  Future<void> _loadSecrets() async {
    final s = widget.app.storage;
    final loaded = await Future.wait([
      s.secret('dashscope_key'),
      s.secret('relay_access_key'),
      s.secret('p2p_network_secret'),
      s.secret(DesktopRelayHostService.ownerKeySecret),
      s.secret(DesktopRelayHostService.accessKeySecret),
      s.secret(DesktopRelayHostService.p2pSecretKey),
      s.secret(DesktopRelayHostService.frpTokenSecret),
    ]);
    if (!mounted) return;
    setState(() {
      fields['asrKey']!.text = loaded[0];
      fields['relayAccessKey']!.text = loaded[1];
      fields['p2pSecret']!.text = loaded[2];
      fields['hostOwnerKey']!.text = loaded[3];
      fields['hostAccessKey']!.text = loaded[4];
      fields['hostP2pSecret']!.text = loaded[5];
      fields['hostFrpToken']!.text = loaded[6];
      secretsReady = true;
    });
  }

  Future<void> _importLegacy() async {
    final home =
        Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
    if (home == null) throw StateError('无法定位原版转写设置。');
    final file = File(p.join(home, '.video_transcriber', 'config.json'));
    if (!await file.exists()) throw StateError('未找到原版转写设置。');
    final data = jsonDecode(await file.readAsString()) as Map;
    if (!mounted) return;
    setState(() {
      if (data['api_key'] is String) fields['asrKey']!.text = data['api_key'];
      if (data['cloudflared_path'] is String) {
        fields['cloudflaredPath']!.text = data['cloudflared_path'];
      }
      if (data['target_mb'] != null) {
        fields['audioTargetMb']!.text = '${data['target_mb']}';
      }
    });
    toast(context, '原版转写设置已导入，点击保存后生效。');
  }

  @override
  void dispose() {
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  void _switchNetMode(RelayConnectionMode mode) {
    setState(() {
      _netMode = mode;
      switch (mode) {
        case RelayConnectionMode.direct:
          external = false;
          fields['relayBase']!.clear();
        case RelayConnectionMode.relayHttps:
          external = false;
        case RelayConnectionMode.relayP2p:
          external = false;
        case RelayConnectionMode.externalLegacy:
          external = true;
          fields['relayBase']!.clear();
      }
    });
  }

  /// 配对码连接会直接改写设置，完成后把表单同步为最新值
  void _reloadFromSettings() {
    final s = widget.app.settings;
    final values = s.toJson();
    setState(() {
      _netMode = s.relayMode;
      external = s.external;
      hostAutoStart = s.hostAutoStart;
      hostP2pEnabled = s.hostP2pEnabled;
      hostFrpEnabled = s.hostFrpEnabled;
      lastSettings = s;
      for (final entry in fields.entries) {
        if (values.containsKey(entry.key)) {
          entry.value.text = '${values[entry.key]}';
        }
      }
    });
    _loadSecrets();
  }

  Future<void> _scanHostQrPair() async {
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => const ScanPage(
          title: '扫主机二维码配对',
          hint: '请扫描桌面胖客户端「本机中继主机 → 手机扫码配对」中的二维码',
        ),
      ),
    );
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    await guarded(context, () => _applyShareBundle(raw, fromQr: true));
  }

  Future<void> _importShareBundleDialog() async {
    final raw = await showDialog<String>(
      context: context,
      useRootNavigator: false,
      builder: (_) => const _TextPromptDialog(
        title: '导入中继连接口令',
        width: 460,
        maxLines: 4,
        labelText: '粘贴以 hfut-relay://v1/ 开头的连接或配对口令（含设备凭证时自动上线）',
        hintText: 'hfut-relay://v1/...',
        confirmLabel: '解析填入',
      ),
    );
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    await guarded(context, () => _applyShareBundle(raw, fromQr: false));
  }

  Future<void> _applyShareBundle(String raw, {required bool fromQr}) async {
    final trimmed = raw.trim();
    final bundle = RelayShareBundle.tryParse(trimmed);
    if (bundle == null) {
      final uri = Uri.tryParse(trimmed);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          RegExp(r'^/pair/[a-f0-9]{32}$').hasMatch(uri.path)) {
        toast(context, '检测到中继网页审批链接，请使用浏览器打开并输入主机管理密钥完成批准');
        return;
      }
      toast(context, '未识别到有效的配对二维码或连接口令（应以 hfut-relay://v1/ 开头）', error: true);
      return;
    }

    setState(() {
      if (bundle.relayUrl.isNotEmpty) {
        fields['relayBase']!.text = bundle.relayUrl;
      }
      if (bundle.accessKey.isNotEmpty) {
        fields['relayAccessKey']!.text = bundle.accessKey;
      }
      if (bundle.p2pPeerUrl.isNotEmpty) {
        fields['p2pPeerUrl']!.text = bundle.p2pPeerUrl;
      }
      if (bundle.p2pNetworkName.isNotEmpty) {
        fields['p2pNetworkName']!.text = bundle.p2pNetworkName;
      }
      if (bundle.p2pNetworkSecret.isNotEmpty) {
        fields['p2pSecret']!.text = bundle.p2pNetworkSecret;
      }
      if (bundle.p2pTargetVirtualIp.isNotEmpty) {
        fields['p2pTargetVirtualIp']!.text = bundle.p2pTargetVirtualIp;
      }
      fields['p2pTargetPort']!.text = '${bundle.p2pTargetPort}';

      if (AppPlatform.mobile && bundle.relayUrl.isNotEmpty) {
        _netMode = RelayConnectionMode.relayHttps;
      } else if (bundle.mode == 'p2p' ||
          (_netMode == RelayConnectionMode.relayP2p &&
              bundle.p2pNetworkName.isNotEmpty)) {
        _netMode = RelayConnectionMode.relayP2p;
      } else if (bundle.relayUrl.isNotEmpty) {
        _netMode = RelayConnectionMode.relayHttps;
      } else if (bundle.p2pNetworkName.isNotEmpty) {
        _netMode = RelayConnectionMode.relayP2p;
      }
      external = false;
    });

    if (!bundle.hasDeviceToken) {
      toast(context, '已填入连接参数，点击「保存设置」后生效');
      return;
    }

    await _persistSettings(showToast: false);
    if (!mounted) return;
    final origin = widget.app.settings.effectiveRelayBase;
    if (!widget.app.settings.usingRelay || origin.isEmpty) {
      await widget.app.storage.setSecret('relay_token', bundle.deviceToken);
      if (mounted) {
        toast(context, '已保存设备凭证，但口令缺少有效的中继地址，请补充后保存', error: true);
      }
      return;
    }

    try {
      await widget.app.connectRelay(bundle.deviceToken, origin);
      if (!mounted) return;
      toast(context, fromQr ? '扫码配对成功！已自动保存配置并连接中继主机' : '配对成功！已自动保存配置并连接中继主机');
    } catch (e) {
      await widget.app.storage.setSecret('relay_token', bundle.deviceToken);
      if (!mounted) return;
      if (AppPlatform.mobile &&
          widget.app.settings.relayMode == RelayConnectionMode.relayP2p) {
        toast(
          context,
          '已保存 P2P 参数与设备凭证；移动端需先在本机建立 EasyTier 映射后生效，或让桌面主机开启公网 HTTPS 发布。',
          error: true,
        );
      } else {
        toast(
          context,
          '已保存配置与设备凭证，但连接中继失败：请确认主机运行中且网络畅通后点击顶部刷新重试（$e）',
          error: true,
        );
      }
    }
  }

  Future<void> _enterDeviceTokenDialog() async {
    if (!widget.app.settings.usingRelay) {
      toast(context, '请先切换为中继模式并点击「保存设置」。', error: true);
      return;
    }
    final token = await showDialog<String>(
      context: context,
      useRootNavigator: false,
      builder: (_) => const _TextPromptDialog(
        title: '手动填入中继设备 Token',
        width: 420,
        labelText: '设备 Token',
        hintText: '在主机端点击「生成设备 Token」复制后粘贴此处',
        confirmLabel: '连接',
      ),
    );
    if (token == null || token.isEmpty || !mounted) return;
    await guarded(context, () async {
      await widget.app.connectRelay(
        token,
        widget.app.settings.effectiveRelayBase,
      );
      if (mounted) toast(context, '已使用设备 Token 连接中继');
    });
  }

  String value(String key) => fields[key]!.text.trim();
  Widget field(
    String key,
    String label, {
    bool secret = false,
    String? hint,
    String? helper,
    Widget? extraSuffix,
  }) => TextField(
    controller: fields[key],
    obscureText: secret && !visibleSecrets.contains(key),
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
                    tooltip: visibleSecrets.contains(key) ? '隐藏内容' : '显示内容',
                    onPressed: () => setState(() {
                      if (!visibleSecrets.add(key)) visibleSecrets.remove(key);
                    }),
                    icon: Icon(
                      visibleSecrets.contains(key)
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
  Widget row(List<Widget> children) => LayoutBuilder(
    builder: (_, bounds) => bounds.maxWidth < 540
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children.indexed
                .expand((e) => [if (e.$1 > 0) const SizedBox(height: 14), e.$2])
                .toList(),
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children.indexed
                .expand(
                  (e) => [
                    if (e.$1 > 0) SizedBox(width: 14),
                    Expanded(child: e.$2),
                  ],
                )
                .toList(),
          ),
  );
  Widget section(String title, IconData icon, List<Widget> children) => Padding(
    padding: EdgeInsets.only(bottom: 16),
    child: phoneLayout(context)
        ? Material(
            color: context.palette.panel,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              key: ValueKey('phone-settings-$title'),
              initiallyExpanded: title == '外观',
              maintainState: true,
              shape: const Border(),
              collapsedShape: const Border(),
              leading: Icon(icon, size: 21),
              title: Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: children.indexed
                  .expand(
                    (e) => [if (e.$1 > 0) const SizedBox(height: 16), e.$2],
                  )
                  .toList(),
            ),
          )
        : Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, color: context.palette.accent, size: 20),
                    SizedBox(width: 10),
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                SizedBox(height: 20),
                ...children.indexed.expand(
                  (e) => [if (e.$1 > 0) SizedBox(height: 16), e.$2],
                ),
              ],
            ),
          ),
  );
  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(
        child: ListView(
          children: [
            const Padding(
              padding: EdgeInsets.only(bottom: 14),
              child: SettingGuideCard(
                title: '设置向导',
                lines: [
                  '• 「外观」和「启动时自动登录」修改后立即生效；其余设置更改后请点击右下角「保存设置」。',
                  '• 所有密钥均加密保存在系统安全存储中，点击输入框右侧眼睛图标可临时查看明文。',
                ],
              ),
            ),
            section('外观', Icons.palette_outlined, [
              AppearanceSection(app: widget.app),
            ]),
            section('登录', Icons.person_outline, [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启动时自动登录'),
                subtitle: const Text('优先恢复会话；保存过密码时可自动重新登录。'),
                value: widget.app.automaticLogin,
                onChanged: (v) =>
                    guarded(context, () => widget.app.setAutomaticLogin(v)),
              ),
              const SettingGuideCard(
                title: '登录与会话恢复说明',
                lines: [
                  '• 校园网直连：优先恢复上次学校会话，过期且已记住密码时自动重新登录（如遇图形验证码/短信会弹窗提示）。',
                  '• 中继 / P2P 模式：自动使用已配对的设备凭证恢复接入，无需在客户端重复输入学校账号密码。',
                ],
              ),
            ]),
            section('直播播放策略', Icons.speed, [
              row([
                DropdownButtonFormField<LivePlaybackStrategy>(
                  key: ValueKey(liveStrategy),
                  initialValue: liveStrategy,
                  decoration: InputDecoration(labelText: '默认策略'),
                  items: LivePlaybackStrategy.values
                      .map(
                        (s) => DropdownMenuItem(value: s, child: Text(s.label)),
                      )
                      .toList(),
                  onChanged: saving
                      ? null
                      : (s) => setState(() {
                          liveStrategy = s!;
                          policyEdited = true;
                        }),
                ),
                DropdownButtonFormField<LiveTransport>(
                  key: ValueKey(liveTransport),
                  initialValue: liveTransport,
                  decoration: InputDecoration(labelText: '直播协议'),
                  items: LiveTransport.values
                      .map(
                        (s) => DropdownMenuItem(value: s, child: Text(s.label)),
                      )
                      .toList(),
                  onChanged: saving
                      ? null
                      : (s) => setState(() {
                          liveTransport = s!;
                          policyEdited = true;
                        }),
                ),
              ]),
              SettingGuideCard(
                title: '播放策略与协议选型说明',
                lines: [
                  liveStrategy.description,
                  '• 直播协议推荐保持「自动」：校园网直连优先低延迟 RTMP/FLV，中继模式自动切换兼容代理的 HLS。',
                  AppPlatform.desktop
                      ? '• 保存后会重连当前正在播放的内置直播；独立窗口可单独调节，回放不受影响。HLS 分片及源站延时无法仅靠客户端消除。'
                      : '• 保存后会重连当前直播；回放不受影响。HLS 分片及服务器推流延时属源端特性，无法仅靠客户端消除。',
                ],
              ),
            ]),
            section('连接学校平台', Icons.lan_outlined, [
              SettingGuideCard(
                icon: Icons.pin_outlined,
                title: '配对码连接（推荐）',
                lines: const [
                  '• 新设备：点「输入配对码」，填入 8 位码，线路、密钥和设备凭据会自动配置，P2P 打不通时自动改走公网 HTTPS。',
                  '• 已连接的设备或主机电脑：点「生成配对码」，10 分钟内有效，只能用一次。',
                  '• 连不上时点「连接诊断」，逐项检查网络、隧道、中继和学校账号。',
                ],
                footer: Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: saving
                          ? null
                          : () async {
                              final ok = await showEnterPairCode(
                                context,
                                widget.app,
                              );
                              if (ok && mounted) _reloadFromSettings();
                            },
                      icon: const Icon(Icons.pin_outlined, size: 18),
                      label: const Text('输入配对码'),
                    ),
                    AnimatedBuilder(
                      animation: Listenable.merge([
                        widget.app,
                        widget.app.desktopHost,
                      ]),
                      builder: (context, _) => FilledButton.tonalIcon(
                        onPressed: saving || !widget.app.canCreatePairCode
                            ? null
                            : () => showCreatePairCode(context, widget.app),
                        icon: const Icon(Icons.share_outlined, size: 18),
                        label: const Text('生成配对码'),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () =>
                          showConnectionDiagnostics(context, widget.app),
                      icon: const Icon(Icons.troubleshoot, size: 18),
                      label: const Text('连接诊断'),
                    ),
                    OutlinedButton.icon(
                      onPressed: saving
                          ? null
                          : () => guarded(context, _scanHostQrPair),
                      icon: const Icon(Icons.qr_code_2, size: 18),
                      label: const Text('扫主机二维码'),
                    ),
                    OutlinedButton.icon(
                      onPressed: saving ? null : _importShareBundleDialog,
                      icon: const Icon(Icons.qr_code_scanner, size: 18),
                      label: const Text('导入连接口令'),
                    ),
                  ],
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('校园网直连'),
                    selected: _netMode == RelayConnectionMode.direct,
                    onSelected: saving
                        ? null
                        : (_) => _switchNetMode(RelayConnectionMode.direct),
                  ),
                  ChoiceChip(
                    label: const Text('公网 HTTPS (frp)'),
                    selected: _netMode == RelayConnectionMode.relayHttps,
                    onSelected: saving
                        ? null
                        : (_) => _switchNetMode(RelayConnectionMode.relayHttps),
                  ),
                  ChoiceChip(
                    label: const Text('P2P 打洞 (EasyTier)'),
                    selected: _netMode == RelayConnectionMode.relayP2p,
                    onSelected: saving
                        ? null
                        : (_) => _switchNetMode(RelayConnectionMode.relayP2p),
                  ),
                  ChoiceChip(
                    label: const Text('外网映射（兼容）'),
                    selected: _netMode == RelayConnectionMode.externalLegacy,
                    onSelected: saving
                        ? null
                        : (_) => _switchNetMode(
                            RelayConnectionMode.externalLegacy,
                          ),
                  ),
                ],
              ),
              SettingGuideCard(
                title: switch (_netMode) {
                  RelayConnectionMode.direct => '当前模式：校园网直连',
                  RelayConnectionMode.relayHttps => '当前模式：公网 HTTPS (frp)',
                  RelayConnectionMode.relayP2p => '当前模式：P2P 打洞 (EasyTier)',
                  RelayConnectionMode.externalLegacy => '当前模式：外网映射（兼容）',
                },
                lines: [
                  switch (_netMode) {
                    RelayConnectionMode.direct =>
                      '身处学校内网或已连校内 VPN 时选此项，延迟最低、无需额外中转服务。',
                    RelayConnectionMode.relayHttps =>
                      '在外网使用手机或笔记本时首选：通过公网 HTTPS（frp 反代至校园网 Linux 或桌面胖客户端主机）访问课程、转写与助手。',
                    RelayConnectionMode.relayP2p =>
                      '客户端与校园网主机之间通过 EasyTier（--no-tun）加密直连，免公网流量费；移动端通常更推荐公网 HTTPS。',
                    RelayConnectionMode.externalLegacy =>
                      '仅保留用于兼容旧版外网固定端口反代方案。',
                  },
                  if (_netMode == RelayConnectionMode.relayHttps ||
                      _netMode == RelayConnectionMode.relayP2p)
                    '手动连接步骤：1. 填写下方参数并点击底部「保存设置」→ 2. 点击「扫码配对」（网页输入主机管理密钥批准）或「填入设备 Token」。',
                ],
              ),
              if (_netMode == RelayConnectionMode.relayHttps) ...[
                field(
                  'relayBase',
                  '中继 HTTPS 地址',
                  hint: 'https://livekit.acgzjd.cn',
                  helper: '中继服务器对外的 HTTPS 根地址（不含末尾斜杠或接口路径）',
                ),
                field(
                  'relayAccessKey',
                  '入口网关访问密钥（可选，X-Relay-Access-Key）',
                  secret: true,
                  helper: '若入口反代网关开启了访问密钥校验则须填写；扫主机配对码时会自动填入',
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: widget.app.settings.usingRelay
                          ? () => showRelayPair(context, widget.app)
                          : () => toast(context, '请先填写中继地址并点击「保存设置」。'),
                      icon: const Icon(Icons.qr_code_2_outlined, size: 18),
                      label: const Text('扫码配对'),
                    ),
                    OutlinedButton.icon(
                      onPressed: widget.app.settings.usingRelay
                          ? _enterDeviceTokenDialog
                          : () => toast(context, '请先填写中继地址并点击「保存设置」。'),
                      icon: const Icon(Icons.vpn_key_outlined, size: 18),
                      label: const Text('填入设备 Token'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: widget.app.settings.usingRelay
                          ? () => showRelayJobs(context, widget.app)
                          : () => toast(context, '请先填写中继地址并点击「保存设置」。'),
                      icon: const Icon(Icons.tune, size: 18),
                      label: const Text('中继控制面板'),
                    ),
                  ],
                ),
              ],
              if (_netMode == RelayConnectionMode.relayP2p) ...[
                AnimatedBuilder(
                  animation: widget.app,
                  builder: (context, _) {
                    final st = widget.app.clientP2pStatus;
                    final p = context.palette;
                    final color = st.hasDirectP2p
                        ? p.successColor
                        : (st.state == 'error' ? p.errorColor : p.accent);
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: color.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'P2P 状态：${st.summary}（本地入口 127.0.0.1:${value('p2pLocalPort').isEmpty ? '18766' : value('p2pLocalPort')}）',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: color,
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () => guarded(
                              context,
                              () => widget.app.refreshClientP2pStatus(),
                            ),
                            icon: const Icon(Icons.refresh, size: 16),
                            label: const Text('刷新打洞'),
                          ),
                          TextButton.icon(
                            onPressed: () => showTunnelStatusDialog(
                              context,
                              title: '客户端 P2P 隧道状态与日志',
                              status: st,
                            ),
                            icon: const Icon(Icons.article_outlined, size: 16),
                            label: const Text('查看日志'),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                row([
                  field(
                    'p2pPeerUrl',
                    '公网引导节点',
                    hint: 'wss://livekit.acgzjd.cn:443/et-ws',
                    helper: '帮助两端穿透 NAT 握手的 EasyTier 引导节点地址',
                  ),
                  field(
                    'p2pNetworkName',
                    'P2P 网络名称',
                    hint: 'hfut-classroom-p2p',
                    helper: '须与服务端（Linux 或桌面主机）配置的网络名称一致',
                  ),
                ]),
                field(
                  'p2pSecret',
                  'P2P 网络密钥',
                  secret: true,
                  helper: '加入该 P2P 虚拟网络的密码；须与服务端保持一致',
                ),
                row([
                  field(
                    'p2pTargetVirtualIp',
                    '服务端虚拟 IP',
                    hint: '10.144.144.10（Linux）/ 10.144.144.20（桌面）',
                    helper: '服务端在 EasyTier 虚拟网络内的 IP（Linux .10 / 桌面 .20）',
                  ),
                  field(
                    'p2pTargetPort',
                    '服务端端口',
                    hint: '8765',
                    helper: '服务端中继监听端口（默认 8765）',
                  ),
                  field(
                    'p2pLocalPort',
                    '本地映射端口',
                    hint: '18766',
                    helper: '本机映射出 http://127.0.0.1:该端口 供 App 访问',
                  ),
                ]),
                field(
                  'relayAccessKey',
                  '入口网关访问密钥（可选）',
                  secret: true,
                  helper: '若远端中继配置了访问密钥则须填写；否则留空',
                ),
                if (AppPlatform.desktop)
                  row([
                    field(
                      'easytierCorePath',
                      'easytier-core 路径（留空自动查找）',
                      helper: '留空时自动从应用目录或系统 PATH 查找',
                      extraSuffix: IconButton(
                        tooltip: '选择 easytier-core',
                        onPressed: saving
                            ? null
                            : () => guarded(context, () async {
                                final picked = await FilePicker.platform
                                    .pickFiles();
                                final path = picked?.files.single.path;
                                if (path != null) {
                                  fields['easytierCorePath']!.text = path;
                                }
                              }),
                        icon: const Icon(Icons.folder_open, size: 18),
                      ),
                    ),
                    field(
                      'easytierCliPath',
                      'easytier-cli 路径（留空自动查找）',
                      helper: '留空时自动从应用目录或系统 PATH 查找',
                      extraSuffix: IconButton(
                        tooltip: '选择 easytier-cli',
                        onPressed: saving
                            ? null
                            : () => guarded(context, () async {
                                final picked = await FilePicker.platform
                                    .pickFiles();
                                final path = picked?.files.single.path;
                                if (path != null) {
                                  fields['easytierCliPath']!.text = path;
                                }
                              }),
                        icon: const Icon(Icons.folder_open, size: 18),
                      ),
                    ),
                  ]),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: widget.app.settings.usingRelay
                          ? () => showRelayPair(context, widget.app)
                          : () => toast(context, '请先保存 P2P 设置等待隧道建立。'),
                      icon: const Icon(Icons.qr_code_2_outlined, size: 18),
                      label: const Text('扫码配对'),
                    ),
                    OutlinedButton.icon(
                      onPressed: widget.app.settings.usingRelay
                          ? _enterDeviceTokenDialog
                          : () => toast(context, '请先保存 P2P 设置。'),
                      icon: const Icon(Icons.vpn_key_outlined, size: 18),
                      label: const Text('填入设备 Token'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: widget.app.settings.usingRelay
                          ? () => showRelayJobs(context, widget.app)
                          : () => toast(context, '请先保存 P2P 设置。'),
                      icon: const Icon(Icons.tune, size: 18),
                      label: const Text('中继控制面板'),
                    ),
                  ],
                ),
              ],
              if (_netMode == RelayConnectionMode.externalLegacy)
                field(
                  'externalHost',
                  '外网代理主机（不含协议和端口）',
                  helper: '仅填写主机域名或 IP，不含 https:// 与端口号',
                ),
              Text(
                '学校平台基础地址（默认已适配合工大，仅校方更换系统域名时才需调整）',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: context.palette.mutedText,
                ),
              ),
              row([
                field(
                  'casBase',
                  'CAS 地址',
                  helper: '统一身份认证根地址，默认 https://cas.hfut.edu.cn',
                ),
                field('liveBase', '直播系统地址', helper: '校内智慧教室直播平台根地址'),
              ]),
              field(
                'ssoService',
                'SSO service 地址',
                helper: '直播平台单点登录回调地址（CAS service 参数）',
              ),
            ]),
            if (AppPlatform.desktop)
              section('本机中继主机（胖客户端模式）', Icons.hub_outlined, [
                DesktopHostSection(
                  app: widget.app,
                  fields: fields,
                  visibleSecrets: visibleSecrets,
                  onToggleSecretChanged: () => setState(() {}),
                  saving: saving,
                  secretsReady: secretsReady,
                  hostAutoStart: hostAutoStart,
                  hostP2pEnabled: hostP2pEnabled,
                  hostFrpEnabled: hostFrpEnabled,
                  onHostAutoStartChanged: (v) =>
                      setState(() => hostAutoStart = v),
                  onHostP2pEnabledChanged: (v) =>
                      setState(() => hostP2pEnabled = v),
                  onHostFrpEnabledChanged: (v) =>
                      setState(() => hostFrpEnabled = v),
                  onSaveAndStart: () async {
                    await _persistSettings(showToast: false);
                    await widget.app.desktopHost.startHost(widget.app.settings);
                  },
                  onSettingsReloaded: _reloadFromSettings,
                ),
              ]),
            section('中继消息推送', Icons.notifications_active_outlined, [
              if (Platform.isAndroid) const _AndroidKeepAliveBar(),
              RelayPushSection(
                service: widget.app.relayPush,
                connectedToRelay:
                    widget.app.settings.usingRelay && widget.app.connected,
                phoneLayout: phoneLayout(context),
              ),
            ]),
            section('下载与媒体处理', Icons.download_outlined, [
              SettingGuideCard(
                title: '录制下载与音视频处理说明',
                lines: [
                  AppPlatform.mobile
                      ? '• 移动端文件先保存在应用沙盒内，完成后可从「下载与转写」任务记录导出到手机文件夹。'
                      : '• 课程回放与转写文稿将按课程名分类保存至下方设定的下载目录。',
                  if (!AppPlatform.mobile)
                    '• 合并直播流与抽取压缩音频依赖 FFmpeg / FFprobe，保持默认值会从系统 PATH 自动查找。',
                  '• 「音频目标大小」用于控制提交云端语音转写前抽取压缩后的单文件大小，推荐保持 50 MB。',
                ],
              ),
              if (!AppPlatform.mobile) ...[
                Row(
                  children: [
                    Expanded(
                      child: field(
                        'downloadDirectory',
                        '下载目录',
                        helper: '回放录像与转写成果存放目录',
                      ),
                    ),
                    SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: () => guarded(context, () async {
                        final directory = await FilePicker.platform
                            .getDirectoryPath();
                        if (directory != null) {
                          fields['downloadDirectory']!.text = directory;
                        }
                      }),
                      icon: Icon(Icons.folder_open, size: 18),
                      label: Text('选择'),
                    ),
                  ],
                ),
                row([
                  field(
                    'ffmpegPath',
                    'FFmpeg 路径',
                    helper: '留默认名称 ffmpeg 表示从 PATH 查找，或填绝对路径',
                  ),
                  field(
                    'ffprobePath',
                    'FFprobe 路径',
                    helper: '用于探测媒体时长与编码信息，通常与 FFmpeg 同目录',
                  ),
                ]),
              ],
              field(
                'audioTargetMb',
                '音频目标大小（MB，1–2000）',
                helper: '转写前抽取压缩的音频体积上限，建议 50 MB，过大可能增加上传等待时间',
              ),
            ]),
            section('课堂转写', Icons.subtitles_outlined, [
              if (!AppPlatform.mobile)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => guarded(context, _importLegacy),
                    icon: Icon(Icons.settings_backup_restore, size: 18),
                    label: Text('导入原版转写设置'),
                  ),
                ),
              SettingGuideCard(
                title: 'AI 课堂语音转写配置指南',
                lines: [
                  '1. 前往阿里云百炼控制台（dashscope.aliyuncs.com）开通语音识别并创建 API Key（以 sk- 开头）。',
                  '2. 识别模型默认 fun-asr；语言提示填 zh（中文）或 en（英文），留空则自动检测语种。',
                  if (!AppPlatform.mobile)
                    '3. 如需公网临时直链加速大音频转写可配置 cloudflared 路径；留空时自动使用兼容上传方案。',
                  '4. 转写输出音频、全文本、时间戳文稿、SRT 字幕及结构化 JSON；API Key 由系统安全存储保存。',
                ],
              ),
              field(
                'asrKey',
                'DashScope API Key',
                secret: true,
                hint: 'sk-…',
                helper: '必填（转写时使用）；于阿里云百炼控制台申请，加密保存在本地',
              ),
              row([
                field('asrBase', 'ASR API 根地址', helper: '默认阿里云百炼兼容地址，一般无需更改'),
                field('asrModel', '识别模型', helper: '推荐默认 fun-asr（支持中英混合与时间戳）'),
              ]),
              row([
                field(
                  'asrLanguage',
                  '语言提示（zh / en；空白自动识别）',
                  helper: '中文课程填 zh 可提升准确率',
                ),
                if (!AppPlatform.mobile)
                  field(
                    'cloudflaredPath',
                    Platform.isLinux
                        ? 'cloudflared 路径（空白使用临时上传）'
                        : 'cloudflared 路径（空白自动查找）',
                    helper: '可选辅助工具路径；留空不影响基础转写功能',
                  ),
              ]),
            ]),
            section('PPT 扫签到', Icons.qr_code_scanner_outlined, [
              const SettingGuideCard(
                title: '签到防重与后台扫描配合说明',
                lines: [
                  '• 开启自动扫签到后，教室长期投影同一张二维码时，会在冷却期内跳过相同码以防重复提交。',
                  '• 实时/后台 PPT 扫签到开关、检测周期及参与签到的学习通/雨课堂账号，均在「课程助手 → 扫签到」中配置。',
                ],
              ),
              const SizedBox(height: 12),
              field(
                'qrCooldown',
                '同码防重冷却（秒，10–7200）',
                helper: '同一签到二维码在该秒数内不重复触发签到，建议 120–300 秒',
              ),
            ]),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              leading: const Icon(Icons.info_outline, size: 20),
              title: const Text('开源许可'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showLicensePage(
                context: context,
                applicationName: '工大课堂直播姬',
                applicationVersion: '1.1.0',
              ),
            ),
          ],
        ),
      ),
      SizedBox(height: 12),
      Row(
        children: [
          Expanded(
            child: Text(
              '修改平台地址或网络模式后，需要重新登录。',
              style: TextStyle(color: context.palette.mutedText, fontSize: 12),
            ),
          ),
          FilledButton.icon(
            onPressed: saving || !secretsReady
                ? null
                : () => guarded(context, _save),
            icon: saving
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(Icons.check, size: 18),
            label: Text('保存设置'),
          ),
        ],
      ),
    ],
  );
  Future<void> _save() => _persistSettings(showToast: true);

  Future<void> _persistSettings({bool showToast = true}) async {
    for (final key in ['casBase', 'liveBase', 'ssoService', 'asrBase']) {
      final uri = Uri.tryParse(value(key));
      if (uri == null ||
          !['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty) {
        throw StateError('请填写有效的 $key 地址。');
      }
    }
    if (Uri.parse(value('casBase')).scheme != 'https') {
      throw StateError('CAS 登录地址必须使用 HTTPS。');
    }
    if (Uri.parse(value('asrBase')).scheme != 'https') {
      throw StateError('云端识别地址必须使用 HTTPS。');
    }
    if (value('externalHost').isEmpty ||
        value('externalHost').contains(RegExp(r'[/ :?#]'))) {
      throw StateError('代理主机应为域名或 IP，不包含协议和端口。');
    }
    final relay = value('relayBase');
    final relayUrl = relayOrigin(relay);
    if (relay.isNotEmpty && relayUrl == null) {
      throw StateError('中继地址须为 HTTPS 域名（或本地回环 http://127.0.0.1:端口）。');
    }
    final hostPubRaw = value('hostPublicUrl');
    final hostPubUrl = relayOrigin(hostPubRaw);
    if (hostPubRaw.isNotEmpty && hostPubUrl == null) {
      throw StateError('本机主机公网入口须为合法的 HTTPS 地址。');
    }

    int checkPort(String key, String label, {int min = 1, int fallback = 0}) {
      final raw = value(key);
      final n = raw.isEmpty && fallback > 0 ? fallback : int.tryParse(raw);
      if (n == null || n < min || n > 65535) {
        throw StateError('$label 须在 $min–65535 之间。');
      }
      return n;
    }

    final p2pTargetPort = checkPort(
      'p2pTargetPort',
      'P2P 目标端口',
      fallback: 8765,
    );
    final p2pLocalPort = checkPort(
      'p2pLocalPort',
      'P2P 本地映射端口',
      min: 1024,
      fallback: 18766,
    );
    final hostPort = checkPort(
      'hostPort',
      '本机中继监听端口',
      min: 1024,
      fallback: 8765,
    );
    final hostFrpPort = checkPort('hostFrpPort', 'frps 端口', fallback: 7000);
    final hostFrpRemotePort = checkPort(
      'hostFrpRemotePort',
      'frp 远端映射端口',
      min: 1024,
      fallback: 18765,
    );

    final mb = int.tryParse(value('audioTargetMb'));
    final cooldown = int.tryParse(value('qrCooldown'));
    if (mb == null ||
        mb < 1 ||
        mb > 2000 ||
        cooldown == null ||
        cooldown < 10 ||
        cooldown > 7200) {
      throw StateError('请检查音频大小和同码防重冷却时间范围。');
    }
    if (value('downloadDirectory').isEmpty) throw StateError('下载目录不能为空。');
    setState(() => saving = true);
    try {
      await widget.app.saveSettings(
        AppSettings(
          liveStrategy: liveStrategy,
          liveTransport: liveTransport,
          relayMode: _netMode,
          external: _netMode == RelayConnectionMode.externalLegacy,
          liveBase: value('liveBase'),
          casBase: value('casBase'),
          ssoService: value('ssoService'),
          externalHost: value('externalHost'),
          relayBase: relayUrl?.origin ?? '',
          easytierCorePath: value('easytierCorePath'),
          easytierCliPath: value('easytierCliPath'),
          frpcPath: value('frpcPath'),
          p2pPeerUrl: value('p2pPeerUrl').isEmpty
              ? 'wss://livekit.acgzjd.cn:443/et-ws'
              : value('p2pPeerUrl'),
          p2pNetworkName: value('p2pNetworkName'),
          p2pTargetVirtualIp: value('p2pTargetVirtualIp').isEmpty
              ? '10.144.144.10'
              : value('p2pTargetVirtualIp'),
          p2pTargetPort: p2pTargetPort,
          p2pLocalPort: p2pLocalPort,
          hostAutoStart: hostAutoStart,
          hostPort: hostPort,
          hostPublicUrl: hostPubUrl?.origin ?? '',
          hostFrpEnabled: hostFrpEnabled,
          hostFrpServer: value('hostFrpServer').isEmpty
              ? '47.104.217.206'
              : value('hostFrpServer'),
          hostFrpPort: hostFrpPort,
          hostFrpRemotePort: hostFrpRemotePort,
          hostP2pEnabled: hostP2pEnabled,
          hostP2pPeerUrl: value('hostP2pPeerUrl').isEmpty
              ? 'wss://livekit.acgzjd.cn:443/et-ws'
              : value('hostP2pPeerUrl'),
          hostP2pNetworkName: value('hostP2pNetworkName'),
          hostP2pVirtualIp: value('hostP2pVirtualIp').isEmpty
              ? '10.144.144.20'
              : value('hostP2pVirtualIp'),
          hostNodeName: value('hostNodeName').isEmpty
              ? 'desktop-host'
              : value('hostNodeName'),
          downloadDirectory: value('downloadDirectory'),
          ffmpegPath: value('ffmpegPath'),
          ffprobePath: value('ffprobePath'),
          cloudflaredPath: value('cloudflaredPath'),
          asrBase: value('asrBase'),
          asrModel: value('asrModel'),
          asrLanguage: value('asrLanguage'),
          audioTargetMb: mb,
          qrCooldown: cooldown,
        ),
        asrKey: value('asrKey'),
        relayAccessKey: value('relayAccessKey'),
        p2pSecret: value('p2pSecret'),
        hostOwnerKey: value('hostOwnerKey'),
        hostAccessKey: value('hostAccessKey'),
        hostP2pSecret: value('hostP2pSecret'),
        hostFrpToken: value('hostFrpToken'),
      );
      policyEdited = false;
      lastSettings = widget.app.settings;
      if (mounted && showToast) toast(context, '设置已保存');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }
}

/// 自管理 [TextEditingController] 生命周期的单输入弹窗，避免退场动画期提前 dispose。
class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.width,
    required this.labelText,
    required this.hintText,
    required this.confirmLabel,
    this.maxLines = 1,
  });

  final String title;
  final double width;
  final String labelText;
  final String hintText;
  final String confirmLabel;
  final int maxLines;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: SizedBox(
        width: widget.width,
        child: TextField(
          controller: _ctrl,
          maxLines: widget.maxLines,
          decoration: InputDecoration(
            labelText: widget.labelText,
            hintText: widget.hintText,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ctrl.text.trim()),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// Android 后台保活与崩溃日志快捷卡片（仅在 Android 端展示）
class _AndroidKeepAliveBar extends StatefulWidget {
  const _AndroidKeepAliveBar();

  @override
  State<_AndroidKeepAliveBar> createState() => _AndroidKeepAliveBarState();
}

class _AndroidKeepAliveBarState extends State<_AndroidKeepAliveBar>
    with WidgetsBindingObserver {
  bool _loading = true;
  bool _notifGranted = false;
  bool _batteryIgnoring = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    final status = await MobileServices.getPermissionStatus();
    if (!mounted) return;
    setState(() {
      _notifGranted = status.notificationGranted;
      _batteryIgnoring = status.ignoringBatteryOptimizations;
      _loading = false;
    });
  }

  Future<void> _showCrashLogDialog() async {
    final logText = await MobileServices.readCrashLog();
    if (!mounted) return;
    var current = logText;
    await showDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Android 崩溃日志'),
          content: SizedBox(
            width: 480,
            height: 320,
            child: SingleChildScrollView(
              child: SelectableText(
                current.trim().isEmpty ? '暂无崩溃日志' : current,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
          actions: [
            if (current.trim().isNotEmpty)
              TextButton(
                onPressed: () async {
                  await MobileServices.clearCrashLog();
                  current = '';
                  setDialogState(() {});
                  if (mounted) toast(context, '崩溃日志已清空');
                },
                child: const Text('清空日志'),
              ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surface.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.lineColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.shield_outlined, size: 18, color: p.accent),
              const SizedBox(width: 6),
              const Text(
                'Android 后台保活与异常日志',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              IconButton(
                tooltip: '刷新权限状态',
                icon: const Icon(Icons.refresh, size: 17),
                onPressed: _refresh,
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_loading)
            const LinearProgressIndicator(minHeight: 2)
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ActionChip(
                  avatar: Icon(
                    _notifGranted
                        ? Icons.notifications_active_outlined
                        : Icons.notifications_off_outlined,
                    size: 16,
                    color: _notifGranted ? p.successColor : Colors.orange,
                  ),
                  label: Text(
                    _notifGranted ? '通知权限：已授予' : '通知权限：未授予（点此开启）',
                    style: TextStyle(
                      fontSize: 12,
                      color: _notifGranted ? p.successColor : Colors.orange,
                    ),
                  ),
                  onPressed: () =>
                      MobileServices.openPermissionSettings('notification'),
                ),
                ActionChip(
                  avatar: Icon(
                    _batteryIgnoring
                        ? Icons.battery_saver_outlined
                        : Icons.battery_alert_outlined,
                    size: 16,
                    color: _batteryIgnoring ? p.successColor : Colors.orange,
                  ),
                  label: Text(
                    _batteryIgnoring ? '电池优化：已豁免（后台保活）' : '电池优化：受限（点此豁免）',
                    style: TextStyle(
                      fontSize: 12,
                      color: _batteryIgnoring ? p.successColor : Colors.orange,
                    ),
                  ),
                  onPressed: () =>
                      MobileServices.openPermissionSettings('battery'),
                ),
                OutlinedButton.icon(
                  onPressed: () => guarded(context, _showCrashLogDialog),
                  icon: const Icon(Icons.bug_report_outlined, size: 16),
                  label: const Text('查看崩溃日志'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
