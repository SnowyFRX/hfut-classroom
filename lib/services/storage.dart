import 'dart:convert';
import 'dart:io';
import 'credential_vault.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/settings.dart';

class AppStorage {
  final Directory root;
  final CredentialVault vault;
  final Map<String, Future<void>> _writes = {};
  AppStorage(this.root, {this.vault = const CredentialVault()});
  static Future<AppStorage> create() async {
    final support = await getApplicationSupportDirectory();
    final root = Directory(p.join(support.path, 'HFUTClassroom'));
    await root.create(recursive: true);
    return AppStorage(root);
  }

  Future<dynamic> readJson(String filename) async {
    final file = File(p.join(root.path, filename));
    if (!await file.exists()) return null;
    try {
      return jsonDecode(await file.readAsString());
    } on FormatException {
      return null;
    }
  }

  Future<void> writeJson(String filename, dynamic data) async {
    final encoded = jsonEncode(data);
    final previous = _writes[filename] ?? Future<void>.value();
    final pending = previous.catchError((_) {}).then((_) async {
      final destination = File(p.join(root.path, filename));
      final temp = File('${destination.path}.tmp');
      await temp.writeAsString(encoded, flush: true);
      await temp.rename(destination.path);
    });
    _writes[filename] = pending;
    try {
      await pending;
    } finally {
      if (identical(_writes[filename], pending)) _writes.remove(filename);
    }
  }

  Future<AppSettings> loadSettings() async {
    final raw = await readJson('settings.json');
    final settings = AppSettings.fromJson(
      raw is Map ? Map<String, dynamic>.from(raw) : {},
    );
    if (settings.downloadDirectory.isEmpty) {
      final downloads = await getDownloadsDirectory() ?? root;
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
