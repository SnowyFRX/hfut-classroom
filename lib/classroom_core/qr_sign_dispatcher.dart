import 'dart:typed_data';

import '../services/qr_decode.dart';
import 'chaoxing_client.dart';
import 'models.dart';
import 'rain_client.dart';
import 'store.dart';

enum QrSignKind { chaoxing, rainClassroom, unknown }

class QrClassification {
  final QrSignKind kind;
  final String url;
  final RainServer? server;
  final String activeId;

  const QrClassification({
    required this.kind,
    required this.url,
    this.server,
    this.activeId = '',
  });

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'url': url,
        if (server != null) 'server': server!.name,
        if (activeId.isNotEmpty) 'activeId': activeId,
      };
}

class QrSignDispatchResult {
  final String? decodedText;
  final QrClassification? classification;
  final QrSignResult? signResult;
  final Uint8List? previewBytes;

  const QrSignDispatchResult({
    this.decodedText,
    this.classification,
    this.signResult,
    this.previewBytes,
  });

  bool get found => decodedText != null && decodedText!.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'found': found,
        if (decodedText != null) 'decodedText': decodedText,
        if (classification != null) 'classification': classification!.toJson(),
        if (signResult != null) 'signResult': signResult!.toJson(),
      };
}

/// 统一二维码识别与签到分发器（学习通 + 雨课堂全节点）
class QrSignDispatcher {
  final HelperStore store;
  final HeadlessChaoxingClient chaoxing;
  final HeadlessRainClient rain;
  final Duration cooldown;
  final Map<String, DateTime> _recentSigns = {};

  QrSignDispatcher(
    this.store, {
    HeadlessChaoxingClient? chaoxing,
    HeadlessRainClient? rain,
    this.cooldown = const Duration(seconds: 15),
  })  : chaoxing = chaoxing ?? HeadlessChaoxingClient(store),
        rain = rain ?? HeadlessRainClient(store);

  /// 识别二维码内容类型
  QrClassification classifyQr(String text) {
    final trimmed = text.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return QrClassification(kind: QrSignKind.unknown, url: trimmed);
    }

    final host = uri.host.toLowerCase();
    final path = uri.path;

    if (host == 'mobilelearn.chaoxing.com' && path == '/widget/sign/e') {
      return QrClassification(
        kind: QrSignKind.chaoxing,
        url: trimmed,
        activeId: uri.queryParameters['id'] ?? '',
      );
    }

    if (host.endsWith('.yuketang.cn') &&
        path.contains('/api/v3/lesson/check-in/dynamic-qr-code')) {
      return QrClassification(
        kind: QrSignKind.rainClassroom,
        url: trimmed,
        server: RainServer.fromUrl(trimmed),
      );
    }

    return QrClassification(kind: QrSignKind.unknown, url: trimmed);
  }

  /// 根据二维码文本分发签到（带冷却防重）
  Future<QrSignResult> signFromText(
    String qrText, {
    bool allAccounts = false,
  }) async {
    final classification = classifyQr(qrText);
    if (classification.kind == QrSignKind.unknown) {
      throw ArgumentError('不支持的签到二维码: $qrText');
    }

    final now = DateTime.now();
    _recentSigns.removeWhere((_, time) => now.difference(time) >= cooldown);

    final key = classification.url;
    final lastTime = _recentSigns[key];
    if (lastTime != null && now.difference(lastTime) < cooldown) {
      return QrSignResult(
        platform: classification.kind == QrSignKind.chaoxing
            ? HelperPlatform.chaoxing
            : HelperPlatform.rainClassroom,
        server: classification.server,
        url: classification.url,
        activeId: classification.activeId,
        results: const [],
        skippedByCooldown: true,
      );
    }

    _recentSigns[key] = now;

    if (classification.kind == QrSignKind.chaoxing) {
      List<HelperAccount>? accounts;
      if (!allAccounts) {
        final active = await store.activeAccount(HelperPlatform.chaoxing);
        accounts = active == null ? const [] : [active];
      }
      return chaoxing.signInByQrUrl(classification.url, accounts: accounts);
    }

    List<HelperAccount>? accounts;
    if (!allAccounts) {
      final server = classification.server ?? RainServer.yuketang;
      final matched = await store.accountsFor(
        HelperPlatform.rainClassroom,
        server: server,
      );
      if (matched.isNotEmpty) {
        final active = await store.activeAccount(HelperPlatform.rainClassroom);
        final preferred =
            active != null && active.effectiveServer == server
                ? active
                : matched.first;
        accounts = [preferred];
      } else {
        final active = await store.activeAccount(HelperPlatform.rainClassroom);
        accounts = active == null ? const [] : [active];
      }
    }
    return rain.signInByQrUrl(classification.url, accounts: accounts);
  }

  /// 从 PNG 图片字节解码二维码并可选自动执行签到
  Future<QrSignDispatchResult> signFromPng(
    Uint8List pngBytes, {
    bool allAccounts = false,
    bool autoSign = true,
  }) async {
    final pptCode = decodePptCode(pngBytes);
    final decoded = pptCode?.text ?? decodeQr(pngBytes);
    if (decoded == null || decoded.trim().isEmpty) {
      return const QrSignDispatchResult();
    }

    final classification = classifyQr(decoded);
    QrSignResult? signResult;
    if (autoSign && classification.kind != QrSignKind.unknown) {
      signResult = await signFromText(decoded, allAccounts: allAccounts);
    }

    return QrSignDispatchResult(
      decodedText: decoded,
      classification: classification,
      signResult: signResult,
      previewBytes: pptCode?.preview,
    );
  }
}
