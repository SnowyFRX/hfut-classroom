import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_tencent_captcha/flutter_tencent_captcha.dart';

import '../api/login.dart';
import '../models/user.dart';
import '../platform.dart';
import '../session/account.dart';
import '../session/cookie.dart';
import '../utils/encrypt.dart';
import '../utils/logger.dart';
import '../widgets/sub_page_bar.dart';

/// 登录成功处理
Future<bool> handleLoginSuccess(
  BuildContext context, {
  bool isRainAppLogin = false,
}) async {
  try {
    late User? user;
    if (PlatformManager().isChaoxing) {
      user = await CXLoginApi(User.empty).getUserInfo();
    } else {
      user = await RCLoginApi(
        User.empty,
        isRainAppLogin ? 'app' : null,
      ).getUserInfo();
    }
    if (user == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('获取用户信息失败')),
        );
      }
      return false;
    }

    if (isRainAppLogin) {
      await CookieManager.saveTempAppCookies(user.uid);
    }
    await AccountManager.addAccount(user);

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${user.name} 登录成功')),
      );
    }
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('登录处理失败')),
      );
    }
    return false;
  }
}

class LoginPage extends StatefulWidget {
  final String initialLoginType;

  const LoginPage({super.key, this.initialLoginType = 'password'});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

/// 二维码登录状态管理类
class QRCodeLoginState {
  String? qrUuid;
  String? qrEnc; // 学习通
  String? qrToken; // 雨课堂
  String? qrImageUrl;
  Uint8List? qrImageBytes;
  bool isLoading = true;
  bool isRefreshing = false;
  bool isLoginActive = true;

  Timer? _pollingTimer;
  final _isChaoxing = PlatformManager().isChaoxing;
  VoidCallback? onRefresh;

  /// 获取二维码数据
  Future<Map<String, dynamic>?> _getQRCodeData() async {
    if (_isChaoxing) {
      return await CXLoginApi.getQRCodeData();
    } else {
      return await RCLoginApi.getQRCodeData();
    }
  }

  /// 更新二维码信息（学习通需通过同会话 Cookie 请求 createqr 激活服务端 uuid）
  Future<bool> _updateQRInfo(Map<String, dynamic> qrData) async {
    if (_isChaoxing) {
      qrUuid = qrData['uuid']?.toString();
      qrEnc = qrData['enc']?.toString();
      qrImageUrl = null;
      if (qrUuid == null || qrUuid!.isEmpty || qrEnc == null || qrEnc!.isEmpty) {
        qrImageBytes = null;
        return false;
      }
      qrImageBytes = await CXLoginApi.fetchQRCodeImage(qrUuid!);
      return qrImageBytes != null;
    } else {
      qrToken = qrData['token']?.toString();
      qrImageUrl = qrData['qrImage']?.toString();
      qrImageBytes = null;
      return qrToken != null && qrImageUrl != null;
    }
  }

  /// 初始化二维码数据
  Future<bool> initialize() async {
    try {
      await CookieManager.tempCookieJar.deleteAll();
      final qrData = await _getQRCodeData();
      if (qrData != null && await _updateQRInfo(qrData)) {
        isLoading = false;
        return true;
      }
      isLoading = false;
      return false;
    } catch (e) {
      logger.e('初始化二维码失败: $e');
      isLoading = false;
      return false;
    }
  }

  /// 开始轮询登录状态
  void startPolling(
    Function(bool success) onLoginComplete, {
    VoidCallback? onRefresh,
  }) {
    _pollingTimer?.cancel();
    if (onRefresh != null) {
      this.onRefresh = onRefresh;
    }

    if (_isChaoxing) {
      _startChaoxingPolling(onLoginComplete);
    } else {
      _startRainClassroomNewPolling(onLoginComplete);
    }
  }

  /// 雨课堂新API轮询逻辑（使用token）
  void _startRainClassroomNewPolling(
    Function(bool success) onLoginComplete,
  ) async {
    while (isLoginActive && qrToken != null) {
      try {
        final result = await RCLoginApi.loginQRCode(qrToken!);
        if (result != null) {
          onLoginComplete(true);
          return;
        } else {
          await refreshQRCode();
          onRefresh?.call();
          if (!isLoginActive || qrToken == null) return;
        }
      } catch (e) {
        logger.e('轮询失败: $e');
      }

      if (!isLoginActive) return;
    }
  }

  /// 学习通轮询逻辑
  void _startChaoxingPolling(Function(bool success) onLoginComplete) {
    _pollingTimer?.cancel();
    _pollingTimer = Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (!isLoginActive || qrUuid == null || qrEnc == null) {
        timer.cancel();
        return;
      }

      try {
        final result = await CXLoginApi.checkQRAuthStatus(qrUuid!, qrEnc!);
        if (!isLoginActive) {
          timer.cancel();
          return;
        }
        if (result != null) {
          if (result['status'] == true) {
            timer.cancel();
            onLoginComplete(true);
          } else if (result['type']?.toString() == '2') {
            timer.cancel();
            await refreshQRCode();
            if (isLoginActive) {
              _startChaoxingPolling(onLoginComplete);
            }
          }
        }
      } catch (e) {
        logger.e('轮询失败: $e');
      }
    });
  }

  /// 刷新二维码
  Future<void> refreshQRCode() async {
    if (isRefreshing) return;

    isRefreshing = true;
    isLoading = true;
    qrImageUrl = null;
    qrImageBytes = null;
    onRefresh?.call();

    try {
      await CookieManager.tempCookieJar.deleteAll();
      final qrData = await _getQRCodeData();
      if (qrData != null) {
        await _updateQRInfo(qrData);
      }
    } catch (e) {
      logger.e('刷新二维码失败: $e');
    } finally {
      isRefreshing = false;
      isLoading = false;
      onRefresh?.call();
    }
  }

  void dispose() {
    isLoginActive = false;
    _pollingTimer?.cancel();
  }
}

class _LoginPageState extends State<LoginPage> {
  static bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _captchaController = TextEditingController();
  final _captchaFocusNode = FocusNode();
  bool _isLoading = false;
  bool _showPassword = false;
  String _currentLoginType = '1'; // '1'密码登录，'2'验证码登录，'3'二维码登录
  Timer? _countdownTimer;
  int _countdownSeconds = 0;

  // 腾讯验证码参数
  String? _ticket;
  String? _randstr;

  @override
  void initState() {
    super.initState();
    if (PlatformManager().isRainClassroom && _isMobile) {
      try {
        TencentCaptcha.init(Constant.tCaptchaAppId);
      } catch (e) {
        logger.w('腾讯验证码初始化失败: $e');
      }
    }
    if (widget.initialLoginType == 'captcha') {
      _currentLoginType = '2';
    } else if (widget.initialLoginType == 'qrcode') {
      _currentLoginType = '3';
      _showQRCodeLogin();
    } else {
      _currentLoginType = '1';
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _captchaController.dispose();
    _countdownTimer?.cancel();
    _captchaFocusNode.dispose();
    super.dispose();
  }

  /// 显示二维码登录对话框
  Future<void> _showQRCodeLogin() async {
    final qrState = QRCodeLoginState();

    final initialized = await qrState.initialize();
    if (!initialized) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('获取二维码失败')),
        );
      }
      qrState.dispose();
      return;
    }

    BuildContext? dialogContext;

    qrState.startPolling((bool success) async {
      if (success && mounted) {
        final loginSuccess = await handleLoginSuccess(context);
        if (loginSuccess) {
          final navContext = dialogContext;
          if (navContext != null && navContext.mounted) {
            final dialogNav = Navigator.of(navContext);
            if (dialogNav.canPop()) {
              dialogNav.pop(true);
            }
          }
          if (mounted) {
            final pageNav = Navigator.of(context);
            if (pageNav.canPop()) {
              pageNav.pop(true);
            }
          }
        }
      }
      qrState.dispose();
    });

    if (!mounted) {
      qrState.dispose();
      return;
    }

    await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      barrierDismissible: false,
      builder: (BuildContext dialogCtx) {
        dialogContext = dialogCtx;
        return StatefulBuilder(
          builder: (innerContext, setDialogState) {
            qrState.onRefresh = () {
              if (innerContext.mounted) {
                setDialogState(() {});
              }
            };

            return PopScope(
              canPop: true,
              onPopInvokedWithResult: (bool didPop, Object? result) {
                if (didPop) {
                  qrState.isLoginActive = false;
                  qrState.dispose();
                }
              },
              child: AlertDialog(
                title: const Text('二维码登录'),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 220,
                      height: 220,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.grey.withValues(alpha: 0.1),
                            spreadRadius: 2,
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: qrState.qrImageBytes != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.memory(
                                qrState.qrImageBytes!,
                                fit: BoxFit.contain,
                              ),
                            )
                          : qrState.qrImageUrl != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: Image.network(
                                    qrState.qrImageUrl!,
                                    fit: BoxFit.contain,
                                  ),
                                )
                              : qrState.isLoading
                              ? const Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      CircularProgressIndicator(),
                                      SizedBox(height: 8),
                                      Text(
                                        '生成中...',
                                        style: TextStyle(fontSize: 12),
                                      ),
                                    ],
                                  ),
                                )
                              : const Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        Icons.error_outline,
                                        size: 48,
                                        color: Colors.grey,
                                      ),
                                      SizedBox(height: 8),
                                      Text(
                                        '二维码加载失败',
                                        style: TextStyle(color: Colors.grey),
                                      ),
                                    ],
                                  ),
                                ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      PlatformManager().isChaoxing
                          ? '请使用学习通APP扫描上方二维码进行登录'
                          : '请使用微信扫描上方二维码进行登录',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '二维码失效时会自动刷新',
                      style: TextStyle(color: Colors.grey, fontSize: 12),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () {
                      qrState.isLoginActive = false;
                      qrState.dispose();
                      final nav = Navigator.of(dialogCtx);
                      if (nav.canPop()) {
                        nav.pop(false);
                      }
                    },
                    child: const Text('取消'),
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    dialogContext = null;
    qrState.dispose();
  }

  /// 显示腾讯验证码并进行验证（桌面端不支持时友好提示）
  Future<bool?> _showTencentCaptcha() async {
    if (!_isMobile) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('桌面端暂不支持雨课堂腾讯滑块验证码，请返回账号页使用「二维码登录」'),
          ),
        );
      }
      return false;
    }

    final config = TencentCaptchaConfig(
      bizState: 'tencent-captcha',
      enableDarkMode: Theme.of(context).brightness == Brightness.dark,
    );

    try {
      late Map<dynamic, dynamic>? verifyResult;
      final Completer<bool?> completer = Completer<bool?>();

      await TencentCaptcha.verify(
        config: config,
        onSuccess: (data) {
          verifyResult = data;
          if (verifyResult != null) {
            _ticket = verifyResult!['ticket'];
            _randstr = verifyResult!['randstr'];
            completer.complete(true);
          } else {
            completer.complete(false);
          }
        },
        onFail: (data) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('验证失败：${data['errorMessage']}')),
            );
          }
          completer.complete(false);
        },
      );

      return completer.future;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('当前平台暂不支持腾讯验证码，请使用二维码登录（$e）')),
        );
      }
      return false;
    }
  }

  /// 密码/验证码登录
  Future<void> _login() async {
    if (_formKey.currentState!.validate()) {
      setState(() {
        _isLoading = true;
      });

      try {
        Map<String, dynamic>? result;

        if (PlatformManager().isChaoxing) {
          result = await CXLoginApi.loginAPP(
            _currentLoginType,
            _usernameController.text,
            _currentLoginType == '2'
                ? _captchaController.text
                : _passwordController.text,
          );

          if (result != null && result['status'] == true) {
            if (!result.containsKey('url')) {
              await _showSecurityVerificationDialog();
              return;
            }

            if (!mounted) return;
            final success = await handleLoginSuccess(context);
            if (success && mounted) {
              final nav = Navigator.of(context);
              if (nav.canPop()) {
                nav.pop(true);
              }
            }
          } else {
            final String errorMessage = result?['mes'] ?? '登录失败，请检查账号密码';
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(errorMessage)),
              );
            }
          }
        } else {
          // 雨课堂验证码前置校验
          if (_currentLoginType == '2') {
            final verifyResult = await RCLoginApi.verifyCaptcha(
              _usernameController.text,
              _captchaController.text,
            );

            if (verifyResult == null || verifyResult['code'] != 0) {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(verifyResult?['msg'] ?? '验证码验证失败')),
                );
              }
              return;
            }
          } else {
            // 非验证码模式需要腾讯验证码
            if (_ticket == null || _randstr == null) {
              final captchaResult = await _showTencentCaptcha();
              if (captchaResult != true) {
                return;
              }
            }
          }

          result = await RCLoginApi.login(
            _currentLoginType == '2' ? 3 : 2, // 1: 密码登录 2: 邮箱登录 3: 验证码登录
            _usernameController.text,
            _currentLoginType == '2'
                ? _captchaController.text
                : _passwordController.text,
            _ticket!,
            _randstr!,
          );

          // 非验证码模式清空验证码凭证
          if (_currentLoginType != '2') {
            _ticket = null;
            _randstr = null;
          }

          late String errorMessage;
          if (result != null) {
            if (result['code'] == 0) {
              if (!mounted) return;
              final success = await handleLoginSuccess(
                context,
                isRainAppLogin: true,
              );
              if (success && mounted) {
                final nav = Navigator.of(context);
                if (nav.canPop()) {
                  nav.pop(true);
                }
              }
              return;
            } else {
              errorMessage = result['msg'];
            }
          } else {
            errorMessage = '登录失败，请检查账号密码';
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(errorMessage)),
            );
          }
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('登录时发生错误：$e')),
          );
        }
      } finally {
        if (mounted) {
          setState(() {
            _isLoading = false;
          });
        }
      }
    }
  }

  Future<void> _sendCaptcha() async {
    final String phone = _usernameController.text.trim();
    if (phone.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请输入手机号')),
        );
      }
      return;
    }

    // 仅雨课堂需要腾讯验证码验证
    if (PlatformManager().isRainClassroom) {
      final captchaResult = await _showTencentCaptcha();
      if (captchaResult != true) {
        return;
      }

      if (_ticket == null || _randstr == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('验证码验证失败，请重试')),
          );
        }
        return;
      }
    }

    try {
      setState(() {
        _isLoading = true;
      });

      Map<String, dynamic>? result;

      if (PlatformManager().isChaoxing) {
        result = await CXLoginApi.sendCaptcha(phone);

        if (result == null) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('发送验证码失败，请重试')),
            );
          }
          return;
        }

        if (result['status'] == true) {
          _startCountdown();
          if (mounted) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('验证码已发送')),
                );
              }
            });
          }
        } else {
          final message = result['mes'] ?? '发送验证码失败';
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(message)),
            );
          }
        }
      } else {
        result = await RCLoginApi.sendCaptcha(phone, _ticket!, _randstr!);

        if (result == null) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('发送验证码失败，请重试')),
            );
          }
          return;
        }

        if (result['code'] == 0) {
          _startCountdown();
          if (mounted) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('验证码已发送')),
                );
              }
            });
          }
        } else {
          final message = result['msg'] ?? '发送验证码失败';
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(message)),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('发送验证码时发生错误：$e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  void _startCountdown() {
    _countdownSeconds = 60;
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_countdownSeconds > 0) {
        setState(() {
          _countdownSeconds--;
        });
      } else {
        timer.cancel();
      }
    });
  }

  Future<void> _showSecurityVerificationDialog() async {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('安全验证'),
          content: const Text('新设备登录需要安全验证，请使用验证码登录'),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
              },
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                setState(() {
                  _currentLoginType = '2';
                });
              },
              child: const Text('确定'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final title = _currentLoginType == '1'
        ? '密码登录'
        : _currentLoginType == '2'
            ? '验证码登录'
            : '二维码登录';
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: courseHelperSubAppBar(context, title: title),
      body: SingleChildScrollView(
        child: Container(
          padding: const EdgeInsets.all(24.0),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: TextFormField(
                    controller: _usernameController,
                    keyboardType: TextInputType.number,
                    autofocus: true,
                    autofillHints: const [
                      AutofillHints.username,
                      AutofillHints.telephoneNumber,
                    ],
                    decoration: InputDecoration(
                      labelText: '账号',
                      hintText: PlatformManager().isChaoxing
                          ? '手机号/超星号'
                          : '手机号/邮箱',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(
                          color: palette.accent,
                          width: 2,
                        ),
                      ),
                    ),
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return '请输入账号';
                      }
                      return null;
                    },
                  ),
                ),
                Container(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: _currentLoginType == '1'
                      ? TextFormField(
                          controller: _passwordController,
                          obscureText: !_showPassword,
                          autofillHints: const [AutofillHints.password],
                          decoration: InputDecoration(
                            labelText: '密码',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(
                                color: palette.accent,
                                width: 2,
                              ),
                            ),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _showPassword
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                              ),
                              onPressed: () {
                                setState(() {
                                  _showPassword = !_showPassword;
                                });
                              },
                            ),
                          ),
                          validator: (value) {
                            if (value == null || value.isEmpty) {
                              return '请输入密码';
                            }
                            return null;
                          },
                        )
                      : Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextFormField(
                                controller: _captchaController,
                                focusNode: _captchaFocusNode,
                                keyboardType: TextInputType.number,
                                autofillHints: const [AutofillHints.oneTimeCode],
                                decoration: InputDecoration(
                                  labelText: '验证码',
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                    borderSide: BorderSide(
                                      color: palette.accent,
                                      width: 2,
                                    ),
                                  ),
                                ),
                                validator: (value) {
                                  if (value == null || value.isEmpty) {
                                    return '请输入验证码';
                                  }
                                  return null;
                                },
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              flex: 2,
                              child: ElevatedButton(
                                onPressed: () {
                                  if (_countdownSeconds == 0 && !_isLoading) {
                                    _sendCaptcha();
                                    FocusScope.of(context)
                                        .requestFocus(_captchaFocusNode);
                                  }
                                },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _countdownSeconds > 0
                                      ? palette.mutedText
                                      : palette.accent,
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 16),
                                ),
                                child: Text(
                                  _countdownSeconds > 0
                                      ? '${_countdownSeconds}s'
                                      : '获取验证码',
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
                _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : Container(
                        height: 50,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: ElevatedButton(
                          onPressed: _isLoading
                              ? null
                              : _currentLoginType == '3'
                                  ? _showQRCodeLogin
                                  : _login,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: palette.accent,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: Text(
                            _currentLoginType == '1'
                                ? '登录'
                                : _currentLoginType == '2'
                                    ? '验证码登录'
                                    : '二维码登录',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
