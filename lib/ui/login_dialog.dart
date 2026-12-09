import 'dart:typed_data';
import 'dart:io';
import 'package:flutter/material.dart';
import '../app_controller.dart';
import 'common.dart';
import 'pair_code_dialogs.dart';

Future<void> showLogin(BuildContext context, AppController app) =>
    app.settings.usingRelay
    ? showEnterPairCode(context, app)
    : showDialog<void>(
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
  bool remember = true;
  bool showPassword = false;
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
      remember = widget.app.automaticLogin;
    }
    if (widget.app.challenge != null) {
      if (mounted) {
        setState(() {
          image = widget.app.challenge?.image;
          loading = false;
        });
      }
    } else {
      await _prepare();
    }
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
    if ((!usingToken &&
            (account.text.trim().isEmpty || password.text.isEmpty)) ||
        (usingToken && token.text.trim().isEmpty)) {
      setState(() => error = usingToken ? '请先填写 Token。' : '请填写学号和密码。');
      return;
    }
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
          automaticLogin: remember,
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
        padding: EdgeInsets.all(28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: context.palette.accent.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.school_outlined,
                    color: context.palette.accent,
                  ),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '连接学校账号',
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  onPressed: sending ? null : () => Navigator.pop(context),
                  icon: Icon(Icons.close),
                ),
              ],
            ),
            SizedBox(height: 12),
            Text(
              '使用统一身份认证，课程和课堂会话将在本机建立。',
              style: TextStyle(
                color: context.palette.mutedText,
                fontSize: 12,
                height: 1.6,
              ),
            ),
            SizedBox(height: 24),
            TextField(
              controller: account,
              textInputAction: TextInputAction.next,
              autofillHints: [AutofillHints.username],
              enabled: !sending,
              decoration: InputDecoration(
                labelText: '学号',
                prefixIcon: Icon(Icons.person_outline),
              ),
            ),
            SizedBox(height: 14),
            TextField(
              controller: password,
              obscureText: !showPassword,
              autofillHints: [AutofillHints.password],
              enabled: !sending,
              onSubmitted: (_) {
                if (!loading && !sending) _login();
              },
              decoration: InputDecoration(
                labelText: '信息门户密码',
                prefixIcon: Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  tooltip: showPassword ? '隐藏密码' : '显示密码',
                  onPressed: () => setState(() => showPassword = !showPassword),
                  icon: Icon(
                    showPassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 18,
                  ),
                ),
              ),
            ),
            if (loading)
              Padding(
                padding: EdgeInsets.only(top: 18),
                child: LinearProgressIndicator(),
              )
            else if (image != null) ...[
              SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: captcha,
                      onSubmitted: (_) {
                        if (!sending) _login();
                      },
                      enabled: !sending,
                      decoration: InputDecoration(
                        labelText: '图片验证码（可留空尝试）',
                        isDense: true,
                      ),
                    ),
                  ),
                  SizedBox(width: 12),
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
              title: Text(
                '自动登录（加密保存密码，启动时自动连接）',
                style: TextStyle(fontSize: 12),
              ),
              value: remember,
              onChanged: sending
                  ? null
                  : (v) => setState(() => remember = v ?? false),
            ),
            if (error.isNotEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: SelectableText(
                  error,
                  style: TextStyle(
                    color: context.palette.errorColor,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ),
            SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: sending || loading ? null : _login,
                child: Padding(
                  padding: EdgeInsets.all(12),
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
            SizedBox(height: 8),
            Row(
              children: [
                if (Platform.isWindows)
                  TextButton(
                    onPressed: sending
                        ? null
                        : () => guarded(context, () async {
                            final imported = await widget.app
                                .legacyCredentials();
                            if (mounted) {
                              account.text = imported.$1;
                              password.text = imported.$2;
                            }
                          }),
                    child: Text('导入原版账号', style: TextStyle(fontSize: 12)),
                  ),
                TextButton(
                  onPressed: sending
                      ? null
                      : () {
                          final navigator = Navigator.of(context);
                          navigator.pop();
                          showEnterPairCode(navigator.context, widget.app);
                        },
                  child: Text('在校外？输入配对码', style: TextStyle(fontSize: 12)),
                ),
                Spacer(),
                TextButton(
                  onPressed: loading || sending ? null : _prepare,
                  child: Text('刷新认证页', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(
                '已有直播 Token／特殊认证',
                style: TextStyle(
                  color: context.palette.mutedText,
                  fontSize: 12,
                ),
              ),
              children: [
                TextField(
                  controller: token,
                  obscureText: true,
                  decoration: InputDecoration(labelText: '直播系统 Token'),
                ),
                SizedBox(height: 10),
                OutlinedButton(
                  onPressed: sending ? null : () => _login(usingToken: true),
                  child: Text('使用 Token 登录'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
