import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../models/course.dart';
import '../models/settings.dart';
import '../services/credential_vault.dart';
import '../services/platform_support.dart';

String digest(String value) => sha256.convert(utf8.encode(value)).toString();
String nonce() => List.generate(
  16,
  (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

/// Uses the desktop profile but keeps agent artifacts and jobs in separate files.
class AgentStore {
  final Directory root;
  final CredentialVault vault;
  AgentStore(String? directory)
    : root = Directory(p.absolute(directory ?? defaultRoot)),
      vault = CredentialVault(
        namespace: directory == null
            ? 'HFUTClassroom'
            : 'HFUTClassroom.agent.${digest(Platform.isWindows ? p.normalize(p.absolute(directory)).toLowerCase() : p.normalize(p.absolute(directory))).substring(0, 20)}',
      );
  static String get defaultRoot => AppPlatform.desktopProfile;
  String path(String name) => p.join(root.path, 'agent', name);
  Future<void> initialize() async {
    await Directory(path('jobs')).create(recursive: true);
    await Directory(path('artifacts')).create(recursive: true);
  }

  Future<dynamic> read(String name, {bool shared = false}) async {
    final file = File(shared ? p.join(root.path, name) : path(name));
    if (!await file.exists()) return null;
    return jsonDecode(await file.readAsString());
  }

  Future<void> write(String name, dynamic value) async {
    final file = File(path(name));
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.${nonce()}.tmp');
    try {
      await temp.writeAsString(jsonEncode(value), flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<T> locked<T>(String name, Future<T> Function() operation) async {
    final file = await File(path('$name.lock')).open(mode: FileMode.append);
    try {
      await file.lock(FileLock.blockingExclusive);
      return await operation();
    } finally {
      await file.unlock();
      await file.close();
    }
  }

  Future<AppSettings> settings() async =>
      AppSettings.fromJson(jsonMap(await read('settings.json', shared: true)));
  Future<String> secret(String key) async => await vault.read(key) ?? '';
  Future<void> setSecret(String key, String value) async =>
      value.isEmpty ? vault.delete(key) : vault.write(key, value);
  // Windows limits each credential blob to 2560 bytes. Chunk ASCII base64 safely.
  Future<void> saveChallenge(Map<String, dynamic> value) async {
    await clearChallenge();
    final encoded = base64Encode(utf8.encode(jsonEncode(value)));
    final count = (encoded.length / 2000).ceil();
    for (var i = 0; i < count; i++) {
      await setSecret(
        'cli_challenge_$i',
        encoded.substring(i * 2000, min(encoded.length, (i + 1) * 2000)),
      );
    }
    await setSecret('cli_challenge_count', '$count');
  }

  Future<Map<String, dynamic>> challenge() async {
    final count = int.tryParse(await secret('cli_challenge_count')) ?? 0;
    if (count <= 0 || count > 100) throw StateError('请先运行 auth challenge。');
    final chunks = <String>[];
    for (var i = 0; i < count; i++) {
      chunks.add(await secret('cli_challenge_$i'));
    }
    return jsonMap(jsonDecode(utf8.decode(base64Decode(chunks.join()))));
  }

  Future<void> clearChallenge() async {
    final count = int.tryParse(await secret('cli_challenge_count')) ?? 0;
    for (var i = 0; i < min(count, 100); i++) {
      await setSecret('cli_challenge_$i', '');
    }
    await setSecret('cli_challenge_count', '');
  }
}
