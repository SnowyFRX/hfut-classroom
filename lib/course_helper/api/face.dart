import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import '../utils/encrypt.dart';
import '../utils/storage.dart';
import 'api_service.dart';
import 'image.dart';

class FaceApi extends Api {
  static const String localFacePathKey = 'cx_local_face_path';

  FaceApi([super.user]);

  static String? get savedLocalFacePath {
    final path = StorageManager.prefs.getString(localFacePathKey)?.trim() ?? '';
    return path.isEmpty ? null : path;
  }

  static Future<void> setSavedLocalFacePath(String? path) async {
    final cleaned = (path ?? '').trim();
    if (cleaned.isEmpty) {
      await StorageManager.prefs.remove(localFacePathKey);
    } else {
      await StorageManager.prefs.setString(localFacePathKey, cleaned);
    }
  }

  /// 获取人脸图片 ID（优先本机自定义底图，其次服务端历史人脸；全平台追加随机字节绕过 CRC 复用检测）
  Future<String?> getFaceId() async {
    final localPath = savedLocalFacePath;
    if (localPath != null) {
      final localFile = File(localPath);
      if (await localFile.exists()) {
        final oid = await _uploadWithVariation(await localFile.readAsBytes());
        if (oid != null && oid.isNotEmpty) return oid;
      }
    }

    final enc = EncryptionUtil.md5Hash(
      (user?.uid ?? '') + Constant.getFaceSalt,
    );
    final url = 'https://passport2-api.chaoxing.com/api/getUserFaceid?enc=$enc';

    final response = await ApiService.sendRequest(url, userId: user?.uid);
    if (response == null) return null;

    final data = response.data;
    // {"result":1,"msg":"获取成功","data":{"http":"http://p.ananas.chaoxing.com/star3/origin/$objectid.jpg","objectid":objectid},"errorMsg":""}
    if (data['result'] == 1 && data['data'] != null) {
      final String? imageUrl = data['data']['http'];
      final String? originalObjectId = data['data']['objectid'];

      if (imageUrl == null || imageUrl.isEmpty) {
        return null;
      }

      try {
        final imageResponse = await ApiService.sendRequest(
          imageUrl,
          responseType: ResponseType.bytes,
          userId: user?.uid,
          allowRedirects: true,
        );
        final bytes = imageResponse?.data as List<int>?;
        if (bytes == null || bytes.isEmpty) return originalObjectId;
        final newObjectId = await _uploadWithVariation(bytes);
        return newObjectId ?? originalObjectId;
      } catch (e) {
        return originalObjectId;
      }
    }
    return null;
  }

  Future<String?> _uploadWithVariation(List<int> sourceBytes) async {
    final tempDir = await getTemporaryDirectory();
    final file = File(
      '${tempDir.path}${Platform.pathSeparator}face_${DateTime.now().microsecondsSinceEpoch}.jpg',
    );
    try {
      final varied = <int>[
        ...sourceBytes,
        0,
        ...utf8.encode('${DateTime.now().millisecondsSinceEpoch}'),
      ];
      await file.writeAsBytes(varied, flush: true);
      final imageApi = CXImageApi(user);
      return await imageApi.uploadImage(file);
    } finally {
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  /// 获取人脸加密参数
  Future<String?> getFaceEnc(String activeId, String faceId) async {
    final url = 'https://mobilelearn.chaoxing.com/pptSign/check-face-result';
    final timeStampMS = DateTime.now().millisecondsSinceEpoch.toString();
    final faceResult = {
      "currentFaceId": faceId,
      "LiveDetectionStatus": '1',
      "collectStatus": '1',
      "cxcid": user!.deviceInfo!['cid'],
      "cxtime": timeStampMS,
    };

    faceResult['signToken'] = getSignToken(faceResult);

    final params = {
      "DB_STRATEGY": "PRIMARY_KEY",
      "STRATEGY_PARA": "activeId",
      "activeId": activeId,
      "faceResult": jsonEncode(faceResult),
    };

    final response = await ApiService.sendRequest(
      url,
      params: params,
      userId: user?.uid,
    );
    if (response == null) return null;

    final data = response.data;
    // {"status":1,"enc":""}
    if (data['status'] == 1) {
      return data['enc'];
    }
    return null;
  }

  String getSignToken(Map<String, dynamic> map) {
    final sortedKeys = map.keys.toList()..sort();
    final buffer = StringBuffer();
    for (final key in sortedKeys) {
      final value = map[key] ?? '';
      buffer.write('$key$value');
    }
    buffer.write(user!.deviceInfo!['sc']);

    final signToken = EncryptionUtil.md5Hash(buffer.toString());
    return signToken;
  }
}
