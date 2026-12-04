import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/logger.dart';

/// 跨平台统一的环信群聊基础信息模型。
class EasemobGroup {
  final String groupId;
  final String? groupName;
  final String? desc;
  final int? memberCount;
  final String? avatarUrl;

  const EasemobGroup({
    required this.groupId,
    this.groupName,
    this.desc,
    this.memberCount,
    this.avatarUrl,
  });

  Map<String, dynamic>? get _descMap {
    final text = desc ?? '';
    if (text.isEmpty) return null;
    try {
      final data = jsonDecode(text);
      if (data is Map<String, dynamic>) return data;
      if (data is Map) return Map<String, dynamic>.from(data);
    } catch (_) {}
    return null;
  }

  Map<String, dynamic>? get _courseInfo {
    final raw = _descMap?['courseInfo'];
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return null;
  }

  bool get isCourseGroup => _descMap?.containsKey('courseInfo') ?? false;

  /// 从群描述 JSON 中提取课程名称或班级名称。
  String? get courseNameFromDesc {
    final info = _courseInfo;
    final candidates = [
      info?['coursename'],
      info?['courseName'],
      info?['name'],
      info?['title'],
      info?['className'],
      info?['clazzName'],
      _descMap?['courseName'],
      _descMap?['coursename'],
      _descMap?['className'],
      _descMap?['clazzName'],
      _descMap?['name'],
      _descMap?['title'],
    ];
    for (final item in candidates) {
      final value = item?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    return null;
  }

  /// 从群描述 JSON 中提取课程封面作为兜底头像。
  String? get avatarUrlFromDesc {
    final value = _courseInfo?['imageUrl']?.toString().trim() ?? '';
    return value.isNotEmpty ? value : null;
  }

  /// 用于 UI 展示的非空可读名称：优先群名，其次课程描述名称，最后兜底群 ID。
  String get displayName {
    final raw = groupName?.trim() ?? '';
    if (raw.isNotEmpty) return raw;
    final fromDesc = courseNameFromDesc;
    if (fromDesc != null && fromDesc.isNotEmpty) return fromDesc;
    return '群聊 $groupId';
  }
}

/// 纯 Dart 环信桌面端 REST 客户端（支持登录、Token 缓存、群聊列表与群详情）。
///
/// 说明：环信实时推送与云端历史漫游使用私有二进制 MSYNC 协议，且 REST `/chatmessages`
/// 需要 App Admin 权限，因此桌面端仅提供基于 User Token 的 REST 能力。
class EasemobDesktopClient {
  EasemobDesktopClient({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 15),
              ),
            );

  static const _org = 'cx-dev';
  static const _app = 'cxstudy';
  static const _appKey = '$_org#$_app';
  static const _discoveryUrl =
      'https://rs.easemob.com/easemob/server.json?app_key=cx-dev%23cxstudy';
  static const _fallbackRestHost = 'https://a1-vip6.easemob.com';

  static const _prefTokenKey = 'easemob_desktop_access_token';
  static const _prefUserKey = 'easemob_desktop_username';
  static const _prefExpiresAtKey = 'easemob_desktop_expires_at';

  final Dio _dio;

  String? _restHost;
  String? _accessToken;
  String? _userName;
  int _expiresAtMs = 0;

  bool get isLoggedIn =>
      _accessToken != null &&
      _accessToken!.isNotEmpty &&
      _userName != null &&
      _userName!.isNotEmpty &&
      DateTime.now().millisecondsSinceEpoch < _expiresAtMs;

  String? get currentUserName => _userName;

  /// 暴露当前有效 accessToken，供拉取环信加密媒体附件时附加认证头。
  String? get accessToken => isLoggedIn ? _accessToken : null;

  /// 从 SharedPreferences 恢复未过期的登录态。
  Future<bool> restoreSession() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_prefTokenKey);
    final userName = prefs.getString(_prefUserKey);
    final expiresAt = prefs.getInt(_prefExpiresAtKey) ?? 0;

    if (token == null ||
        token.isEmpty ||
        userName == null ||
        userName.isEmpty ||
        DateTime.now().millisecondsSinceEpoch >= expiresAt) {
      await _clearSession(prefs);
      return false;
    }

    _accessToken = token;
    _userName = userName;
    _expiresAtMs = expiresAt;
    return true;
  }

  /// 使用环信账号密码登录并缓存 access_token。
  Future<bool> login(String userName, String password) async {
    if (userName.isEmpty || password.isEmpty) return false;

    try {
      final host = await _resolveRestHost();
      final response = await _dio.post<Map<String, dynamic>>(
        '$host/$_org/$_app/token',
        data: {
          'grant_type': 'password',
          'username': userName,
          'password': password,
        },
      );

      final data = response.data;
      final token = data?['access_token']?.toString();
      if (token == null || token.isEmpty) {
        logger.w('环信桌面端登录响应缺少 access_token');
        return false;
      }

      final expiresInSec = _asInt(data?['expires_in']) ?? 3600;
      // 提前 60 秒视为过期，避免临界请求失败
      final safeDurationMs =
          (expiresInSec > 60 ? expiresInSec - 60 : expiresInSec) * 1000;
      final expiresAt = DateTime.now().millisecondsSinceEpoch + safeDurationMs;

      _accessToken = token;
      _userName = userName;
      _expiresAtMs = expiresAt;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefTokenKey, token);
      await prefs.setString(_prefUserKey, userName);
      await prefs.setInt(_prefExpiresAtKey, expiresAt);

      logger.i('环信桌面端 REST 登录成功');
      return true;
    } catch (e) {
      logger.e('环信桌面端登录失败: $e');
      return false;
    }
  }

  Future<void> logout() async {
    final prefs = await SharedPreferences.getInstance();
    await _clearSession(prefs);
  }

  /// 拉取当前用户加入的全部群聊，并批量补全群详情（description、成员数、头像）。
  Future<List<EasemobGroup>> fetchJoinedGroups() async {
    if (!isLoggedIn) return [];

    final host = await _resolveRestHost();
    final userName = _userName!;
    final basicList = <Map<String, dynamic>>[];

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '$host/$_org/$_app/users/$userName/joined_chatgroups',
        options: _authOptions(),
      );
      final rawList = response.data?['data'];
      if (rawList is List) {
        for (final item in rawList) {
          if (item is Map<String, dynamic>) {
            basicList.add(item);
          } else if (item is Map) {
            basicList.add(Map<String, dynamic>.from(item));
          }
        }
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        logger.w('环信桌面端 Token 已失效，清除本地登录态');
        await logout();
      }
      rethrow;
    }

    if (basicList.isEmpty) return [];

    final groupIds = basicList
        .map((e) => e['groupid']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toList();

    final detailMap = await _fetchGroupDetailsBatch(host, groupIds);

    return basicList.map((basic) {
      final gid = basic['groupid']?.toString() ?? '';
      final detail = detailMap[gid];
      final detailName = detail?['name']?.toString().trim() ?? '';
      final basicName = basic['groupname']?.toString().trim() ?? '';
      final rawAvatar = detail?['avatar']?.toString().trim() ?? '';
      final draft = EasemobGroup(
        groupId: gid,
        groupName: detailName.isNotEmpty
            ? detailName
            : (basicName.isNotEmpty ? basicName : null),
        desc: detail?['description']?.toString(),
        memberCount: _asInt(detail?['affiliations_count']),
        avatarUrl: rawAvatar.isNotEmpty ? rawAvatar : null,
      );
      return EasemobGroup(
        groupId: gid,
        groupName: draft.displayName,
        desc: draft.desc,
        memberCount: draft.memberCount,
        avatarUrl: draft.avatarUrl ?? draft.avatarUrlFromDesc,
      );
    }).toList();
  }

  Future<Map<String, Map<String, dynamic>>> _fetchGroupDetailsBatch(
    String host,
    List<String> groupIds,
  ) async {
    final result = <String, Map<String, dynamic>>{};
    const batchSize = 10;

    for (var i = 0; i < groupIds.length; i += batchSize) {
      final end = (i + batchSize).clamp(0, groupIds.length);
      final batch = groupIds.sublist(i, end);
      try {
        final response = await _dio.get<Map<String, dynamic>>(
          '$host/$_org/$_app/chatgroups/${batch.join(',')}',
          options: _authOptions(),
        );
        final data = response.data?['data'];
        if (data is List) {
          for (final item in data) {
            if (item is Map) {
              final map = Map<String, dynamic>.from(item);
              final id = map['id']?.toString();
              if (id != null && id.isNotEmpty) {
                result[id] = map;
              }
            }
          }
        }
      } catch (e) {
        logger.w('批量拉取环信群详情失败（忽略并降级为基础信息）: $e');
      }
    }

    return result;
  }

  Future<String> _resolveRestHost() async {
    if (_restHost != null) return _restHost!;

    try {
      final response = await _dio.get<dynamic>(_discoveryUrl);
      final data = response.data is String
          ? jsonDecode(response.data as String)
          : response.data;
      if (data is Map && data['rest'] is Map) {
        final hosts = data['rest']['hosts'];
        if (hosts is List) {
          for (final item in hosts) {
            if (item is Map &&
                item['protocol'] == 'https' &&
                item['domain'] != null) {
              _restHost = 'https://${item['domain']}';
              return _restHost!;
            }
          }
        }
      }
    } catch (e) {
      logger.w('环信节点发现失败（appKey=$_appKey），使用默认节点: $e');
    }

    _restHost = _fallbackRestHost;
    return _restHost!;
  }

  Options _authOptions() => Options(
        headers: {'Authorization': 'Bearer $_accessToken'},
      );

  Future<void> _clearSession(SharedPreferences prefs) async {
    _accessToken = null;
    _userName = null;
    _expiresAtMs = 0;
    await prefs.remove(_prefTokenKey);
    await prefs.remove(_prefUserKey);
    await prefs.remove(_prefExpiresAtKey);
  }

  int? _asInt(dynamic value) {
    if (value is int) return value;
    return int.tryParse(value?.toString() ?? '');
  }
}
