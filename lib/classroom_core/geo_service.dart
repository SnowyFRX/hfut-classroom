import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';

/// 地名检索命中点
class GeoSearchHit {
  final String title;
  final String address;
  final double lat;
  final double lng;
  final String source;

  const GeoSearchHit({
    required this.title,
    required this.address,
    required this.lat,
    required this.lng,
    required this.source,
  });

  String get displayAddress =>
      address.isNotEmpty ? address : (title.isNotEmpty ? title : '未知位置');

  Map<String, dynamic> toJson() => {
    'title': title,
    'address': address,
    'lat': lat,
    'lng': lng,
    'source': source,
  };
}

class _CacheEntry<T> {
  final T value;
  final DateTime expiresAt;
  const _CacheEntry(this.value, this.expiresAt);
}

/// 纯 HTTP 地图地名搜索与坐标逆地理封装（支持用户自带腾讯/高德 Key，未配 Key 时回退 Nominatim）
class GeoService {
  static const _txPlaceUrl = 'https://apis.map.qq.com/ws/place/v1/search';
  static const _txReverseUrl = 'https://apis.map.qq.com/ws/geocoder/v1/';
  static const _amapTipsUrl =
      'https://restapi.amap.com/v3/assistant/inputtips';
  static const _amapReverseUrl = 'https://restapi.amap.com/v3/geocode/regeo';
  static const _osmSearchUrl = 'https://nominatim.openstreetmap.org/search';
  static const _osmReverseUrl = 'https://nominatim.openstreetmap.org/reverse';

  static const Duration searchTtl = Duration(hours: 1);
  static const Duration reverseTtl = Duration(hours: 24);
  static const int cacheMax = 512;

  final Dio dio;
  final LinkedHashMap<String, _CacheEntry<dynamic>> _cache = LinkedHashMap();

  GeoService({Dio? dio})
    : dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 8),
            ),
          );

  void clearCache() => _cache.clear();

  T? _cacheGet<T>(String key) {
    final entry = _cache.remove(key);
    if (entry == null) return null;
    if (DateTime.now().isAfter(entry.expiresAt)) return null;
    _cache[key] = entry;
    return entry.value as T;
  }

  void _cachePut<T>(String key, T value, Duration ttl) {
    _cache.remove(key);
    if (_cache.length >= cacheMax) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = _CacheEntry<T>(value, DateTime.now().add(ttl));
  }

  /// 地名搜索坐标：优先腾讯 Key -> 高德 Key -> 公开 Nominatim
  Future<({List<GeoSearchHit> hits, String error})> search(
    String keyword, {
    String region = '',
    String txKey = '',
    String amapKey = '',
    int limit = 8,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) {
      return (hits: const <GeoSearchHit>[], error: '请输入要搜索的地点名称');
    }
    final want = limit.clamp(1, 20);
    final cacheKey = 'search|$kw|$region|$want|${txKey.isNotEmpty}|${amapKey.isNotEmpty}';
    final cached = _cacheGet<List<GeoSearchHit>>(cacheKey);
    if (cached != null) return (hits: cached, error: '');

    final errors = <String>[];
    if (txKey.trim().isNotEmpty) {
      final res = await _searchTencent(kw, txKey.trim(), region, want);
      if (res.hits.isNotEmpty) {
        _cachePut(cacheKey, res.hits, searchTtl);
        return (hits: res.hits, error: '');
      }
      if (res.error.isNotEmpty) errors.add('腾讯地图：${res.error}');
    }

    if (amapKey.trim().isNotEmpty) {
      final res = await _searchAmap(kw, amapKey.trim(), region, want);
      if (res.hits.isNotEmpty) {
        _cachePut(cacheKey, res.hits, searchTtl);
        return (hits: res.hits, error: '');
      }
      if (res.error.isNotEmpty) errors.add('高德地图：${res.error}');
    }

    final osmRes = await _searchOsm(kw, want);
    if (osmRes.hits.isNotEmpty) {
      _cachePut(cacheKey, osmRes.hits, searchTtl);
      return (hits: osmRes.hits, error: '');
    }
    if (osmRes.error.isNotEmpty) errors.add('OSM：${osmRes.error}');

    return (
      hits: const <GeoSearchHit>[],
      error: errors.isEmpty ? '未找到匹配地点' : errors.join('；'),
    );
  }

  /// 坐标反解为文本地址；失败静默返回空串，不阻断签到流程
  Future<String> reverse(
    double lat,
    double lng, {
    String txKey = '',
    String amapKey = '',
  }) async {
    final key =
        'rev|${lat.toStringAsFixed(5)}|${lng.toStringAsFixed(5)}|${txKey.isNotEmpty}|${amapKey.isNotEmpty}';
    final cached = _cacheGet<String>(key);
    if (cached != null) return cached;

    var resolved = '';
    if (txKey.trim().isNotEmpty) {
      resolved = await _reverseTencent(lat, lng, txKey.trim());
    }
    if (resolved.isEmpty && amapKey.trim().isNotEmpty) {
      resolved = await _reverseAmap(lat, lng, amapKey.trim());
    }
    if (resolved.isEmpty) {
      resolved = await _reverseOsm(lat, lng);
    }

    if (resolved.isNotEmpty) {
      _cachePut(key, resolved, reverseTtl);
    }
    return resolved;
  }

  Future<({List<GeoSearchHit> hits, String error})> _searchTencent(
    String kw,
    String key,
    String region,
    int want,
  ) async {
    try {
      final boundary = region.trim().isNotEmpty
          ? 'region(${region.trim()},1)'
          : 'region(全国,1)';
      final resp = await dio.get<dynamic>(
        _txPlaceUrl,
        queryParameters: {
          'keyword': kw,
          'boundary': boundary,
          'page_size': want,
          'page_index': 1,
          'key': key,
        },
      );
      final map = _asMap(resp.data);
      if (map == null || map['status'] != 0) {
        return (
          hits: const <GeoSearchHit>[],
          error: (map?['message'] ?? '查询失败').toString(),
        );
      }
      final list = map['data'];
      if (list is! List) return (hits: const <GeoSearchHit>[], error: '');
      final out = <GeoSearchHit>[];
      for (final raw in list.whereType<Map>()) {
        final loc = _asMap(raw['location']);
        final lat = (loc?['lat'] as num?)?.toDouble();
        final lng = (loc?['lng'] as num?)?.toDouble();
        if (lat == null || lng == null) continue;
        out.add(
          GeoSearchHit(
            title: (raw['title'] ?? '').toString().trim(),
            address: (raw['address'] ?? raw['title'] ?? '').toString().trim(),
            lat: lat,
            lng: lng,
            source: 'tencent',
          ),
        );
      }
      return (hits: out, error: '');
    } catch (_) {
      return (hits: const <GeoSearchHit>[], error: '网络请求失败');
    }
  }

  Future<({List<GeoSearchHit> hits, String error})> _searchAmap(
    String kw,
    String key,
    String region,
    int want,
  ) async {
    try {
      final resp = await dio.get<dynamic>(
        _amapTipsUrl,
        queryParameters: {
          'keywords': kw,
          if (region.trim().isNotEmpty) 'city': region.trim(),
          'offset': want,
          'key': key,
        },
      );
      final map = _asMap(resp.data);
      if (map == null || map['status']?.toString() != '1') {
        return (
          hits: const <GeoSearchHit>[],
          error: (map?['info'] ?? '查询失败').toString(),
        );
      }
      final tips = map['tips'];
      if (tips is! List) return (hits: const <GeoSearchHit>[], error: '');
      final out = <GeoSearchHit>[];
      for (final raw in tips.whereType<Map>()) {
        final loc = (raw['location'] ?? '').toString();
        final parts = loc.split(',');
        if (parts.length != 2) continue;
        final lng = double.tryParse(parts[0].trim());
        final lat = double.tryParse(parts[1].trim());
        if (lat == null || lng == null) continue;
        final name = (raw['name'] ?? '').toString().trim();
        final dist = (raw['district'] ?? '').toString().trim();
        final addr = (raw['address'] ?? '').toString().trim();
        out.add(
          GeoSearchHit(
            title: name,
            address: [dist, addr, name].where((e) => e.isNotEmpty).join(' '),
            lat: lat,
            lng: lng,
            source: 'amap',
          ),
        );
      }
      return (hits: out, error: '');
    } catch (_) {
      return (hits: const <GeoSearchHit>[], error: '网络请求失败');
    }
  }

  Future<({List<GeoSearchHit> hits, String error})> _searchOsm(
    String kw,
    int want,
  ) async {
    try {
      final resp = await dio.get<dynamic>(
        _osmSearchUrl,
        queryParameters: {
          'q': kw,
          'format': 'jsonv2',
          'limit': want,
        },
        options: Options(
          headers: {'User-Agent': 'hfut_classroom/1.0', 'Accept-Language': 'zh-CN'},
        ),
      );
      final rawList = resp.data is String
          ? jsonDecode(resp.data as String)
          : resp.data;
      if (rawList is! List) return (hits: const <GeoSearchHit>[], error: '');
      final out = <GeoSearchHit>[];
      for (final raw in rawList.whereType<Map>()) {
        final lat = double.tryParse((raw['lat'] ?? '').toString());
        final lng = double.tryParse((raw['lon'] ?? '').toString());
        if (lat == null || lng == null) continue;
        final name = (raw['name'] ?? '').toString().trim();
        final disp = (raw['display_name'] ?? name).toString().trim();
        out.add(
          GeoSearchHit(
            title: name.isNotEmpty ? name : disp,
            address: disp,
            lat: lat,
            lng: lng,
            source: 'osm',
          ),
        );
      }
      return (hits: out, error: '');
    } catch (_) {
      return (hits: const <GeoSearchHit>[], error: '网络请求失败');
    }
  }

  Future<String> _reverseTencent(double lat, double lng, String key) async {
    try {
      final resp = await dio.get<dynamic>(
        _txReverseUrl,
        queryParameters: {'location': '$lat,$lng', 'key': key},
      );
      final map = _asMap(resp.data);
      if (map?['status'] != 0) return '';
      final result = _asMap(map?['result']);
      return (result?['address'] ?? '').toString().trim();
    } catch (_) {
      return '';
    }
  }

  Future<String> _reverseAmap(double lat, double lng, String key) async {
    try {
      final resp = await dio.get<dynamic>(
        _amapReverseUrl,
        queryParameters: {
          'location': '${lng.toStringAsFixed(6)},${lat.toStringAsFixed(6)}',
          'key': key,
        },
      );
      final map = _asMap(resp.data);
      if (map?['status']?.toString() != '1') return '';
      final regeocode = _asMap(map?['regeocode']);
      return (regeocode?['formatted_address'] ?? '').toString().trim();
    } catch (_) {
      return '';
    }
  }

  Future<String> _reverseOsm(double lat, double lng) async {
    try {
      final resp = await dio.get<dynamic>(
        _osmReverseUrl,
        queryParameters: {'lat': lat, 'lon': lng, 'format': 'jsonv2'},
        options: Options(
          headers: {'User-Agent': 'hfut_classroom/1.0', 'Accept-Language': 'zh-CN'},
        ),
      );
      final map = _asMap(resp.data);
      return (map?['display_name'] ?? '').toString().trim();
    } catch (_) {
      return '';
    }
  }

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
}
