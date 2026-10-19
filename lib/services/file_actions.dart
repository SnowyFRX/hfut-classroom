import 'dart:io';
import 'package:path/path.dart' as p;
import 'mobile_services.dart';

class FileActions {
  static Future<void> open(String path, {bool folder = false}) async {
    if (Platform.isAndroid) {
      await MobileServices.channel.invokeMethod('openFile', {'path': path});
    } else if (Platform.isWindows) {
      await Process.start(folder ? 'explorer.exe' : 'notepad.exe', [
        if (folder) '/select,',
        p.absolute(path),
      ]);
    } else {
      await Process.start('xdg-open', [
        folder ? p.dirname(p.absolute(path)) : p.absolute(path),
      ]);
    }
  }

  static Future<bool> export(String path) async =>
      await MobileServices.channel.invokeMethod<String>('exportFile', {
        'path': path,
      }) !=
      null;
}
