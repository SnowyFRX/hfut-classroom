import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../app_controller.dart';
import '../models/settings.dart';
import '../models/live_playback.dart';
import '../services/platform_support.dart';
import 'common.dart';
import 'relay_dialogs.dart';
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
  bool qrAuto = false;
  bool saving = false;
  bool secretsReady = false;
  bool policyEdited = false;
  late AppSettings lastSettings;
  late LivePlaybackStrategy liveStrategy;
  late LiveTransport liveTransport;
  @override
  void initState() {
    super.initState();
    final s = widget.app.settings;
    lastSettings = s;
    liveStrategy = s.liveStrategy;
    liveTransport = s.liveTransport;
    external = s.external;
    qrAuto = s.qrAuto;
    final values = s.toJson();
    for (final key in [
      'liveBase',
      'casBase',
      'ssoService',
      'externalHost',
      'relayBase',
      'downloadDirectory',
      'ffmpegPath',
      'ffprobePath',
      'cloudflaredPath',
      'asrBase',
      'asrModel',
      'asrLanguage',
      'audioTargetMb',
      'qrInterval',
      'qrCooldown',
      'feishuAppId',
      'feishuOpenId',
    ]) {
      fields[key] = TextEditingController(text: '${values[key]}');
    }
    fields['asrKey'] = TextEditingController();
    fields['feishuSecret'] = TextEditingController();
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
    final key = await widget.app.storage.secret('dashscope_key');
    final secret = await widget.app.storage.secret('feishu_secret');
    if (mounted) {
      setState(() {
        fields['asrKey']!.text = key;
        fields['feishuSecret']!.text = secret;
        secretsReady = true;
      });
    }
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

  String value(String key) => fields[key]!.text.trim();
  Widget field(String key, String label, {bool secret = false, String? hint}) =>
      TextField(
        controller: fields[key],
        obscureText: secret && !visibleSecrets.contains(key),
        enabled: !saving,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          isDense: true,
          suffixIcon: secret
              ? IconButton(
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
              key: PageStorageKey('phone-settings-$title'),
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
              Text(
                liveStrategy.description,
                style: TextStyle(
                  color: context.palette.mutedText,
                  fontSize: 12,
                ),
              ),
              Text(
                AppPlatform.desktop
                    ? '保存后会重新连接正在播放的内置直播。独立窗口可单独设置；回放不受影响。HLS 分片及服务器产生的延时无法仅靠客户端消除。'
                    : '保存后会重新连接正在播放的直播；回放不受影响。HLS 分片及服务器产生的延时无法仅靠客户端消除。',
                style: TextStyle(
                  color: context.palette.mutedText,
                  fontSize: 12,
                ),
              ),
            ]),
            section('连接学校平台', Icons.lan_outlined, [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('外网代理模式'),
                subtitle: Text(
                  '校园网／VPN 使用直连；外网代理地址由你配置。',
                  style: TextStyle(
                    color: context.palette.mutedText,
                    fontSize: 12,
                  ),
                ),
                value: external,
                onChanged: (v) => setState(() => external = v),
              ),
              row([field('casBase', 'CAS 地址'), field('liveBase', '直播系统地址')]),
              field('ssoService', 'SSO service 地址'),
              field('externalHost', '外网代理主机（不含协议和端口）'),
              field('relayBase', 'Linux 中继 HTTPS 地址（留空使用校园平台）'),
              if (widget.app.settings.usingRelay)
                TextButton.icon(
                  onPressed: () => widget.app.connected
                      ? showRelayJobs(context, widget.app)
                      : showRelayPair(context, widget.app),
                  icon: const Icon(Icons.dns_outlined),
                  label: Text(widget.app.connected ? '中继后台任务' : '扫码连接中继'),
                ),
            ]),
            section('下载与媒体处理', Icons.download_outlined, [
              if (AppPlatform.mobile)
                const Text('文件先保存在应用内，完成后可从任务记录导出到手机文件夹。')
              else ...[
                Row(
                  children: [
                    Expanded(child: field('downloadDirectory', '下载目录')),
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
                  field('ffmpegPath', 'FFmpeg 路径'),
                  field('ffprobePath', 'FFprobe 路径'),
                ]),
              ],
              field('audioTargetMb', '音频目标大小（MB，1–2000）'),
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
              field('asrKey', 'DashScope API Key', secret: true, hint: 'sk-…'),
              row([field('asrBase', 'ASR API 根地址'), field('asrModel', '识别模型')]),
              row([
                field('asrLanguage', '语言提示（zh / en；空白自动识别）'),
                if (!AppPlatform.mobile)
                  field(
                    'cloudflaredPath',
                    Platform.isLinux
                        ? 'cloudflared 路径（空白使用临时上传）'
                        : 'cloudflared 路径（空白自动查找）',
                  ),
              ]),
              Text(
                '转写输出音频、全文、时间戳、SRT 和结构化 JSON。密钥由系统安全存储保存。',
                style: TextStyle(
                  color: context.palette.mutedText,
                  fontSize: 12,
                  height: 1.7,
                ),
              ),
            ]),
            section('PPT 二维码与飞书', Icons.qr_code_scanner_outlined, [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('自动检测正在播放的 PPT 画面'),
                subtitle: Text(
                  '仅检查工作台内已打开的画面；配置飞书后会推送命中的截图与文字。',
                  style: TextStyle(
                    color: context.palette.mutedText,
                    fontSize: 12,
                  ),
                ),
                value: qrAuto,
                onChanged: (v) => setState(() => qrAuto = v),
              ),
              row([
                field('qrInterval', '检测间隔（秒，10–600）'),
                field('qrCooldown', '相同二维码冷却（秒，10–7200）'),
              ]),
              row([
                field('feishuAppId', '飞书 App ID'),
                field('feishuOpenId', '接收者 Open ID'),
              ]),
              field('feishuSecret', '飞书 App Secret', secret: true),
            ]),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              leading: const Icon(Icons.info_outline, size: 20),
              title: const Text('开源许可'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showLicensePage(
                context: context,
                applicationName: '工大课堂直播姬',
                applicationVersion: '1.0.1',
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
  Future<void> _save() async {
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
      throw StateError('中继地址须为 HTTPS 域名，可带端口。');
    }
    final mb = int.tryParse(value('audioTargetMb'));
    final interval = int.tryParse(value('qrInterval'));
    final cooldown = int.tryParse(value('qrCooldown'));
    if (mb == null ||
        mb < 1 ||
        mb > 2000 ||
        interval == null ||
        interval < 10 ||
        interval > 600 ||
        cooldown == null ||
        cooldown < 10 ||
        cooldown > 7200) {
      throw StateError('请检查音频大小、检测间隔和冷却时间范围。');
    }
    if (value('downloadDirectory').isEmpty) throw StateError('下载目录不能为空。');
    setState(() => saving = true);
    try {
      await widget.app.saveSettings(
        AppSettings(
          liveStrategy: liveStrategy,
          liveTransport: liveTransport,
          external: external,
          liveBase: value('liveBase'),
          casBase: value('casBase'),
          ssoService: value('ssoService'),
          externalHost: value('externalHost'),
          relayBase: relayUrl?.origin ?? '',
          downloadDirectory: value('downloadDirectory'),
          ffmpegPath: value('ffmpegPath'),
          ffprobePath: value('ffprobePath'),
          cloudflaredPath: value('cloudflaredPath'),
          asrBase: value('asrBase'),
          asrModel: value('asrModel'),
          asrLanguage: value('asrLanguage'),
          audioTargetMb: mb,
          qrAuto: qrAuto,
          qrInterval: interval,
          qrCooldown: cooldown,
          feishuAppId: value('feishuAppId'),
          feishuOpenId: value('feishuOpenId'),
        ),
        asrKey: value('asrKey'),
        feishuSecret: value('feishuSecret'),
      );
      policyEdited = false;
      lastSettings = widget.app.settings;
      if (mounted) toast(context, '设置已保存');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }
}
