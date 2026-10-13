import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../app_controller.dart';
import 'common.dart';

Future<void> showLogin(BuildContext context, AppController app) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => LoginDialog(app: app),
    );

class LoginDialog extends StatefulWidget {
  final AppController app;
  const LoginDialog({super.key, required this.app});
  @override
  State<LoginDialog> createState() => _LoginDialogState();
}

class _LoginDialogState extends State<LoginDialog> {
  final account = TextEditingController();
  final password = TextEditingController();
  final captcha = TextEditingController();
  final token = TextEditingController();
  bool loading = true;
  bool sending = false;
  bool remember = false;
  String error = '';
  Uint8List? image;
  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    account.text = widget.app.username;
    final saved = await widget.app.storage.secret('password');
    if (mounted) {
      password.text = saved;
      remember = saved.isNotEmpty;
    }
    await _prepare();
  }

  Future<void> _prepare() async {
    if (!mounted) return;
    setState(() {
      loading = true;
      error = '';
    });
    try {
      await widget.app.prepareLogin();
      if (mounted) {
        setState(() {
          image = widget.app.challenge?.image;
          loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e.toString();
          loading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    account.dispose();
    password.dispose();
    captcha.dispose();
    token.dispose();
    super.dispose();
  }

  Future<void> _login({bool usingToken = false}) async {
    setState(() {
      sending = true;
      error = '';
    });
    try {
      if (usingToken) {
        await widget.app.tokenLogin(token.text);
      } else {
        await widget.app.authenticate(
          account.text.trim(),
          password.text,
          captcha.text.trim(),
          remember,
        );
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e.toString();
          sending = false;
        });
      }
      if (!usingToken) {
        try {
          final fresh = await widget.app.api.captchaImage();
          if (mounted) {
            setState(() {
              image = fresh;
              captcha.clear();
            });
          }
        } catch (_) {}
      }
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
    child: SizedBox(
      width: 460,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.school_outlined, color: accent),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    '连接学校账号',
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  onPressed: sending ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              '使用统一身份认证，课程和课堂会话将在本机建立。',
              style: TextStyle(color: mutedText, fontSize: 12, height: 1.6),
            ),
            const SizedBox(height: 24),
            TextField(
              controller: account,
              enabled: !sending,
              decoration: const InputDecoration(
                labelText: '学号',
                prefixIcon: Icon(Icons.person_outline),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: password,
              obscureText: true,
              enabled: !sending,
              onSubmitted: (_) {
                if (!loading && !sending) _login();
              },
              decoration: const InputDecoration(
                labelText: '信息门户密码',
                prefixIcon: Icon(Icons.lock_outline),
              ),
            ),
            if (loading)
              const Padding(
                padding: EdgeInsets.only(top: 18),
                child: LinearProgressIndicator(),
              )
            else if (image != null) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: captcha,
                      enabled: !sending,
                      decoration: const InputDecoration(
                        labelText: '图片验证码',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Tooltip(
                    message: '点击刷新验证码',
                    child: InkWell(
                      onTap: () => guarded(context, () async {
                        final fresh = await widget.app.api.captchaImage();
                        if (mounted) {
                          setState(() {
                            image = fresh;
                            captcha.clear();
                          });
                        }
                      }),
                      child: Container(
                        width: 120,
                        height: 43,
                        color: Colors.white,
                        child: Image.memory(image!, fit: BoxFit.contain),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('加密记住密码', style: TextStyle(fontSize: 12)),
              value: remember,
              onChanged: sending
                  ? null
                  : (v) => setState(() => remember = v ?? false),
            ),
            if (error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: SelectableText(
                  error,
                  style: const TextStyle(
                    color: Color(0xffffa3a3),
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: sending || loading ? null : _login,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    sending
                        ? widget.app.message.isEmpty
                              ? '正在登录…'
                              : widget.app.message
                        : '登录并同步课程',
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton(
                  onPressed: sending
                      ? null
                      : () => guarded(context, () async {
                          final imported = await widget.app.legacyCredentials();
                          if (mounted) {
                            account.text = imported.$1;
                            password.text = imported.$2;
                          }
                        }),
                  child: const Text('导入原版账号', style: TextStyle(fontSize: 12)),
                ),
                const Spacer(),
                TextButton(
                  onPressed: loading || sending ? null : _prepare,
                  child: const Text('刷新认证页', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text(
                '已有直播 Token／特殊认证',
                style: TextStyle(color: mutedText, fontSize: 12),
              ),
              children: [
                TextField(
                  controller: token,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '直播系统 Token'),
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  onPressed: sending ? null : () => _login(usingToken: true),
                  child: const Text('使用 Token 登录'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
