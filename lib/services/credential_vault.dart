import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// Windows Credential Manager encrypts secrets for the current Windows user.
/// This uses the system API directly and needs no native ATL build dependency.
class CredentialVault {
  final String namespace;
  const CredentialVault({this.namespace = 'HFUTClassroom'});
  Future<String?> read(String key) async {
    // Resolve the lazy kernel32 binding before a credential call can set last-error.
    GetLastError();
    if (!Platform.isWindows) throw UnsupportedError('凭据存储目前支持 Windows。');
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
    GetLastError();
    if (!Platform.isWindows) throw UnsupportedError('凭据存储目前支持 Windows。');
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
    GetLastError();
    if (!Platform.isWindows) throw UnsupportedError('凭据存储目前支持 Windows。');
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
}
