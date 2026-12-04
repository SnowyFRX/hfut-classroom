import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../course_helper/utils/encrypt.dart';

/// 纯 Dart 学习通云盘图片上传与强制人脸核验服务（跨平台绕过 CRC 复用检测）
class ChaoxingFaceService {
  static Map<String, dynamic>? _asMap(dynamic data) {
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String && data.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }

  /// 上传图片到学习通云盘返回 objectId；
  /// `vary: true` 时先复制到临时文件再末尾追加 `\x00 + 毫秒时间戳`，全平台通用绕过同脸 CRC 复用拦截。
  static Future<String?> uploadImage(
    Dio dio,
    String uid,
    String sourcePathOrUrl, {
    bool vary = false,
  }) async {
    File? tempFile;
    try {
      late File srcFile;
      if (sourcePathOrUrl.startsWith('http')) {
        final imgResp = await dio.get<List<int>>(
          sourcePathOrUrl,
          options: Options(
            responseType: ResponseType.bytes,
            followRedirects: true,
          ),
        );
        final bytes = imgResp.data;
        if (bytes == null || bytes.isEmpty) return null;
        tempFile = File(
          '${Directory.systemTemp.path}${Platform.pathSeparator}cx_face_${DateTime.now().microsecondsSinceEpoch}.jpg',
        );
        await tempFile.writeAsBytes(bytes, flush: true);
        srcFile = tempFile;
      } else {
        srcFile = File(sourcePathOrUrl);
        if (!await srcFile.exists()) return null;
      }

      if (vary) {
        if (tempFile == null) {
          tempFile = File(
            '${Directory.systemTemp.path}${Platform.pathSeparator}cx_face_${DateTime.now().microsecondsSinceEpoch}.jpg',
          );
          await tempFile.writeAsBytes(
            await srcFile.readAsBytes(),
            flush: true,
          );
          srcFile = tempFile;
        }
        final suffix = <int>[
          0,
          ...utf8.encode('${DateTime.now().millisecondsSinceEpoch}'),
        ];
        await srcFile.writeAsBytes(suffix, mode: FileMode.append, flush: true);
      }

      final tokenResp = await dio.get<dynamic>(
        'https://pan-yz.chaoxing.com/api/token/uservalid',
      );
      final tokenMap = _asMap(tokenResp.data);
      final token = tokenMap?['_token']?.toString() ?? '';
      if (token.isEmpty) return null;

      final crc = await EncryptionUtil.getCRC(srcFile);
      final crcResp = await dio.get<dynamic>(
        'https://pan-yz.chaoxing.com/api/crcStorageStatus',
        queryParameters: {'puid': uid, 'crc': crc, '_token': token},
      );
      final crcMap = _asMap(crcResp.data);
      if (crcMap?['result'] == true && crcMap?['exist'] == true) {
        final oid = _asMap(crcMap?['data'])?['objectid']?.toString() ?? '';
        if (oid.isNotEmpty) return oid;
      }

      final now = DateTime.now();
      final name =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}'
          '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}'
          '${now.second.toString().padLeft(2, '0')}${now.millisecond.toString().padLeft(3, '0')}.jpg';

      final form = FormData.fromMap({
        'file': await MultipartFile.fromFile(srcFile.path, filename: name),
        'puid': uid,
      });
      final uploadResp = await dio.post<dynamic>(
        'https://pan-yz.chaoxing.com/upload?_from=mobilelearn&_token=$token',
        data: form,
      );
      final uploadMap = _asMap(uploadResp.data);
      final dataMap = _asMap(uploadMap?['data']);
      final oid = (dataMap?['objectId'] ?? '').toString();
      return oid.isEmpty ? null : oid;
    } finally {
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } catch (_) {}
      }
    }
  }

  /// 三级获取人脸 objectId：显式现场图 -> 本机自定义底图 -> 服务端历史人脸图
  static Future<String?> getFaceId(
    Dio dio,
    String uid, {
    String overrideFacePath = '',
    String localFacePath = '',
  }) async {
    if (overrideFacePath.trim().isNotEmpty) {
      final oid = await uploadImage(
        dio,
        uid,
        overrideFacePath.trim(),
        vary: true,
      );
      if (oid != null && oid.isNotEmpty) return oid;
    }

    if (localFacePath.trim().isNotEmpty &&
        await File(localFacePath.trim()).exists()) {
      final oid = await uploadImage(
        dio,
        uid,
        localFacePath.trim(),
        vary: true,
      );
      if (oid != null && oid.isNotEmpty) return oid;
    }

    final enc = EncryptionUtil.md5Hash(uid + Constant.getFaceSalt);
    final resp = await dio.get<dynamic>(
      'https://passport2-api.chaoxing.com/api/getUserFaceid?enc=$enc',
    );
    final body = _asMap(resp.data);
    if (body?['result'] != 1) return null;
    final data = _asMap(body?['data']);
    final httpUrl = (data?['http'] ?? '').toString();
    final original = (data?['objectid'] ?? '').toString();
    if (httpUrl.isEmpty) return original.isEmpty ? null : original;

    final reup = await uploadImage(dio, uid, httpUrl, vary: true);
    return reup ?? (original.isEmpty ? null : original);
  }

  /// 计算 signToken 并向服务端换取活动级 faceEnc
  static Future<String?> getFaceEnc(
    Dio dio, {
    required String activeId,
    required String faceId,
    required String cid,
    required String sc,
  }) async {
    final ts = DateTime.now().millisecondsSinceEpoch.toString();
    final faceResult = <String, dynamic>{
      'currentFaceId': faceId,
      'LiveDetectionStatus': '1',
      'collectStatus': '1',
      'cxcid': cid,
      'cxtime': ts,
    };

    final sortedKeys = faceResult.keys.toList()..sort();
    final buf = StringBuffer();
    for (final k in sortedKeys) {
      buf.write('$k${faceResult[k] ?? ''}');
    }
    buf.write(sc);
    faceResult['signToken'] = EncryptionUtil.md5Hash(buf.toString());

    final resp = await dio.get<dynamic>(
      'https://mobilelearn.chaoxing.com/pptSign/check-face-result',
      queryParameters: {
        'DB_STRATEGY': 'PRIMARY_KEY',
        'STRATEGY_PARA': 'activeId',
        'activeId': activeId,
        'faceResult': jsonEncode(faceResult),
      },
    );
    final body = _asMap(resp.data);
    if (body?['status'] == 1) {
      final enc = (body?['enc'] ?? '').toString();
      return enc.isEmpty ? null : enc;
    }
    return null;
  }
}
