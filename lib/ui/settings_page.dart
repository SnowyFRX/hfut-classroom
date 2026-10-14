import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../app_controller.dart';
import '../models/settings.dart';
import '../models/live_playback.dart';
import 'common.dart';

class SettingsPage extends StatefulWidget {
  final AppController app;
  const SettingsPage({super.key, required this.app});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final fields = <String, TextEditingController>{};
  bool external = false;
  bool qrAuto = false;
  bool saving = false;
  bool secretsReady = false;
  late LivePlaybackStrategy liveStrategy;
  late LiveTransport liveTransport;
  @override
  void initState() {
    super.initState();
    final s = widget.app.settings;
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
    final home = Platform.environment['USERPROFILE'];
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
        obscureText: secret,
        enabled: !saving,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          isDense: true,
        ),
      );
  Widget row(List<Widget> children) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: children.indexed
        .expand(
          (e) => [
            if (e.$1 > 0) const SizedBox(width: 14),
            Expanded(child: e.$2),
          ],
        )
        .toList(),
  );
  Widget section(String title, IconData icon, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: accent, size: 20),
              const SizedBox(width: 10),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          ...children.indexed.expand(
            (e) => [if (e.$1 > 0) const SizedBox(height: 16), e.$2],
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
            section('直播播放策略', Icons.speed, [
              row([
                DropdownButtonFormField<LivePlaybackStrategy>(
                  initialValue: liveStrategy,
                  decoration: const InputDecoration(labelText: '默认策略'),
                  items: LivePlaybackStrategy.values
                      .map(
                        (s) => DropdownMenuItem(value: s, child: Text(s.label)),
                      )
                      .toList(),
                  onChanged: saving
                      ? null
                      : (s) => setState(() => liveStrategy = s!),
                ),
                DropdownButtonFormField<LiveTransport>(
                  initialValue: liveTransport,
                  decoration: const InputDecoration(labelText: '直播协议'),
                  items: LiveTransport.values
                      .map(
                        (s) => DropdownMenuItem(value: s, child: Text(s.label)),
                      )
                      .toList(),
                  onChanged: saving
                      ? null
                      : (s) => setState(() => liveTransport = s!),
                ),
              ]),
              Text(
                liveStrategy.description,
                style: const TextStyle(color: mutedText, fontSize: 12),
              ),
              const Text(
                '保存后会重新连接正在播放的内置直播。独立窗口可单独设置；回放不受影响。HLS 分片及服务器产生的延时无法仅靠客户端消除。',
                style: TextStyle(color: mutedText, fontSize: 12),
              ),
            ]),
            section('连接学校平台', Icons.lan_outlined, [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('外网代理模式'),
                subtitle: const Text(
                  '校园网／VPN 使用直连；外网代理地址由你配置。',
                  style: TextStyle(color: mutedText, fontSize: 12),
                ),
                value: external,
                onChanged: (v) => setState(() => external = v),
              ),
              row([field('casBase', 'CAS 地址'), field('liveBase', '直播系统地址')]),
              field('ssoService', 'SSO service 地址'),
              field('externalHost', '外网代理主机（不含协议和端口）'),
            ]),
            section('下载与媒体处理', Icons.download_outlined, [
              Row(
                children: [
                  Expanded(child: field('downloadDirectory', '下载目录')),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: () => guarded(context, () async {
                      final directory = await FilePicker.platform
                          .getDirectoryPath();
                      if (directory != null) {
                        fields['downloadDirectory']!.text = directory;
                      }
                    }),
                    icon: const Icon(Icons.folder_open, size: 18),
                    label: const Text('选择'),
                  ),
                ],
              ),
              row([
                field('ffmpegPath', 'FFmpeg 路径'),
                field('ffprobePath', 'FFprobe 路径'),
              ]),
              field('audioTargetMb', '音频目标大小（MB，1–2000）'),
            ]),
            section('课堂转写', Icons.subtitles_outlined, [
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => guarded(context, _importLegacy),
                  icon: const Icon(Icons.settings_backup_restore, size: 18),
                  label: const Text('导入原版转写设置'),
                ),
              ),
              field('asrKey', 'DashScope API Key', secret: true, hint: 'sk-…'),
              row([field('asrBase', 'ASR API 根地址'), field('asrModel', '识别模型')]),
              row([
                field('asrLanguage', '语言提示（zh / en；空白自动识别）'),
                field('cloudflaredPath', 'cloudflared 路径（空白自动查找）'),
              ]),
              const Text(
                '转写采用原工具的云端流程；输出音频、全文、时间戳、SRT 和结构化 JSON。密钥由 Windows 加密保存。',
                style: TextStyle(color: mutedText, fontSize: 12, height: 1.7),
              ),
            ]),
            section('PPT 二维码与飞书', Icons.qr_code_scanner_outlined, [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('自动检测正在播放的 PPT 画面'),
                subtitle: const Text(
                  '仅检查工作台内已打开的画面；配置飞书后会推送命中的截图与文字。',
                  style: TextStyle(color: mutedText, fontSize: 12),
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
          ],
        ),
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          const Expanded(
            child: Text(
              '修改平台地址或网络模式后，需要重新登录。',
              style: TextStyle(color: mutedText, fontSize: 12),
            ),
          ),
          FilledButton.icon(
            onPressed: saving || !secretsReady
                ? null
                : () => guarded(context, _save),
            icon: saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.check, size: 18),
            label: const Text('保存设置'),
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
      if (mounted) toast(context, '设置已保存');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }
}
