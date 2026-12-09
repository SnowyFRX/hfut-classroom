import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 公网配对码中转服务（纯 dart:io，无持久化）。
///
/// 只在内存里保存「查询键 → AES-GCM 密文」，有效期最长 15 分钟，领取一次即删除。
/// 查询键由配对码经 PBKDF2 派生，服务端无法从中还原配对码或解密内容。
class PairBrokerServer {
  static const int maxBlobBytes = 16 * 1024;
  static const int maxEntries = 5000;
  static const Duration minTtl = Duration(minutes: 1);
  static const Duration maxTtl = Duration(minutes: 15);
  static const Duration _window = Duration(minutes: 10);

  final bool trustProxy;
  final DateTime Function() _now;
  final _entries = <String, _Entry>{};
  final _limits = <String, _RateWindow>{};
  HttpServer? _http;
  Timer? _sweep;

  PairBrokerServer({this.trustProxy = true, DateTime Function()? clock})
    : _now = clock ?? (() => DateTime.now().toUtc());

  int get port => _http?.port ?? 0;
  int get activeCodes => _entries.length;

  Future<int> start({String host = '127.0.0.1', int port = 18780}) async {
    final server = _http = await HttpServer.bind(host, port);
    server.idleTimeout = const Duration(seconds: 20);
    server.listen((request) => unawaited(_handle(request)));
    _sweep = Timer.periodic(const Duration(seconds: 30), (_) => sweep());
    return server.port;
  }

  Future<void> close() async {
    _sweep?.cancel();
    await _http?.close(force: true);
    _http = null;
    _entries.clear();
  }

  void sweep() {
    final now = _now();
    _entries.removeWhere((_, e) => now.isAfter(e.expiresAt.add(_grace)));
    _limits.removeWhere((_, w) => w.idle(now));
  }

  static const Duration _grace = Duration(minutes: 2);

  String _clientIp(HttpRequest request) {
    final remote = request.connectionInfo?.remoteAddress;
    if (trustProxy && remote != null && remote.isLoopback) {
      final real = request.headers.value('X-Real-IP')?.trim() ?? '';
      if (real.isNotEmpty && real.length <= 64) return real;
    }
    return remote?.address ?? 'unknown';
  }

  /// 按 IP 与全局计数的 10 分钟滑动窗口限流，超出返回 false
  bool _allow(String bucket, int limit) {
    final now = _now();
    final window = _limits.putIfAbsent(bucket, _RateWindow.new);
    return window.hit(now, limit);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('Referrer-Policy', 'no-referrer');
    final path = request.uri.path;
    final ip = _clientIp(request);
    try {
      if (path == '/healthz' && request.method == 'GET') {
        return await _send(response, {'broker': true, 'version': 1});
      }
      if (request.method != 'POST') throw const _Fault(404, '接口不存在');
      final body = await _body(request);
      switch (path) {
        case '/v1/probe':
          if (!_allow('probe|$ip', 120)) throw const _Fault(429, '请求过于频繁');
          return await _send(response, {
            'ip': ip,
            'time': _now().toIso8601String(),
          });
        case '/v1/codes':
          return await _create(response, ip, body);
        case '/v1/codes/claim':
          return await _claim(response, ip, body);
        case '/v1/codes/status':
          return await _status(response, ip, body);
        case '/v1/codes/cancel':
          return await _cancel(response, ip, body);
      }
      throw const _Fault(404, '接口不存在');
    } on _Fault catch (fault) {
      await _send(response, fault.message, status: fault.code);
    } on FormatException {
      await _send(response, '请求格式无效', status: 400);
    } on TimeoutException {
      await _send(response, '请求超时', status: 408);
    } catch (_) {
      await _send(response, '配对服务暂时不可用', status: 500);
    }
  }

  static final _lookupPattern = RegExp(r'^[a-f0-9]{64}$');
  static final _blobPattern = RegExp(r'^[A-Za-z0-9_\-=]+$');

  String _lookup(Map<String, dynamic> body) {
    final lookup = '${body['lookup'] ?? ''}';
    if (!_lookupPattern.hasMatch(lookup)) throw const _Fault(400, '查询键无效');
    return lookup;
  }

  static String _label(Object? raw) {
    final text = '${raw ?? ''}'.replaceAll(RegExp(r'[\x00-\x1f<>]'), '').trim();
    return text.length > 48 ? text.substring(0, 48) : text;
  }

  Future<void> _create(
    HttpResponse response,
    String ip,
    Map<String, dynamic> body,
  ) async {
    if (!_allow('create|$ip', 30)) throw const _Fault(429, '生成配对码过于频繁，请稍后再试');
    final lookup = _lookup(body);
    final blob = '${body['blob'] ?? ''}';
    if (blob.isEmpty ||
        blob.length > maxBlobBytes ||
        !_blobPattern.hasMatch(blob)) {
      throw const _Fault(400, '配对数据无效');
    }
    sweep();
    if (_entries.length >= maxEntries) throw const _Fault(503, '配对服务繁忙，请稍后再试');
    if (_entries.containsKey(lookup)) throw const _Fault(409, '配对码冲突，请重新生成');
    final ttlSeconds = int.tryParse('${body['ttl'] ?? ''}') ?? 600;
    final ttl = Duration(
      seconds: ttlSeconds.clamp(minTtl.inSeconds, maxTtl.inSeconds),
    );
    final manage = _token();
    final expires = _now().add(ttl);
    _entries[lookup] = _Entry(
      blob: blob,
      manageHash: _hash(manage),
      expiresAt: expires,
      label: _label(body['label']),
    );
    await _send(response, {
      'manage': manage,
      'expiresAt': expires.toIso8601String(),
    }, status: 201);
  }

  Future<void> _claim(
    HttpResponse response,
    String ip,
    Map<String, dynamic> body,
  ) async {
    // 先检查是否已被限流，避免靠大量猜测穷举配对码
    if (_limits['miss|$ip']?.full(_now(), 20) == true ||
        _limits['miss|*']?.full(_now(), 600) == true) {
      throw const _Fault(429, '输入错误次数过多，请 10 分钟后再试');
    }
    final lookup = _lookup(body);
    final entry = _entries[lookup];
    final now = _now();
    if (entry == null || entry.blob == null || now.isAfter(entry.expiresAt)) {
      _allow('miss|$ip', 1 << 30);
      _allow('miss|*', 1 << 30);
      if (entry != null && entry.blob == null) {
        throw const _Fault(410, '该配对码已被使用，请让对方重新生成');
      }
      throw const _Fault(404, '配对码不存在或已过期');
    }
    final blob = entry.blob!;
    entry
      ..blob = null
      ..claimedAt = now
      ..claimedBy = _label(body['label']);
    await _send(response, {'blob': blob, 'label': entry.label});
  }

  _Entry _managed(Map<String, dynamic> body) {
    final entry = _entries[_lookup(body)];
    final manage = '${body['manage'] ?? ''}';
    if (entry == null || !_constantEquals(_hash(manage), entry.manageHash)) {
      throw const _Fault(404, '配对码不存在或已过期');
    }
    return entry;
  }

  Future<void> _status(
    HttpResponse response,
    String ip,
    Map<String, dynamic> body,
  ) async {
    if (!_allow('status|$ip', 900)) throw const _Fault(429, '请求过于频繁');
    final entry = _managed(body);
    final state = entry.claimedAt != null
        ? 'claimed'
        : (_now().isAfter(entry.expiresAt) ? 'expired' : 'waiting');
    await _send(response, {
      'state': state,
      'expiresAt': entry.expiresAt.toIso8601String(),
      if (entry.claimedAt != null)
        'claimedAt': entry.claimedAt!.toIso8601String(),
      if (entry.claimedBy.isNotEmpty) 'claimedBy': entry.claimedBy,
    });
  }

  Future<void> _cancel(
    HttpResponse response,
    String ip,
    Map<String, dynamic> body,
  ) async {
    if (!_allow('status|$ip', 900)) throw const _Fault(429, '请求过于频繁');
    _managed(body);
    _entries.remove(body['lookup']);
    await _send(response, {'cancelled': true});
  }

  Future<Map<String, dynamic>> _body(HttpRequest request) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in request.timeout(const Duration(seconds: 8))) {
      buffer.add(chunk);
      if (buffer.length > maxBlobBytes + 2048) {
        throw const _Fault(413, '请求内容过长');
      }
    }
    if (buffer.isEmpty) return {};
    final decoded = jsonDecode(utf8.decode(buffer.takeBytes()));
    if (decoded is! Map) throw const _Fault(400, '需要 JSON 对象');
    return Map<String, dynamic>.from(decoded);
  }

  Future<void> _send(
    HttpResponse response,
    Object? data, {
    int status = 200,
  }) async {
    try {
      response.statusCode = status;
      response.headers.contentType = ContentType.json;
      response.write(
        jsonEncode(
          status < 400
              ? {'success': true, 'data': data}
              : {'success': false, 'code': status, 'message': data},
        ),
      );
      await response.close();
    } catch (_) {
      // 客户端已断开
    }
  }

  static String _token() {
    final rng = Random.secure();
    return List.generate(
      24,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  static String _hash(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  static bool _constantEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}

class _Entry {
  String? blob;
  final String manageHash;
  final DateTime expiresAt;
  final String label;
  DateTime? claimedAt;
  String claimedBy = '';
  _Entry({
    required this.blob,
    required this.manageHash,
    required this.expiresAt,
    required this.label,
  });
}

class _RateWindow {
  final Queue<DateTime> _hits = Queue();

  void _trim(DateTime now) {
    while (_hits.isNotEmpty &&
        now.difference(_hits.first) > PairBrokerServer._window) {
      _hits.removeFirst();
    }
  }

  bool full(DateTime now, int limit) {
    _trim(now);
    return _hits.length >= limit;
  }

  bool hit(DateTime now, int limit) {
    _trim(now);
    if (_hits.length >= limit) return false;
    _hits.addLast(now);
    return true;
  }

  bool idle(DateTime now) {
    _trim(now);
    return _hits.isEmpty;
  }
}

class _Fault implements Exception {
  final int code;
  final String message;
  const _Fault(this.code, this.message);
}
