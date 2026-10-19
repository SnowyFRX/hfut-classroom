import 'dart:io';
import 'package:path/path.dart' as p;

class AppPlatform {
  static bool get desktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  static bool get mobile => Platform.isAndroid || Platform.isIOS;
  static String toolName(String name) =>
      Platform.isWindows ? '$name.exe' : name;

  static String get desktopProfile => Platform.isWindows
      ? p.join(
          Platform.environment['APPDATA'] ?? '.',
          'com.hfut.live',
          'hfut_live',
          'HFUTClassroom',
        )
      : p.join(
          Platform.environment['XDG_DATA_HOME'] ??
              p.join(Platform.environment['HOME'] ?? '.', '.local', 'share'),
          'com.hfut.live',
          'HFUTClassroom',
        );
}
