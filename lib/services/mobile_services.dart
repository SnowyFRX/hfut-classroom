import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'credential_vault.dart';
import 'process_tools.dart';
import 'tool_process.dart';

class MobileServices {
  static const channel = MethodChannel('com.hfut.live/platform');
  static final _sessions = <String, _MobileToolProcess>{};
  static int _sequence = 0;

  static Future<void> updateBackgroundStatus({
    required String title,
    required String text,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await channel.invokeMethod<void>('updateBackgroundStatus', {
        'title': title,
        'text': text,
      });
    } catch (_) {}
  }

  static Future<void> showAlertNotification({
    required String title,
    required String body,
    int? id,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await channel.invokeMethod<void>('showAlertNotification', {
        if (id != null) 'id': id,
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }

  static Future<({bool notificationGranted, bool ignoringBatteryOptimizations})>
  getPermissionStatus() async {
    if (!Platform.isAndroid) {
      return (notificationGranted: true, ignoringBatteryOptimizations: true);
    }
    try {
      final raw = await channel.invokeMethod<Map<Object?, Object?>>(
        'getPermissionStatus',
      );
      return (
        notificationGranted: raw?['notificationGranted'] == true,
        ignoringBatteryOptimizations:
            raw?['ignoringBatteryOptimizations'] == true,
      );
    } catch (_) {
      return (notificationGranted: false, ignoringBatteryOptimizations: false);
    }
  }

  static Future<void> openPermissionSettings(String target) async {
    if (!Platform.isAndroid) return;
    try {
      await channel.invokeMethod<void>('openPermissionSettings', {
        'target': target,
      });
    } catch (_) {}
  }

  static Future<String> readCrashLog() async {
    if (!Platform.isAndroid) return '';
    try {
      return (await channel.invokeMethod<String>('readCrashLog')) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> clearCrashLog() async {
    if (!Platform.isAndroid) return;
    try {
      await channel.invokeMethod<void>('clearCrashLog');
    } catch (_) {}
  }

  static void initialize() {
    ProcessTools.nativeStart = _start;
    channel.setMethodCallHandler((call) async {
      if (call.method != 'mediaEvent') return;
      final data = Map<String, dynamic>.from(call.arguments as Map);
      final process = _sessions['${data['id']}'];
      if (process == null) return;
      switch (data['stream']) {
        case 'stdout':
          process.output.add(utf8.encode('${data['text']}'));
        case 'stderr':
          process.errors.add(utf8.encode('${data['text']}'));
        case 'exit':
          process.finish((data['code'] as num).toInt());
          _sessions.remove(data['id']);
      }
    });
  }

  static Future<ToolProcess> _start(String tool, List<String> args) async {
    final id = '${_sequence++}';
    final process = _MobileToolProcess(id);
    _sessions[id] = process;
    try {
      await channel.invokeMethod('startMedia', {
        'id': id,
        'tool': tool,
        'args': args,
      });
      return process;
    } catch (_) {
      process.finish(1);
      _sessions.remove(id);
      rethrow;
    }
  }
}

class AndroidCredentialVault extends CredentialVault {
  const AndroidCredentialVault({super.namespace});
  Map<String, String> arguments(String key) => {
    'namespace': namespace,
    'key': key,
  };
  @override
  Future<String?> read(String key) =>
      MobileServices.channel.invokeMethod<String>('readSecret', arguments(key));
  @override
  Future<void> write(String key, String value) => MobileServices.channel
      .invokeMethod('writeSecret', {...arguments(key), 'value': value});
  @override
  Future<void> delete(String key) =>
      MobileServices.channel.invokeMethod('deleteSecret', arguments(key));
}

class _MobileToolProcess implements ToolProcess {
  final String id;
  final output = StreamController<List<int>>();
  final errors = StreamController<List<int>>();
  final done = Completer<int>();
  _MobileToolProcess(this.id);
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => done.future;
  void finish(int code) {
    if (done.isCompleted) return;
    unawaited(output.close());
    unawaited(errors.close());
    done.complete(code);
  }

  @override
  bool kill() {
    if (done.isCompleted) return false;
    unawaited(_cancel());
    return true;
  }

  Future<void> _cancel() async {
    try {
      await MobileServices.channel.invokeMethod('cancelMedia', {'id': id});
    } on MissingPluginException {
      // The host may already be gone during activity/engine teardown.
    } on PlatformException {
      // A session may finish while its cancellation is in flight.
    }
  }
}
