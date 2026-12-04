import 'dart:math' as math;

import 'geo_service.dart';

/// 地理坐标点配置
class GeoPoint {
  final String address;
  final double lat;
  final double lng;

  const GeoPoint({
    required this.address,
    required this.lat,
    required this.lng,
  });

  bool get valid => lat.isFinite && lng.isFinite && lat.abs() <= 90 && lng.abs() <= 180;

  Map<String, dynamic> toJson() => {
    'address': address,
    'lat': lat,
    'lng': lng,
  };

  static GeoPoint? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final lat = (raw['lat'] as num?)?.toDouble() ??
        double.tryParse('${raw['lat'] ?? raw['latitude'] ?? ''}');
    final lng = (raw['lng'] as num?)?.toDouble() ??
        double.tryParse('${raw['lng'] ?? raw['longitude'] ?? ''}');
    if (lat == null || lng == null) return null;
    return GeoPoint(
      address: (raw['address'] ?? '').toString().trim(),
      lat: lat,
      lng: lng,
    );
  }
}

/// 位置签到最终执行结果
class LocationSignOutcome {
  final bool ok;
  final String message;
  final double? usedLat;
  final double? usedLng;
  final String? usedAddress;

  /// teacher / map / local / explicit
  final String addrSource;
  final bool calibrated;
  final bool usedTriangulation;

  const LocationSignOutcome({
    required this.ok,
    required this.message,
    this.usedLat,
    this.usedLng,
    this.usedAddress,
    this.addrSource = 'local',
    this.calibrated = false,
    this.usedTriangulation = false,
  });
}

final RegExp _distRe = RegExp(r'距教师指定签到地点\s*([\d.]+)\s*米');
final RegExp _errLocRe = RegExp(
  r'errorLocation\d*_([\d.]+)',
  caseSensitive: false,
);

/// 从服务端错误提示中提取超出距离（米）
double? parseDistanceMeters(String? msg) {
  final s = (msg ?? '').trim();
  if (s.isEmpty) return null;
  final m = _distRe.firstMatch(s) ?? _errLocRe.firstMatch(s);
  if (m == null) return null;
  return double.tryParse(m.group(1)!);
}

/// 判断签到响应是否属于成功/已签到
bool isChaoxingSignSuccess(String? raw) {
  final s = (raw ?? '').trim();
  return s == 'success' || s.contains('已签到');
}

/// 两点球面距离（千米）
double haversineKm(double lat1, double lng1, double lat2, double lng2) {
  const r = 6371.0;
  final p1 = lat1 * math.pi / 180.0;
  final p2 = lat2 * math.pi / 180.0;
  final dp = p2 - p1;
  final dl = (lng2 - lng1) * math.pi / 180.0;
  final a =
      math.pow(math.sin(dp / 2), 2) +
      math.cos(p1) * math.cos(p2) * math.pow(math.sin(dl / 2), 2);
  final clamped = math.min(1.0, math.sqrt(a.toDouble()));
  return 2 * r * math.asin(clamped);
}

/// 按当前超距动态计算正交探测位移 `(dLat, dLng)`，并对高纬度做 `cos(lat)` 补偿
({double dLat, double dLng}) probeOffsetDeg(double d0Meters, double lat) {
  final km = math.max(0.0, d0Meters) / 1000.0;
  final wantKm = (km * 0.55).clamp(0.35, 3.0);
  final dLat = wantKm / 111.32;
  final clampedLat = lat.clamp(-80.0, 80.0);
  final cosLat = math.cos(clampedLat * math.pi / 180.0);
  final dLng = wantKm / (111.32 * math.max(0.15, cosLat));
  return (dLat: dLat, dLng: dLng);
}

double _det3(List<List<double>> m) =>
    m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) -
    m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
    m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);

({double x, double y, double w})? _solve3(
  List<List<double>> rows,
  List<double> rhs,
) {
  if (rows.length != 3 || rhs.length != 3) return null;
  final det = _det3(rows);
  if (det.abs() < 1e-9) return null;
  final out = List<double>.filled(3, 0);
  for (var col = 0; col < 3; col++) {
    final m = [
      List<double>.from(rows[0]),
      List<double>.from(rows[1]),
      List<double>.from(rows[2]),
    ];
    for (var i = 0; i < 3; i++) {
      m[i][col] = rhs[i];
    }
    out[col] = _det3(m) / det;
  }
  return (x: out[0], y: out[1], w: out[2]);
}

/// 三点平面近似定位（Cramer 法则求解线性化距离方程，K = 111320 m/deg）
({double lat, double lng})? solveTriangulation(
  List<({double lat, double lng, double meters})> obs,
) {
  if (obs.length < 3) return null;
  const k = 111320.0;
  final lat0 = obs[0].lat;
  var cosLat = math.cos(lat0 * math.pi / 180.0);
  if (cosLat.abs() < 1e-6) cosLat = 1e-6;

  ({double resid, double lat, double lng})? best;
  for (var i = 0; i < obs.length; i++) {
    for (var j = i + 1; j < obs.length; j++) {
      for (var l = j + 1; l < obs.length; l++) {
        final trio = [obs[i], obs[j], obs[l]];
        final rows = <List<double>>[];
        final rhs = <double>[];
        for (final p in trio) {
          final xi = p.lng * k * cosLat;
          final yi = p.lat * k;
          rows.add([-2 * xi, -2 * yi, 1.0]);
          rhs.add(p.meters * p.meters - xi * xi - yi * yi);
        }
        final sol = _solve3(rows, rhs);
        if (sol == null) continue;
        final la = sol.y / k;
        final ln = sol.x / (k * cosLat);
        if (la < -90 || la > 90 || ln < -180 || ln > 180) continue;

        var resid = 0.0;
        for (final o in obs) {
          final dx = (ln - o.lng) * k * cosLat;
          final dy = (la - o.lat) * k;
          resid += (math.sqrt(dx * dx + dy * dy) - o.meters).abs();
        }
        if (best == null || resid < best.resid) {
          best = (resid: resid, lat: la, lng: ln);
        }
      }
    }
  }
  return best == null ? null : (lat: best.lat, lng: best.lng);
}

/// 执行学习通位置签到编排：
/// 1) 地址优先顺序：`teacherPlace`（老师 locationText）> 显式/课程记忆/主次地点文本；
/// 2) 坐标优先链：显式/课程记忆 -> 主地点 -> 次地点（零探测噪音直接尝试）；
/// 3) 仅当 `triangulationEnabled == true` 且该课程不在 30 分钟冷却期内时，超距后才跑两轮自适应三点定位与逆地理。
Future<LocationSignOutcome> executeLocationSign({
  required String courseId,
  required String teacherPlace,
  required Future<String?> Function(double lat, double lng, String address) submit,
  GeoPoint? preferredLocation,
  GeoPoint? primaryLocation,
  GeoPoint? secondaryLocation,
  bool triangulationEnabled = false,
  bool isAutoTrigger = false,
  Duration probeCooldown = const Duration(minutes: 30),
  Map<String, DateTime>? probeCooldowns,
  DateTime Function()? nowProvider,
  GeoService? geoService,
  String txMapKey = '',
  String amapKey = '',
  double placeSwitchKm = 10.0,
}) async {
  final nowFn = nowProvider ?? DateTime.now;
  final teacher = teacherPlace.trim();

  // 选定初始候选点：课程记忆/显式 -> 主地点 -> 次地点
  GeoPoint? first;
  var firstIsSecondary = false;
  if (preferredLocation != null && preferredLocation.valid) {
    first = preferredLocation;
  } else if (primaryLocation != null && primaryLocation.valid) {
    first = primaryLocation;
  } else if (secondaryLocation != null && secondaryLocation.valid) {
    first = secondaryLocation;
    firstIsSecondary = true;
  }

  if (first == null) {
    return const LocationSignOutcome(
      ok: false,
      message: '此签到限制位置，需先配置签到坐标',
    );
  }

  String pickAddress(GeoPoint point) {
    if (teacher.isNotEmpty) return teacher;
    if (point.address.isNotEmpty) return point.address;
    if (primaryLocation != null && primaryLocation.address.isNotEmpty) {
      return primaryLocation.address;
    }
    if (secondaryLocation != null && secondaryLocation.address.isNotEmpty) {
      return secondaryLocation.address;
    }
    return '校区';
  }

  final initialAddr = pickAddress(first);
  final initialRaw = await submit(first.lat, first.lng, initialAddr);
  if (isChaoxingSignSuccess(initialRaw)) {
    return LocationSignOutcome(
      ok: true,
      message: initialRaw == 'success' ? '签到成功' : (initialRaw ?? '已签到'),
      usedLat: first.lat,
      usedLng: first.lng,
      usedAddress: initialAddr,
      addrSource: teacher.isNotEmpty ? 'teacher' : 'local',
    );
  }

  // 验证类回执/其他明确结束报错直接透传，不触发多点重试
  final rawStr = (initialRaw ?? '').trim();
  final d0 = parseDistanceMeters(rawStr);
  if (d0 == null || d0 <= 0) {
    return LocationSignOutcome(
      ok: false,
      message: rawStr.isEmpty ? '位置签到无响应' : rawStr,
      usedLat: first.lat,
      usedLng: first.lng,
      usedAddress: initialAddr,
    );
  }

  // 零探测噪音尝试次地点（若首选不是次地点且已配置次地点）
  if (!firstIsSecondary &&
      secondaryLocation != null &&
      secondaryLocation.valid &&
      (secondaryLocation.lat != first.lat || secondaryLocation.lng != first.lng)) {
    final secAddr = pickAddress(secondaryLocation);
    final secRaw = await submit(
      secondaryLocation.lat,
      secondaryLocation.lng,
      secAddr,
    );
    if (isChaoxingSignSuccess(secRaw)) {
      return LocationSignOutcome(
        ok: true,
        message: '签到成功（次地点）',
        usedLat: secondaryLocation.lat,
        usedLng: secondaryLocation.lng,
        usedAddress: secAddr,
        addrSource: teacher.isNotEmpty ? 'teacher' : 'local',
      );
    }
  }

  // 默认关闭的高级三角定位开关
  if (!triangulationEnabled) {
    return LocationSignOutcome(
      ok: false,
      message: '位置不在签到范围内（距教师指定点 ${d0.toStringAsFixed(1)} 米）',
      usedLat: first.lat,
      usedLng: first.lng,
      usedAddress: initialAddr,
    );
  }

  final now = nowFn();
  final coolUntil =
      (courseId.isNotEmpty && probeCooldowns != null)
          ? probeCooldowns[courseId]
          : null;
  if (isAutoTrigger && coolUntil != null && now.isBefore(coolUntil)) {
    return LocationSignOutcome(
      ok: false,
      message: '位置超距且处于 30 分钟探测冷却期，本次跳过三角定位',
      usedLat: first.lat,
      usedLng: first.lng,
      usedAddress: initialAddr,
    );
  }

  Future<LocationSignOutcome?> probeFrom(
    GeoPoint basePoint,
    double startMeters, {
    required bool allowSwitchSecondary,
  }) async {
    final baseAddr = pickAddress(basePoint);
    final (:dLat, :dLng) = probeOffsetDeg(startMeters, basePoint.lat);
    final obs = <(double, double, double)>[(
      basePoint.lat,
      basePoint.lng,
      startMeters,
    )];

    for (final (plat, plng) in [
      (basePoint.lat + dLat, basePoint.lng),
      (basePoint.lat, basePoint.lng + dLng),
    ]) {
      final pRaw = await submit(plat, plng, baseAddr);
      if (isChaoxingSignSuccess(pRaw)) {
        // 探测点直接命中：根据地址优先级决定是否修正一次地址名，避免后台留错误地名
        var finalAddr = baseAddr;
        var addrSrc = teacher.isNotEmpty ? 'teacher' : 'local';
        if (teacher.isEmpty && geoService != null) {
          final rev = await geoService.reverse(
            plat,
            plng,
            txKey: txMapKey,
            amapKey: amapKey,
          );
          if (rev.isNotEmpty) {
            finalAddr = rev;
            addrSrc = 'map';
            await submit(plat, plng, finalAddr);
          }
        }
        return LocationSignOutcome(
          ok: true,
          message: '签到成功（坐标已自动校准）',
          usedLat: plat,
          usedLng: plng,
          usedAddress: addrSrc == 'local' ? '' : finalAddr,
          addrSource: addrSrc,
          calibrated: true,
          usedTriangulation: true,
        );
      }
      final dm = parseDistanceMeters(pRaw);
      if (dm == null) break;
      obs.add((plat, plng, dm));
    }

    final solved = solveTriangulation(
      obs.map((e) => (lat: e.$1, lng: e.$2, meters: e.$3)).toList(),
    );
    if (solved == null) return null;

    var finalAddr = baseAddr;
    var addrSrc = teacher.isNotEmpty ? 'teacher' : 'local';
    if (teacher.isEmpty && geoService != null) {
      final rev = await geoService.reverse(
        solved.lat,
        solved.lng,
        txKey: txMapKey,
        amapKey: amapKey,
      );
      if (rev.isNotEmpty) {
        finalAddr = rev;
        addrSrc = 'map';
      }
    }

    final solvedRaw = await submit(solved.lat, solved.lng, finalAddr);
    if (isChaoxingSignSuccess(solvedRaw)) {
      return LocationSignOutcome(
        ok: true,
        message: '签到成功（三点定位校准）',
        usedLat: solved.lat,
        usedLng: solved.lng,
        usedAddress: addrSrc == 'local' ? '' : finalAddr,
        addrSource: addrSrc,
        calibrated: true,
        usedTriangulation: true,
      );
    }

    if (allowSwitchSecondary &&
        secondaryLocation != null &&
        secondaryLocation.valid &&
        primaryLocation != null &&
        haversineKm(
              solved.lat,
              solved.lng,
              primaryLocation.lat,
              primaryLocation.lng,
            ) >
            placeSwitchKm) {
      final secAddr = pickAddress(secondaryLocation);
      final secRaw = await submit(
        secondaryLocation.lat,
        secondaryLocation.lng,
        secAddr,
      );
      if (isChaoxingSignSuccess(secRaw)) {
        return LocationSignOutcome(
          ok: true,
          message: '签到成功（次地点）',
          usedLat: secondaryLocation.lat,
          usedLng: secondaryLocation.lng,
          usedAddress: secAddr,
          addrSource: teacher.isNotEmpty ? 'teacher' : 'local',
          calibrated: true,
          usedTriangulation: true,
        );
      }
      final d2 = parseDistanceMeters(secRaw);
      if (d2 != null && d2 > 0) {
        return probeFrom(
          secondaryLocation,
          d2,
          allowSwitchSecondary: false,
        );
      }
    }
    return LocationSignOutcome(
      ok: false,
      message: (solvedRaw ?? '').trim().isEmpty
          ? '三点定位校准后仍未在范围内'
          : solvedRaw!.trim(),
      usedLat: solved.lat,
      usedLng: solved.lng,
      usedAddress: finalAddr,
      usedTriangulation: true,
    );
  }

  final probed = await probeFrom(
    first,
    d0,
    allowSwitchSecondary: !firstIsSecondary,
  );
  if (probed != null && probed.ok) {
    if (courseId.isNotEmpty) probeCooldowns?.remove(courseId);
    return probed;
  }

  if (courseId.isNotEmpty) {
    probeCooldowns?[courseId] = now.add(probeCooldown);
  }
  return probed ??
      LocationSignOutcome(
        ok: false,
        message: '坐标探测失败（距教师指定点 ${d0.toStringAsFixed(1)} 米）',
        usedLat: first.lat,
        usedLng: first.lng,
        usedAddress: initialAddr,
        usedTriangulation: true,
      );
}
