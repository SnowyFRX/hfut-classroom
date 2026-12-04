import 'dart:convert';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/user.dart';
import '../platform.dart';
import '../utils/logger.dart';
import '../utils/storage.dart';
import 'account.dart';

class CookieInterceptor extends Interceptor {
  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (options.headers['Cookie'] == null) {
      final uri = options.uri;
      List<Cookie> cookies = [];
      final String? userId = options.extra['userId'] as String?;
      final bool isAppSlot = options.extra['cookieSlot'] == 'app';

      if (userId != null) {
        final CookieJar? cookieJar;
        if (isAppSlot) {
          cookieJar = userId.isEmpty
              ? CookieManager.tempAppCookieJar
              : CookieManager.getAppCookieJarForUser(userId);
        } else {
          cookieJar = userId.isEmpty
              ? CookieManager.tempCookieJar
              : CookieManager.getCookieJarForUser(userId);
        }

        if (cookieJar != null) {
          cookies = await cookieJar.loadForRequest(uri);
        }

        if (cookies.isNotEmpty) {
          final cookieStr =
              cookies.map((c) => '${c.name}=${c.value}').join('; ');
          options.headers['Cookie'] = cookieStr;

          if (uri.host.toLowerCase().endsWith('yuketang.cn')) {
            final cookieMap = Map.fromEntries(
              cookies.map((c) => MapEntry(c.name, c.value)),
            );
            options.headers['x-csrftoken'] = cookieMap['csrftoken'];
            options.headers['x-uid'] = userId;
            options.headers['sessionid'] = cookieMap['sessionid'];
            if (isAppSlot) {
              options.headers.remove('Referer');
              options.headers.remove('referer');
            }
          }
        }
      }
    }

    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) async {
    final setCookieHeaders = response.headers['set-cookie'];
    if (setCookieHeaders != null) {
      final List<Cookie> cookies = [];
      for (final header in setCookieHeaders) {
        try {
          cookies.add(Cookie.fromSetCookieValue(header));
        } catch (e) {
          // sso_schooltime 存在非法字符，解析器存在问题
          logger.w('忽略错误Cookie: $header');
        }
      }

      final String? userId = response.requestOptions.extra['userId'] as String?;
      final bool isAppSlot = response.requestOptions.extra['cookieSlot'] == 'app';

      if (userId != null && cookies.isNotEmpty) {
        final targetUri = CookieManager._resolveResponseStorageUri(response);
        if (userId.isEmpty) {
          final jar = isAppSlot
              ? CookieManager._tempAppCookieJar
              : CookieManager._tempCookieJar;
          await jar.saveFromResponse(targetUri, cookies);
        } else {
          final CookieJar? cookieJar = isAppSlot
              ? CookieManager.getAppCookieJarForUser(userId)
              : CookieManager.getCookieJarForUser(userId);

          if (cookieJar != null) {
            await cookieJar.saveFromResponse(targetUri, cookies);
            await CookieManager._saveCookiesToStorage(
              userId,
              cookieJar,
              targetUri: targetUri,
              storagePrefix: isAppSlot ? 'cookies_app_' : 'cookies_',
            );
          }
        }
      }
    }
    handler.next(response);
  }
}

class CookieManager {
  static const Map<RainClassroomServerType, String> _rainClassroomBaseUrlMap = {
    RainClassroomServerType.yuketang: 'https://www.yuketang.cn',
    RainClassroomServerType.pro: 'https://pro.yuketang.cn',
    RainClassroomServerType.changjiang: 'https://changjiang.yuketang.cn',
    RainClassroomServerType.huanghe: 'https://huanghe.yuketang.cn',
  };

  /// 账号批量刷新回调钩子，由 API 层注册，避免基础层直接依赖 api/
  static Future<List<User?>> Function(List<User> accounts)? accountsRefresher;

  static Uri domainUriForPlatform(
    PlatformType platform, {
    RainClassroomServerType? server,
  }) {
    return platform == PlatformType.chaoxing
        ? Uri.parse('https://.chaoxing.com')
        : Uri.parse(
            _rainClassroomBaseUrlMap[server ?? PlatformManager().currentServer]!,
          );
  }

  static Uri get domainUri =>
      domainUriForPlatform(PlatformManager().currentPlatform);

  static Uri _resolveResponseStorageUri(Response response) {
    final host = response.realUri.host.toLowerCase();
    if (host.endsWith('yuketang.cn')) {
      return Uri(scheme: 'https', host: host);
    }
    if (host.endsWith('chaoxing.com')) {
      return domainUriForPlatform(PlatformType.chaoxing);
    }
    final extraPlatform =
        response.requestOptions.extra['platform'] as PlatformType?;
    if (extraPlatform != null) {
      return domainUriForPlatform(extraPlatform);
    }
    return response.realUri.host.isNotEmpty ? response.realUri : domainUri;
  }

  static PlatformType _inferPlatformForUser(String userId) {
    final rcAccounts =
        AccountManager.getAccountsForPlatform(PlatformType.rainClassroom);
    if (rcAccounts.any((u) => u.uid == userId)) {
      return PlatformType.rainClassroom;
    }
    final cxAccounts =
        AccountManager.getAccountsForPlatform(PlatformType.chaoxing);
    if (cxAccounts.any((u) => u.uid == userId)) {
      return PlatformType.chaoxing;
    }
    return PlatformManager().currentPlatform;
  }

  static final Map<String, CookieJar> _userCookieJars = {};
  static final Map<String, CookieJar> _userAppCookieJars = {};
  static final CookieJar _tempCookieJar = CookieJar(); // 临时保存登录的 Cookie
  static final CookieJar _tempAppCookieJar = CookieJar(); // 临时保存雨课堂 App 登录的 Cookie
  static CookieJar get tempCookieJar => _tempCookieJar;
  static CookieJar get tempAppCookieJar => _tempAppCookieJar;

  static int _refreshCounts = 0; // 只为每个平台刷新一次

  static Future<void> initialize() async {
    await loadAllCookies();
  }

  static Future<void> loadAllCookies() async {
    // 预加载两个平台所有账号的 CookieJar，支持跨平台混合拉取课程
    final accounts = <User>[
      ...AccountManager.getAccountsForPlatform(PlatformType.chaoxing),
      ...AccountManager.getAccountsForPlatform(PlatformType.rainClassroom),
    ];
    if (accounts.isEmpty) {
      return;
    }

    await Future.wait(
      accounts.map((user) async {
        try {
          final platform = user.isRainClassroom
              ? PlatformType.rainClassroom
              : PlatformType.chaoxing;
          if (!_userCookieJars.containsKey(user.uid)) {
            final cookieJar = CookieJar();
            _userCookieJars[user.uid] = cookieJar;
            await _loadCookiesForUser(user.uid, cookieJar, platform: platform);
          }
          if (user.isRainClassroom &&
              !_userAppCookieJars.containsKey(user.uid) &&
              (StorageManager.prefs.getString('cookies_app_${user.uid}') ?? '')
                  .isNotEmpty) {
            final appJar = CookieJar();
            await _loadCookiesForUser(
              user.uid,
              appJar,
              platform: platform,
              storagePrefix: 'cookies_app_',
            );
            _userAppCookieJars[user.uid] = appJar;
          }
        } catch (e) {
          logger.e('预加载账号 ${user.uid} 的 CookieJar 失败：$e');
        }
      }),
    );

    if (_refreshCounts < 2) {
      await _refreshAccounts();
    }
  }

  /// 刷新所有账号的 Cookie 和用户信息
  static Future<void> _refreshAccounts() async {
    final refresher = accountsRefresher;
    if (refresher == null) return;

    _refreshCounts++;
    final accounts = AccountManager.allAccounts;

    if (accounts.isEmpty) return;

    final List<User?> results = await refresher(accounts);

    // 处理结果
    int successCount = 0;
    int failCount = 0;
    for (int i = 0; i < accounts.length && i < results.length; i++) {
      final account = accounts[i];
      final refreshedUser = results[i];

      if (refreshedUser != null) {
        await AccountManager.addAccount(refreshedUser);
        successCount++;
      } else {
        account.setStatus(false);
        failCount++;
      }
    }

    if (successCount > 0 || failCount > 0) {
      logger.i('账号刷新完成：成功 $successCount 个，失败 $failCount 个');
    }
  }

  /// 从内存中获取用户 CookieJar
  static CookieJar? getCookieJarForUser(String userId) {
    return _userCookieJars[userId];
  }

  /// 从内存中获取雨课堂 App 槽 CookieJar
  static CookieJar? getAppCookieJarForUser(String userId) {
    return _userAppCookieJars[userId];
  }

  /// 当前雨课堂账号是否已具备独立的 App 槽 Cookie
  static bool hasRainAppCookie(String? userId) {
    if (userId == null || userId.isEmpty) return false;
    if (_userAppCookieJars.containsKey(userId)) return true;
    final raw = StorageManager.prefs.getString('cookies_app_$userId');
    return raw != null && raw.trim().isNotEmpty;
  }

  static Cookie _cloneCookie(Cookie source) {
    final copy = Cookie(source.name, source.value)
      ..domain = source.domain
      ..path = source.path
      ..secure = source.secure
      ..httpOnly = source.httpOnly
      ..expires = source.expires
      ..maxAge = source.maxAge;
    return copy;
  }

  /// 加载用户的 Cookie
  static Future<void> _loadCookiesForUser(
    String userId,
    CookieJar cookieJar, {
    PlatformType? platform,
    String storagePrefix = 'cookies_',
  }) async {
    final String? cookiesJson = StorageManager.prefs.getString(
      '$storagePrefix$userId',
    );
    if (cookiesJson == null) return;

    final resolvedPlatform = platform ?? _inferPlatformForUser(userId);
    final defaultUri = domainUriForPlatform(resolvedPlatform);

    try {
      final List<dynamic> cookiesData =
          json.decode(cookiesJson) as List<dynamic>;
      final now = DateTime.now().toUtc();
      final Map<Uri, List<Cookie>> cookiesByUri = {};

      for (final cookieData in cookiesData) {
        final map = cookieData as Map<String, dynamic>;
        final expiresRaw = map['expires'] as String?;
        final expires = expiresRaw != null ? DateTime.tryParse(expiresRaw) : null;
        if (expires != null && expires.isBefore(now)) {
          continue;
        }

        final cookie = Cookie(
          map['name'] as String,
          map['value'] as String,
        );
        cookie.domain = map['domain'] as String?;
        cookie.path = (map['path'] as String?) ?? '/';
        cookie.secure = (map['secure'] as bool?) ?? false;
        cookie.httpOnly = (map['httpOnly'] as bool?) ?? false;
        cookie.expires = expires;

        final rawOriginHost =
            (map['originHost'] ?? map['host'] ?? map['origin']) as String?;
        Uri targetUri = defaultUri;
        if (resolvedPlatform == PlatformType.rainClassroom &&
            rawOriginHost != null &&
            rawOriginHost.trim().isNotEmpty) {
          final parsedHost = Uri.tryParse(rawOriginHost.trim());
          final host = (parsedHost != null && parsedHost.host.isNotEmpty)
              ? parsedHost.host.toLowerCase()
              : rawOriginHost.trim().toLowerCase();
          if (host.endsWith('yuketang.cn')) {
            targetUri = Uri(scheme: 'https', host: host);
          }
        }

        cookiesByUri.putIfAbsent(targetUri, () => []).add(cookie);

        // 雨课堂若存储了具体子域，也兼容加载到当前雨课堂服务器域名下
        if (resolvedPlatform == PlatformType.rainClassroom &&
            targetUri.host != defaultUri.host) {
          cookiesByUri
              .putIfAbsent(defaultUri, () => [])
              .add(_cloneCookie(cookie));
        }
      }

      for (final entry in cookiesByUri.entries) {
        if (entry.value.isNotEmpty) {
          await cookieJar.saveFromResponse(entry.key, entry.value);
        }
      }
    } catch (e) {
      logger.e('用户 $userId 的 Cookie 加载失败：$e');
    }
  }

  /// 将 CookieJar 保存到存储
  static Future<void> _saveCookiesToStorage(
    String userId,
    CookieJar jar, {
    Uri? targetUri,
    String storagePrefix = 'cookies_',
  }) async {
    final resolvedUri =
        targetUri ?? domainUriForPlatform(_inferPlatformForUser(userId));
    final cookies = await jar.loadForRequest(resolvedUri);
    if (cookies.isEmpty) return;

    final List<Map<String, dynamic>> cookiesData = [];
    for (final cookie in cookies) {
      final item = <String, dynamic>{
        'name': cookie.name,
        'value': cookie.value,
        'domain': cookie.domain,
        'path': cookie.path ?? '/',
        'secure': cookie.secure,
        'httpOnly': cookie.httpOnly,
      };
      final effectiveExpires = cookie.expires ??
          (cookie.maxAge != null && cookie.maxAge! > 0
              ? DateTime.now().toUtc().add(Duration(seconds: cookie.maxAge!))
              : null);
      if (effectiveExpires != null) {
        item['expires'] = effectiveExpires.toUtc().toIso8601String();
      }
      if (resolvedUri.host.isNotEmpty) {
        item['originHost'] = resolvedUri.host;
      }
      cookiesData.add(item);
    }

    await StorageManager.prefs.setString(
      '$storagePrefix$userId',
      json.encode(cookiesData),
    );
  }

  /// 清除指定用户的所有 Cookie（含 Web 与 App 双槽）
  static Future<void> clearCookiesForUser(String userId) async {
    _userCookieJars.remove(userId);
    await StorageManager.prefs.remove('cookies_$userId');
    await clearAppCookiesForUser(userId);
  }

  /// 仅清除雨课堂 App 槽 Cookie
  static Future<void> clearAppCookiesForUser(String userId) async {
    _userAppCookieJars.remove(userId);
    await StorageManager.prefs.remove('cookies_app_$userId');
  }

  /// 临时 Cookie 保存到账号（Web 槽；不覆盖已有 App 槽）
  static Future<void> saveTempCookies(
    String userId, {
    PlatformType? platform,
  }) async {
    final resolvedPlatform = platform ?? PlatformManager().currentPlatform;
    final targetUri = domainUriForPlatform(resolvedPlatform);
    final tempCookies = await _tempCookieJar.loadForRequest(targetUri);
    if (tempCookies.isEmpty) return;
    // 复制一份 CookieJar
    final newCookieJar = CookieJar();
    await newCookieJar.saveFromResponse(targetUri, tempCookies);

    _userCookieJars[userId] = newCookieJar;
    await _saveCookiesToStorage(userId, newCookieJar, targetUri: targetUri);
    await _tempCookieJar.deleteAll();
  }

  /// 临时雨课堂 App Cookie 保存到 App 槽（绝不覆盖已存在的 Web 扫码 Cookie）
  static Future<void> saveTempAppCookies(String userId) async {
    final targetUri = domainUriForPlatform(PlatformType.rainClassroom);
    final tempCookies = await _tempAppCookieJar.loadForRequest(targetUri);
    if (tempCookies.isEmpty) return;

    final appJar = CookieJar();
    await appJar.saveFromResponse(targetUri, tempCookies);
    _userAppCookieJars[userId] = appJar;
    await _saveCookiesToStorage(
      userId,
      appJar,
      targetUri: targetUri,
      storagePrefix: 'cookies_app_',
    );

    // 若账号尚未存过 Web 槽，则用初始会话初始化默认槽以支撑课程列表/课件拉取
    final existingWebRaw = StorageManager.prefs.getString('cookies_$userId');
    if (!_userCookieJars.containsKey(userId) &&
        (existingWebRaw == null || existingWebRaw.isEmpty)) {
      final fallbackJar = CookieJar();
      await fallbackJar.saveFromResponse(
        targetUri,
        tempCookies.map(_cloneCookie).toList(),
      );
      _userCookieJars[userId] = fallbackJar;
      await _saveCookiesToStorage(
        userId,
        fallbackJar,
        targetUri: targetUri,
      );
    }

    await _tempAppCookieJar.deleteAll();
  }

  @visibleForTesting
  static Future<void> resetForTest() async {
    _userCookieJars.clear();
    _userAppCookieJars.clear();
    await _tempCookieJar.deleteAll();
    await _tempAppCookieJar.deleteAll();
    _refreshCounts = 0;
  }
}
