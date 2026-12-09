import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

import '../cli/store.dart';

/// 中继端保存的学校账号：账号名明文，密码与会话令牌用管理密钥派生的 AES-256-GCM 加密。
///
/// 只防数据目录被单独拷走或备份外泄；同一系统用户若同时能读 relay.env，仍可解密。
class RelaySchoolAccount {
  static const String fileName = 'relay-school.json';
  static final Uint8List _aad = Uint8List.fromList(
    utf8.encode('hfut-relay/school-account/v1'),
  );

  final AgentStore store;
  final Uint8List _key;

  String username = '';
  String _password = '';
  String sessionToken = '';
  DateTime? lastLoginAt;
  String lastError = '';

  /// 自动续登因密码错误等原因停用，需用户重新提交账号
  bool autoReloginBlocked = false;

  RelaySchoolAccount(this.store, String ownerKey)
    : _key = Uint8List.fromList(
        sha256.convert(utf8.encode('hfut-relay/school-key|$ownerKey')).bytes,
      );

  bool get hasPassword => username.isNotEmpty && _password.isNotEmpty;
  String get password => _password;

  Future<void> load() async {
    final raw = await store.read(fileName);
    if (raw is! Map) return;
    username = '${raw['username'] ?? ''}';
    _password = _open('${raw['password'] ?? ''}');
    sessionToken = _open('${raw['session'] ?? ''}');
    lastLoginAt = DateTime.tryParse('${raw['lastLoginAt'] ?? ''}');
    lastError = '${raw['lastError'] ?? ''}';
    autoReloginBlocked = raw['autoReloginBlocked'] == true;
    // 管理密钥更换后旧密文无法解开：视为未保存
    if (_password.isEmpty) autoReloginBlocked = false;
  }

  Future<void> save() => store.write(fileName, {
    'username': username,
    if (_password.isNotEmpty) 'password': _seal(_password),
    if (sessionToken.isNotEmpty) 'session': _seal(sessionToken),
    if (lastLoginAt != null)
      'lastLoginAt': lastLoginAt!.toUtc().toIso8601String(),
    if (lastError.isNotEmpty) 'lastError': lastError,
    'autoReloginBlocked': autoReloginBlocked,
  });

  void setCredentials(String user, String password, {required bool remember}) {
    username = user.trim();
    _password = remember ? password : '';
    autoReloginBlocked = false;
  }

  void forgetPassword() {
    _password = '';
    autoReloginBlocked = false;
  }

  Map<String, dynamic> publicStatus({required bool loggedIn}) => {
    'loggedIn': loggedIn,
    'username': username,
    'rememberPassword': hasPassword,
    'autoRelogin': hasPassword && !autoReloginBlocked,
    if (lastLoginAt != null)
      'lastLoginAt': lastLoginAt!.toUtc().toIso8601String(),
    if (lastError.isNotEmpty) 'lastError': lastError,
  };

  String _seal(String plain) {
    final rng = Random.secure();
    final nonce = Uint8List.fromList(
      List.generate(12, (_) => rng.nextInt(256)),
    );
    final cipher = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(_key), 128, nonce, _aad));
    final out = cipher.process(Uint8List.fromList(utf8.encode(plain)));
    return base64Url.encode([...nonce, ...out]);
  }

  String _open(String sealed) {
    if (sealed.isEmpty) return '';
    try {
      final bytes = base64Url.decode(base64Url.normalize(sealed));
      final cipher = GCMBlockCipher(AESEngine())
        ..init(
          false,
          AEADParameters(
            KeyParameter(_key),
            128,
            Uint8List.fromList(bytes.sublist(0, 12)),
            _aad,
          ),
        );
      return utf8.decode(cipher.process(Uint8List.fromList(bytes.sublist(12))));
    } catch (_) {
      return '';
    }
  }
}

/// 无系统密钥库（无头 Linux 没有 Secret Service）时的中继密钥存储：
/// 与学校账号同样用管理密钥派生的 AES-256-GCM 加密，保存在数据目录。
class RelaySealedSecrets {
  static const String fileName = 'relay-secrets.json';
  final AgentStore store;
  final RelaySchoolAccount _crypto;
  Map<String, String>? _cache;

  RelaySealedSecrets(this.store, String ownerKey)
    : _crypto = RelaySchoolAccount(store, ownerKey);

  Future<Map<String, String>> _load() async {
    final cached = _cache;
    if (cached != null) return cached;
    final raw = await store.read(fileName);
    final values = <String, String>{};
    if (raw is Map) {
      for (final entry in raw.entries) {
        final plain = _crypto._open('${entry.value}');
        if (plain.isNotEmpty) values['${entry.key}'] = plain;
      }
    }
    return _cache = values;
  }

  Future<String> read(String name) async => (await _load())[name] ?? '';

  Future<void> write(String name, String value) async {
    final values = await _load();
    if (value.isEmpty) {
      values.remove(name);
    } else {
      values[name] = value;
    }
    await store.write(fileName, {
      for (final e in values.entries) e.key: _crypto._seal(e.value),
    });
  }
}
