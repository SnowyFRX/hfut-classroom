import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../models/settings.dart';
import '../services/platform_support.dart';
import '../services/quick_connect.dart';
import 'common.dart';
import 'login_dialog.dart';
import 'pair_code_dialogs.dart';

/// 顶栏「快速配置」：选择本机使用方式并完成配对；连接中继时可直接管理中继上的学校账号
Future<void> showQuickSetup(BuildContext context, AppController app) =>
    showDialog<void>(context: context, builder: (_) => _QuickSetupDialog(app));

enum _Mode { relay, direct, host }

class _QuickSetupDialog extends StatefulWidget {
  final AppController app;
  const _QuickSetupDialog(this.app);
  @override
  State<_QuickSetupDialog> createState() => _QuickSetupDialogState();
}

class _QuickSetupDialogState extends State<_QuickSetupDialog> {
  Map<String, dynamic>? _school;
  String _schoolError = '';
  bool _loadingSchool = false;
  bool _working = false;

  AppController get app => widget.app;

  _Mode get _current {
    if (app.desktopHost.running) return _Mode.host;
    return app.settings.usingRelay ? _Mode.relay : _Mode.direct;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadSchool());
  }

  Future<void> _loadSchool() async {
    if (!app.settings.usingRelay || !app.connected) {
      setState(() => _school = null);
      return;
    }
    setState(() {
      _loadingSchool = true;
      _schoolError = '';
    });
    try {
      final status = await app.relaySchoolStatus();
      if (mounted) setState(() => _school = status);
    } catch (e) {
      if (mounted) {
        setState(
          () => _schoolError = '$e'.contains('未开放') || '$e'.contains('404')
              ? '中继版本较旧，不支持在客户端管理学校账号'
              : '$e',
        );
      }
    } finally {
      if (mounted) setState(() => _loadingSchool = false);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _working = true);
    try {
      await action();
    } catch (e) {
      if (mounted) toast(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => _working = false);
      unawaited(_loadSchool());
    }
  }

  Future<void> _chooseRelay() => _run(() async {
    await showEnterPairCode(context, app);
  });

  Future<void> _chooseDirect() => _run(() async {
    if (app.settings.usingRelay) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('切换到校园网直连？'),
          content: const Text('将断开当前中继，本机直接登录学校账号。只在校园网内或已连校内 VPN 时可用。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('切换'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      await app.saveSettings(
        AppSettings.fromJson({
          ...app.settings.toJson(),
          'relayMode': RelayConnectionMode.direct.name,
          'relayBase': '',
          'external': false,
        }),
      );
    }
    if (!app.connected && mounted) await showLogin(context, app);
  });

  Future<void> _chooseHost() => _run(() async {
    if (!app.desktopHost.running) {
      if (app.settings.usingRelay || !app.connected) {
        throw const QuickConnectException(
          '主机要用本机的学校账号访问课堂：请先选「校园网直连」并登录，再开启主机。',
          suggestDiagnostics: false,
        );
      }
      await app.startHostQuick();
    }
    if (mounted) await showCreatePairCode(context, app);
  });

  Future<void> _editSchool() async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _RelaySchoolLoginDialog(
        app,
        username: '${_school?['username'] ?? ''}',
      ),
    );
    if (ok == true && mounted) {
      toast(context, '中继学校账号已更新');
      unawaited(_loadSchool());
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final current = _current;
    final statusText = switch (current) {
      _Mode.host => '本机主机运行中 · 已配对 ${app.desktopHost.pairedDeviceCount} 台设备',
      _Mode.relay =>
        '${app.settings.relayMode == RelayConnectionMode.relayP2p ? 'P2P 中继' : '公网 HTTPS 中继'} · ${app.connected ? '已连接' : '未连接'}',
      _Mode.direct => '校园网直连 · ${app.connected ? '已登录' : '未登录'}',
    };
    return AlertDialog(
      title: const Text('快速配置'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '当前：$statusText',
                style: TextStyle(color: p.mutedText, fontSize: 13),
              ),
              const SizedBox(height: 14),
              const Text(
                '这台设备怎么用？',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              _ModeTile(
                icon: Icons.pin_outlined,
                title: '连接中继（校外推荐）',
                subtitle: '输入配对码即可，学校账号在中继上登录，本机不用存学校密码。',
                selected: current == _Mode.relay,
                enabled: !_working,
                onTap: _chooseRelay,
                actionLabel: current == _Mode.relay ? '重新配对' : '输入配对码',
              ),
              _ModeTile(
                icon: Icons.school_outlined,
                title: '校园网直连',
                subtitle: '在校园网内或已连校内 VPN，本机直接登录学校账号，账号密码保存在本机并自动续登。',
                selected: current == _Mode.direct,
                enabled: !_working,
                onTap: _chooseDirect,
                actionLabel: current == _Mode.direct
                    ? (app.connected ? '已登录' : '登录')
                    : '切换',
              ),
              if (AppPlatform.desktop)
                _ModeTile(
                  icon: Icons.dns_outlined,
                  title: '本机作为主机',
                  subtitle: '这台在校电脑登录学校账号并当中继，手机和其他电脑用配对码连进来。',
                  selected: current == _Mode.host,
                  enabled: !_working,
                  onTap: _chooseHost,
                  actionLabel: current == _Mode.host ? '生成配对码' : '开启并配对',
                ),
              if (app.settings.usingRelay && app.connected) ...[
                const SizedBox(height: 16),
                const Text(
                  '中继上的学校账号',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                _SchoolCard(
                  loading: _loadingSchool,
                  status: _school,
                  error: _schoolError,
                  onEdit: _schoolError.contains('版本较旧') ? null : _editSchool,
                  onForget: () => _run(() async {
                    final status = await app.relayForgetSchoolPassword();
                    if (mounted) setState(() => _school = status);
                  }),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (app.canCreatePairCode)
          TextButton.icon(
            onPressed: _working ? null : () => showCreatePairCode(context, app),
            icon: const Icon(Icons.share_outlined, size: 16),
            label: const Text('生成配对码'),
          ),
        TextButton.icon(
          onPressed: () => showConnectionDiagnostics(context, app),
          icon: const Icon(Icons.troubleshoot, size: 16),
          label: const Text('连接诊断'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _ModeTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;
  final String actionLabel;

  const _ModeTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.enabled,
    required this.onTap,
    required this.actionLabel,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final border = selected ? p.accent : p.lineColor;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? p.accent.withValues(alpha: 0.07) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: border, width: selected ? 1.5 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(icon, color: selected ? p.accent : p.mutedText),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (selected) ...[
                            const SizedBox(width: 6),
                            Text(
                              '当前',
                              style: TextStyle(fontSize: 11, color: p.accent),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12,
                          color: p.mutedText,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  actionLabel,
                  style: TextStyle(fontSize: 12.5, color: p.accent),
                ),
                Icon(Icons.chevron_right, size: 18, color: p.accent),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SchoolCard extends StatelessWidget {
  final bool loading;
  final Map<String, dynamic>? status;
  final String error;
  final VoidCallback? onEdit;
  final VoidCallback onForget;

  const _SchoolCard({
    required this.loading,
    required this.status,
    required this.error,
    required this.onEdit,
    required this.onForget,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (loading && status == null) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final s = status ?? const {};
    final username = '${s['username'] ?? ''}';
    final loggedIn = s['loggedIn'] == true;
    final auto = s['autoRelogin'] == true;
    final remember = s['rememberPassword'] == true;
    final lastError = '${s['lastError'] ?? ''}';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: p.lineColor),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (error.isNotEmpty)
            Text(error, style: TextStyle(color: p.errorColor, fontSize: 13))
          else ...[
            Text(
              username.isEmpty ? '中继尚未保存学校账号' : '学号 $username',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              [
                loggedIn ? '会话有效' : '会话未建立或已过期',
                auto ? '过期自动续登：开' : (remember ? '自动续登已暂停' : '未保存密码，过期需手动登录'),
              ].join(' · '),
              style: TextStyle(
                fontSize: 12.5,
                color: loggedIn ? p.successColor : p.mutedText,
              ),
            ),
            if (lastError.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                lastError,
                style: TextStyle(fontSize: 12.5, color: p.errorColor),
              ),
            ],
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: Text(username.isEmpty ? '登录学校账号' : '修改学校账号'),
              ),
              if (remember)
                TextButton(onPressed: onForget, child: const Text('不再保存密码')),
            ],
          ),
        ],
      ),
    );
  }
}

class _RelaySchoolLoginDialog extends StatefulWidget {
  final AppController app;
  final String username;
  const _RelaySchoolLoginDialog(this.app, {this.username = ''});
  @override
  State<_RelaySchoolLoginDialog> createState() =>
      _RelaySchoolLoginDialogState();
}

class _RelaySchoolLoginDialogState extends State<_RelaySchoolLoginDialog> {
  late final _user = TextEditingController(text: widget.username);
  final _pass = TextEditingController();
  final _captcha = TextEditingController();
  bool _remember = true;
  bool _show = false;
  bool _busy = false;
  String _error = '';
  String _challengeId = '';
  Uint8List? _image;

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    _captcha.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _user.text.trim().isEmpty || _pass.text.isEmpty) return;
    if (_image != null && _captcha.text.trim().isEmpty) {
      setState(() => _error = '请填写验证码');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final result = await widget.app.relaySchoolLogin(
        username: _user.text.trim(),
        password: _pass.text,
        remember: _remember,
        captcha: _image == null ? '' : _captcha.text.trim(),
        challengeId: _challengeId,
      );
      if (!mounted) return;
      if (result['needsCaptcha'] == true) {
        setState(() {
          _challengeId = '${result['challengeId']}';
          _image = base64Decode('${result['image']}');
          _captcha.clear();
          _error = '${result['message'] ?? '学校要求输入验证码'}';
        });
        return;
      }
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          // 验证码过期或登录失败后重新开始
          _challengeId = '';
          _image = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AlertDialog(
      title: const Text('中继上的学校账号'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '账号由中继登录学校，密码加密保存在中继上，不会保存在这台设备。',
              style: TextStyle(fontSize: 12.5, color: p.mutedText, height: 1.4),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _user,
              enabled: !_busy && _image == null,
              decoration: const InputDecoration(labelText: '学号', isDense: true),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _pass,
              enabled: !_busy && _image == null,
              obscureText: !_show,
              decoration: InputDecoration(
                labelText: '密码',
                isDense: true,
                suffixIcon: IconButton(
                  onPressed: () => setState(() => _show = !_show),
                  icon: Icon(
                    _show ? Icons.visibility_off : Icons.visibility,
                    size: 18,
                  ),
                ),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_image != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Image.memory(_image!, height: 40, gaplessPlayback: true),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _captcha,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: '验证码',
                        isDense: true,
                      ),
                      onSubmitted: (_) => _submit(),
                    ),
                  ),
                ],
              ),
            ],
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _remember,
              onChanged: _busy
                  ? null
                  : (v) => setState(() => _remember = v ?? true),
              title: const Text(
                '保存密码，会话过期时自动续登',
                style: TextStyle(fontSize: 13.5),
              ),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            if (_error.isNotEmpty)
              Text(_error, style: TextStyle(color: p.errorColor, fontSize: 13)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('登录'),
        ),
      ],
    );
  }
}
