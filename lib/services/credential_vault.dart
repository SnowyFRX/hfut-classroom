import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// Windows uses Credential Manager; Linux uses the desktop Secret Service.
/// The Android host supplies a Keystore-backed subclass without a Flutter
/// dependency here, so the desktop CLI remains a standalone Dart executable.
class CredentialVault {
  final String namespace;
  const CredentialVault({this.namespace = 'HFUTClassroom'});
  Future<String?> read(String key) async {
    if (Platform.isLinux) return _linux('lookup', key);
    if (!Platform.isWindows) throw UnsupportedError('当前平台未配置安全凭据存储。');
    // Resolve the lazy kernel32 binding before a credential call can set last-error.
    GetLastError();
    return using((arena) {
      final target = '$namespace:$key'.toNativeUtf16(allocator: arena);
      final result = arena<Pointer<CREDENTIAL>>();
      if (CredRead(target, CRED_TYPE_GENERIC, 0, result) == 0) {
        final code = GetLastError();
        if (code == ERROR_NOT_FOUND) return null;
        throw StateError('读取 Windows 凭据失败（$code）。');
      }
      try {
        final credential = result.value.ref;
        return utf8.decode(
          credential.CredentialBlob.asTypedList(credential.CredentialBlobSize),
        );
      } finally {
        CredFree(result.value);
      }
    });
  }

  Future<void> write(String key, String value) async {
    if (Platform.isLinux) {
      await _linux('store', key, value);
      return;
    }
    if (!Platform.isWindows) throw UnsupportedError('当前平台未配置安全凭据存储。');
    GetLastError();
    final bytes = utf8.encode(value);
    if (bytes.length > 2560) throw StateError('凭据超过 Windows 存储长度限制。');
    using((arena) {
      final credential = arena<CREDENTIAL>();
      final blob = arena<Uint8>(bytes.length);
      blob.asTypedList(bytes.length).setAll(0, bytes);
      credential.ref
        ..Type = CRED_TYPE_GENERIC
        ..TargetName = '$namespace:$key'.toNativeUtf16(allocator: arena)
        ..UserName = namespace.toNativeUtf16(allocator: arena)
        ..CredentialBlob = blob
        ..CredentialBlobSize = bytes.length
        ..Persist = CRED_PERSIST_LOCAL_MACHINE;
      if (CredWrite(credential, 0) == 0) {
        throw StateError('保存 Windows 凭据失败（${GetLastError()}）。');
      }
    });
  }

  Future<void> delete(String key) async {
    if (Platform.isLinux) {
      await _linux('clear', key);
      return;
    }
    if (!Platform.isWindows) throw UnsupportedError('当前平台未配置安全凭据存储。');
    GetLastError();
    using((arena) {
      if (CredDelete(
                '$namespace:$key'.toNativeUtf16(allocator: arena),
                CRED_TYPE_GENERIC,
                0,
              ) ==
              0 &&
          GetLastError() != ERROR_NOT_FOUND) {
        throw StateError('删除 Windows 凭据失败（${GetLastError()}）。');
      }
    });
  }

  Future<String?> _linux(String operation, String key, [String? value]) async {
    Process process;
    try {
      process = await Process.start('secret-tool', [
        operation,
        if (operation == 'store') '--label=工大课堂直播姬',
        'application',
        'com.hfut.live',
        'namespace',
        namespace,
        'key',
        key,
      ]);
    } on ProcessException {
      throw StateError('请安装 libsecret-tools，并启用桌面密钥环服务。');
    }
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    if (value != null) process.stdin.write(value);
    await process.stdin.close();
    final code = await process.exitCode.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        process.kill();
        throw StateError('密钥环未响应，请解锁桌面密钥环后重试。');
      },
    );
    final text = await output;
    final error = await errors;
    if (code != 0) {
      if (code == 1 && error.trim().isEmpty && operation != 'store') {
        return null;
      }
      throw StateError('无法访问桌面密钥环，请确认 Secret Service 已运行且已解锁。');
    }
    return operation == 'lookup'
        ? (text.endsWith('\n') ? text.substring(0, text.length - 1) : text)
        : null;
  }
}
