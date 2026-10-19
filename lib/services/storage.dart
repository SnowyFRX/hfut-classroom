import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'credential_vault.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/settings.dart';

class AppStorage {
  final Directory root;
  final CredentialVault vault;
  static final Map<String, Future<void>> _locks = {};
  static int _sequence = 0;
  AppStorage(this.root, {this.vault = const CredentialVault()});
  static Future<AppStorage> create({
    CredentialVault vault = const CredentialVault(),
  }) async {
    final support = await getApplicationSupportDirectory();
    final root = Directory(p.join(support.path, 'HFUTClassroom'));
    await root.create(recursive: true);
    return AppStorage(root, vault: vault);
  }

  Future<dynamic> readJson(String filename) async {
    for (final suffix in ['', '.bak']) {
      final file = File(p.join(root.path, '$filename$suffix'));
      if (!await file.exists()) continue;
      try {
        return jsonDecode(await file.readAsString());
      } on FormatException {
        // A failed/old write must not make a valid backup disappear.
      }
    }
    return null;
  }

  /// Serialize both separate windows/processes and storage objects in one VM.
  Future<T> exclusive<T>(String name, Future<T> Function() operation) async {
    final absolute = p.normalize(p.absolute(root.path));
    final key = Platform.isWindows ? absolute.toLowerCase() : absolute;
    final lockKey = '$key:$name';
    final previous = _locks[lockKey] ?? Future<void>.value();
    final release = Completer<void>();
    final pending = previous.catchError((_) {}).then((_) => release.future);
    _locks[lockKey] = pending;
    await previous.catchError((_) {});
    RandomAccessFile? handle;
    try {
      final nameHash = sha256.convert(utf8.encode(name)).toString();
      final lock = File(p.join(root.path, '.locks', '$nameHash.lock'));
      await lock.parent.create(recursive: true);
      handle = await lock.open(mode: FileMode.append);
      await handle.lock(FileLock.blockingExclusive);
      return await operation();
    } finally {
      try {
        try {
          await handle?.unlock();
        } finally {
          await handle?.close();
        }
      } finally {
        release.complete();
        if (identical(_locks[lockKey], pending)) _locks.remove(lockKey);
      }
    }
  }

  Future<void> writeJson(String filename, dynamic data) {
    final encoded = jsonEncode(data);
    return exclusive('json:$filename', () async {
      final destination = File(p.join(root.path, filename));
      await destination.parent.create(recursive: true);
      final temp = File('${destination.path}.$pid.${_sequence++}.tmp');
      try {
        await temp.writeAsString(encoded, flush: true);
        if (await destination.exists()) {
          try {
            jsonDecode(await destination.readAsString());
            final backupTemp = File('${temp.path}.bak');
            try {
              await destination.copy(backupTemp.path);
              await backupTemp.rename('${destination.path}.bak');
            } finally {
              if (await backupTemp.exists()) await backupTemp.delete();
            }
          } on FormatException {
            // Keep the previous valid backup when the main file is corrupt.
          }
        }
        await temp.rename(destination.path);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    });
  }

  Future<AppSettings> loadSettings() async {
    final raw = await readJson('settings.json');
    final settings = AppSettings.fromJson(
      raw is Map ? Map<String, dynamic>.from(raw) : {},
    );
    if (settings.downloadDirectory.isEmpty) {
      final downloads = Platform.isAndroid
          ? root
          : await getDownloadsDirectory() ?? root;
      settings.downloadDirectory = p.join(downloads.path, 'HFUT课堂');
    }
    return settings;
  }

  Future<void> saveSettings(AppSettings value) =>
      writeJson('settings.json', value.toJson());
  Future<String> secret(String key) async => await vault.read(key) ?? '';
  Future<void> setSecret(String key, String value) async {
    if (value.isEmpty) {
      await vault.delete(key);
    } else {
      await vault.write(key, value);
    }
  }
}
