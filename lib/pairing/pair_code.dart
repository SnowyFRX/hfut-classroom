import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// 默认的公网配对码中转服务（随客户端内置，用户无需填写）
const String defaultPairBrokerUrl = 'https://livekit.acgzjd.cn/rdv';

/// 8 位短配对码：Crockford Base32（去掉 I、L、O、U），约 40 bit 随机量。
///
/// 中转服务只见到由配对码慢哈希得到的查询键和 AES-GCM 密文，看不到配对码本身，
/// 也就解不开其中的设备凭据和 P2P 密钥。
class PairCode {
  static const String alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const int length = 8;
  static const int _iterations = 20000;
  static final Uint8List _salt = Uint8List.fromList(
    utf8.encode('hfut-classroom/pair-code/v1'),
  );
  static final Uint8List _aad = Uint8List.fromList(
    utf8.encode('hfut-classroom/pair-bundle/v1'),
  );

  /// 规范化后的 8 位码（不含分隔符）
  final String value;

  PairCode._(this.value);

  static PairCode generate([Random? random]) {
    final rng = random ?? Random.secure();
    return PairCode._(
      List.generate(
        length,
        (_) => alphabet[rng.nextInt(alphabet.length)],
      ).join(),
    );
  }

  /// 解析用户输入：忽略空格与连字符，不区分大小写，O→0、I/L→1。
  static PairCode? tryParse(String input) {
    final buffer = StringBuffer();
    for (final rune in input.toUpperCase().runes) {
      var ch = String.fromCharCode(rune);
      if (ch == ' ' || ch == '-' || ch == '‐' || ch == '—') {
        continue;
      }
      ch = switch (ch) {
        'O' => '0',
        'I' || 'L' => '1',
        _ => ch,
      };
      if (!alphabet.contains(ch)) return null;
      buffer.write(ch);
    }
    final text = buffer.toString();
    return text.length == length ? PairCode._(text) : null;
  }

  /// 展示格式 `XXXX-XXXX`
  String get display => '${value.substring(0, 4)}-${value.substring(4)}';

  @override
  String toString() => display;

  /// 由配对码派生 AES 密钥与查询键（PBKDF2-HMAC-SHA256），计算较慢，放到后台执行
  Future<PairCodeKeys> derive() {
    final code = value;
    return Isolate.run(() => deriveSync(code));
  }

  static PairCodeKeys deriveSync(String code) {
    final kdf = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
      ..init(Pbkdf2Parameters(_salt, _iterations, 64));
    final out = kdf.process(Uint8List.fromList(utf8.encode(code)));
    final lookup = SHA256Digest().process(
      Uint8List.fromList([...utf8.encode('lookup|'), ...out.sublist(32)]),
    );
    return PairCodeKeys(Uint8List.fromList(out.sublist(0, 32)), _hex(lookup));
  }

  static String seal(PairCodeKeys keys, Map<String, dynamic> payload) {
    final nonce = _randomBytes(12);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(keys.key), 128, nonce, _aad));
    final sealed = cipher.process(
      Uint8List.fromList(utf8.encode(jsonEncode(payload))),
    );
    return base64Url.encode([...nonce, ...sealed]);
  }

  static Map<String, dynamic> open(PairCodeKeys keys, String blob) {
    final bytes = base64Url.decode(base64Url.normalize(blob.trim()));
    if (bytes.length < 12 + 16) throw const PairCodeException('配对数据已损坏');
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        false,
        AEADParameters(
          KeyParameter(keys.key),
          128,
          Uint8List.fromList(bytes.sublist(0, 12)),
          _aad,
        ),
      );
    try {
      final plain = cipher.process(Uint8List.fromList(bytes.sublist(12)));
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is! Map) throw const PairCodeException('配对数据格式无效');
      return Map<String, dynamic>.from(decoded);
    } on InvalidCipherTextException {
      throw const PairCodeException('配对码与数据不匹配');
    }
  }

  static Uint8List _randomBytes(int n) {
    final rng = Random.secure();
    return Uint8List.fromList(List.generate(n, (_) => rng.nextInt(256)));
  }

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

class PairCodeKeys {
  final Uint8List key;
  final String lookup;
  const PairCodeKeys(this.key, this.lookup);
}

class PairCodeException implements Exception {
  final String message;
  const PairCodeException(this.message);
  @override
  String toString() => message;
}

/// 已发布到中转服务、等待新设备输入的配对码
class PairTicket {
  final PairCode code;
  final String lookup;
  final String manageToken;
  final DateTime expiresAt;
  const PairTicket({
    required this.code,
    required this.lookup,
    required this.manageToken,
    required this.expiresAt,
  });
}

enum PairTicketState { waiting, claimed, expired }

class PairTicketStatus {
  final PairTicketState state;
  final String claimedBy;
  const PairTicketStatus(this.state, {this.claimedBy = ''});
}

class BrokerProbe {
  final String publicIp;
  final DateTime serverTime;
  final Duration roundTrip;
  const BrokerProbe(this.publicIp, this.serverTime, this.roundTrip);

  /// 本机时钟与服务器时钟的偏差（已扣除一半往返时延）
  Duration clockSkew(DateTime localAtResponse) =>
      localAtResponse.toUtc().difference(serverTime) -
      Duration(microseconds: roundTrip.inMicroseconds ~/ 2);
}

/// 配对码中转服务客户端（纯 dart:io，CLI 与 App 共用）
class PairBrokerClient {
  final Uri base;
  final Duration timeout;

  PairBrokerClient(String baseUrl, {this.timeout = const Duration(seconds: 12)})
    : base = Uri.parse(
        baseUrl.trim().isEmpty
            ? defaultPairBrokerUrl
            : baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
      );

  Uri _resolve(String path) => base.replace(path: '${base.path}$path');

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.postUrl(_resolve(path)).timeout(timeout);
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
      final response = await request.close().timeout(timeout);
      final text = await utf8.decodeStream(response).timeout(timeout);
      Map<String, dynamic> data = const {};
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } catch (_) {}
      if (response.statusCode >= 400 || data['success'] != true) {
        throw PairCodeException(
          '${data['message'] ?? _statusText(response.statusCode)}',
        );
      }
      final payload = data['data'];
      return payload is Map ? Map<String, dynamic>.from(payload) : {};
    } on PairCodeException {
      rethrow;
    } on TimeoutException {
      throw const PairCodeException('连接配对服务器超时，请检查网络');
    } on SocketException {
      throw const PairCodeException('无法连接配对服务器，请检查网络');
    } on HandshakeException {
      throw const PairCodeException('配对服务器证书校验失败，请检查系统时间或网络代理');
    } on HttpException {
      throw const PairCodeException('配对服务器连接中断，请重试');
    } finally {
      client.close(force: true);
    }
  }

  static String _statusText(int code) => switch (code) {
    404 => '配对服务不可用（404）',
    429 => '尝试过于频繁，请稍后再试',
    502 || 503 || 504 => '配对服务器暂时不可用，请稍后再试',
    _ => '配对服务器返回错误（$code）',
  };

  /// 把连接参数加密后发布为配对码
  Future<PairTicket> publish(
    Map<String, dynamic> payload, {
    Duration ttl = const Duration(minutes: 10),
    String label = '',
  }) async {
    final code = PairCode.generate();
    final keys = await code.derive();
    final blob = PairCode.seal(keys, payload);
    final data = await _post('/v1/codes', {
      'lookup': keys.lookup,
      'blob': blob,
      'ttl': ttl.inSeconds,
      if (label.isNotEmpty) 'label': label,
    });
    final expires =
        DateTime.tryParse('${data['expiresAt'] ?? ''}') ??
        DateTime.now().toUtc().add(ttl);
    return PairTicket(
      code: code,
      lookup: keys.lookup,
      manageToken: '${data['manage'] ?? ''}',
      expiresAt: expires,
    );
  }

  /// 新设备输入配对码后领取并解密连接参数（一次性）
  Future<Map<String, dynamic>> claim(PairCode code, {String label = ''}) async {
    final keys = await code.derive();
    final data = await _post('/v1/codes/claim', {
      'lookup': keys.lookup,
      if (label.isNotEmpty) 'label': label,
    });
    return PairCode.open(keys, '${data['blob'] ?? ''}');
  }

  Future<PairTicketStatus> status(PairTicket ticket) async {
    final data = await _post('/v1/codes/status', {
      'lookup': ticket.lookup,
      'manage': ticket.manageToken,
    });
    final state = switch ('${data['state']}') {
      'claimed' => PairTicketState.claimed,
      'waiting' => PairTicketState.waiting,
      _ => PairTicketState.expired,
    };
    return PairTicketStatus(state, claimedBy: '${data['claimedBy'] ?? ''}');
  }

  Future<void> cancel(PairTicket ticket) async {
    await _post('/v1/codes/cancel', {
      'lookup': ticket.lookup,
      'manage': ticket.manageToken,
    });
  }

  /// 连接辅助：检测配对服务器可达性、本机公网出口 IP 与服务器时间
  Future<BrokerProbe> probe() async {
    final started = DateTime.now();
    final data = await _post('/v1/probe', const {});
    final rtt = DateTime.now().difference(started);
    return BrokerProbe(
      '${data['ip'] ?? ''}',
      DateTime.tryParse('${data['time'] ?? ''}')?.toUtc() ??
          DateTime.now().toUtc(),
      rtt,
    );
  }
}
