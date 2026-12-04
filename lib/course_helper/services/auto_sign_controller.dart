import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../models/settings.dart';
import '../../services/qr_notifier.dart';
import '../api/api_service.dart';
import '../api/course.dart';
import '../api/sign_in.dart';
import '../models/user.dart';
import '../platform.dart';
import '../session/account.dart';

/// 单条签到执行记录
class SignLogEntry {
  final DateTime time;
  final String platform;
  final String accountName;
  final bool success;
  final String detail;

  const SignLogEntry({
    required this.time,
    required this.platform,
    required this.accountName,
    required this.success,
    required this.detail,
  });
}

/// 全局自动签到控制器：
/// 监听 [PptScanner] 识别结果，无论用户当前停留在哪个页面，
/// 只要开启「识别到签到码后自动提交」，都会在冷却期外自动完成签到并写入共享记录。
class AutoSignController extends ChangeNotifier {
  final PptScanner pptScanner;
  final AppSettings Function() _settings;

  bool autoSign = true;
  bool allAccounts = false;
  bool signing = false;
  String? detectedText;
  Uint8List? detectedPreview;
  String? _lastScannerCode;
  bool _closed = false;

  final Map<String, DateTime> _cooldownMap = {};
  final List<SignLogEntry> logs = [];

  AutoSignController(this.pptScanner, this._settings) {
    pptScanner.addListener(_onPptScannerChanged);
  }

  void setAutoSign(bool value) {
    if (autoSign == value) return;
    autoSign = value;
    notifyListeners();
  }

  void setAllAccounts(bool value) {
    if (allAccounts == value) return;
    allAccounts = value;
    notifyListeners();
  }

  void clearLogs() {
    if (logs.isEmpty) return;
    logs.clear();
    notifyListeners();
  }

  void _onPptScannerChanged() {
    if (_closed) return;
    final code = pptScanner.code;
    if (code == null) {
      _lastScannerCode = null;
      return;
    }

    final changed = detectedText != code.text || detectedPreview != code.preview;
    detectedText = code.text;
    detectedPreview = code.preview;
    if (changed) notifyListeners();

    if (code.text != _lastScannerCode) {
      _lastScannerCode = code.text;
      if (autoSign) {
        unawaited(handleDetectedQr(code.text, fromAuto: true));
      }
    }
  }

  Future<void> applyLocalScanResult(String text, Uint8List? preview) async {
    detectedText = text;
    detectedPreview = preview;
    notifyListeners();
    if (autoSign) {
      await handleDetectedQr(text, fromAuto: true);
    }
  }

  static bool isSupportedSignQr(String text) =>
      text.contains('mobilelearn.chaoxing.com/widget/sign/e') ||
      text.contains('.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code');

  /// 处理识别到的二维码，冷却期内不重复自动提交。
  /// 返回非空字符串表示需要向用户提示的错误信息。
  Future<String?> handleDetectedQr(
    String qrText, {
    bool fromAuto = false,
  }) async {
    if (_closed || signing) return null;
    if (!isSupportedSignQr(qrText)) {
      return fromAuto ? null : '当前二维码不是学习通或雨课堂签到链接。';
    }

    final cooldownSeconds = _settings().qrCooldown.clamp(10, 7200);
    final lastTime = _cooldownMap[qrText];
    if (fromAuto &&
        lastTime != null &&
        DateTime.now().difference(lastTime).inSeconds < cooldownSeconds) {
      return null;
    }

    _cooldownMap[qrText] = DateTime.now();
    await _executeSignIn(qrText);
    return null;
  }

  List<User> _targetAccounts(PlatformType platform) {
    if (allAccounts) {
      return AccountManager.getAccountsForPlatform(platform);
    }
    final active = AccountManager.getActiveAccountForPlatform(platform);
    if (active != null) return [active];
    final all = AccountManager.getAccountsForPlatform(platform);
    return all.isNotEmpty ? [all.first] : const [];
  }

  Future<void> _executeSignIn(String qrText) async {
    if (_closed) return;
    signing = true;
    notifyListeners();
    try {
      if (qrText.contains('mobilelearn.chaoxing.com/widget/sign/e')) {
        await _signChaoxingQr(qrText);
      } else if (qrText.contains(
        '.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code',
      )) {
        await _signRainClassroomQr(qrText);
      }
    } finally {
      signing = false;
      if (!_closed) notifyListeners();
    }
  }

  Future<void> _signChaoxingQr(String qrText) async {
    final accounts = _targetAccounts(PlatformType.chaoxing);
    if (accounts.isEmpty) {
      _appendLog(
        platform: '学习通',
        accountName: '无账号',
        success: false,
        detail: '未检测到已登录的学习通账号',
      );
      return;
    }

    final uri = Uri.tryParse(qrText);
    final activeId = uri?.queryParameters['id'] ?? '';
    if (activeId.isEmpty) {
      _appendLog(
        platform: '学习通',
        accountName: '解析失败',
        success: false,
        detail: '二维码缺少签到活动 id 参数',
      );
      return;
    }

    try {
      final response = await ApiService.sendRequest(
        qrText,
        responseType: ResponseType.plain,
        allowRedirects: false,
      );
      final locationUrl = response?.headers['location']?.firstOrNull;
      if (locationUrl == null || locationUrl.isEmpty) {
        _appendLog(
          platform: '学习通',
          accountName: '重定向失败',
          success: false,
          detail: '未能获取学习通签到重定向地址',
        );
        return;
      }

      final locationUri = Uri.parse(locationUrl);
      final classId = locationUri.queryParameters['classId'] ?? '';
      final rcode = Uri.decodeComponent(
        locationUri.queryParameters['rcode'] ?? '',
      );
      final enc = RegExp(r'enc=([^&\s]+)').firstMatch(rcode)?.group(1);
      if (enc == null || enc.isEmpty) {
        _appendLog(
          platform: '学习通',
          accountName: '解析失败',
          success: false,
          detail: '未能从重定向地址解析 enc 参数',
        );
        return;
      }

      for (final user in accounts) {
        try {
          final result = await SignInApi(
            user,
          ).qrCodeSign('', activeId, enc, url: qrText);
          final text = (result ?? '').trim();
          final ok = text.contains('success') || text.contains('已签到');
          _appendLog(
            platform: '学习通',
            accountName: '${user.name} (${user.uid})',
            success: ok,
            detail: text.isEmpty ? '无返回内容 (classId=$classId)' : text,
          );
        } catch (e) {
          _appendLog(
            platform: '学习通',
            accountName: '${user.name} (${user.uid})',
            success: false,
            detail: '签到异常：$e',
          );
        }
      }
    } catch (e) {
      _appendLog(
        platform: '学习通',
        accountName: '请求异常',
        success: false,
        detail: '$e',
      );
    }
  }

  Future<void> _signRainClassroomQr(String qrText) async {
    final accounts = _targetAccounts(PlatformType.rainClassroom);
    if (accounts.isEmpty) {
      _appendLog(
        platform: '雨课堂',
        accountName: '无账号',
        success: false,
        detail: '未检测到已登录的雨课堂账号',
      );
      return;
    }

    final results = await ApiService.sendForEachUser(accounts, (user) async {
      final api = RCCourseApi(user);
      return await api.scan(qrText);
    });

    for (var i = 0; i < accounts.length; i++) {
      final user = accounts[i];
      final status = results[i];
      final ok = status == 0;
      final detail = switch (status) {
        0 => '签到成功',
        51203 => '动态二维码已过期 (51203)',
        null => '请求无响应',
        _ => '签到失败 (错误码: $status)',
      };
      _appendLog(
        platform: '雨课堂',
        accountName: '${user.name} (${user.uid})',
        success: ok,
        detail: detail,
      );
    }
  }

  void _appendLog({
    required String platform,
    required String accountName,
    required bool success,
    required String detail,
  }) {
    if (_closed) return;
    logs.insert(
      0,
      SignLogEntry(
        time: DateTime.now(),
        platform: platform,
        accountName: accountName,
        success: success,
        detail: detail,
      ),
    );
    notifyListeners();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    pptScanner.removeListener(_onPptScannerChanged);
    super.dispose();
  }
}
