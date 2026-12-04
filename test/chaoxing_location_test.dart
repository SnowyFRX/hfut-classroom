import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/chaoxing_location.dart';

void main() {
  group('学习通位置距离解析与三角定位', () {
    test('parseDistanceMeters 支持中文与 errorLocation 两种错误格式', () {
      expect(parseDistanceMeters('您当前距教师指定签到地点 420.5 米'), closeTo(420.5, 1e-6));
      expect(parseDistanceMeters('errorLocation1_312'), closeTo(312.0, 1e-6));
      expect(parseDistanceMeters('ERRORLOCATION2_88.25'), closeTo(88.25, 1e-6));
      expect(parseDistanceMeters('success'), isNull);
      expect(parseDistanceMeters(''), isNull);
    });

    test('probeOffsetDeg 在高纬度地区按 cos(lat) 放大经度偏移', () {
      final low = probeOffsetDeg(1000, 10.0);
      final high = probeOffsetDeg(1000, 60.0);
      expect(high.dLng, greaterThan(high.dLat * 1.8));
      expect(high.dLng, greaterThan(low.dLng));
    });

    test('solveTriangulation 根据三点观测距离反算目标坐标误差 < 5 米', () {
      const targetLat = 31.7730;
      const targetLng = 117.2060;
      final points = [
        (lat: 31.7680, lng: 117.2010),
        (lat: 31.7775, lng: 117.2005),
        (lat: 31.7710, lng: 117.2125),
      ];
      final obs = points
          .map(
            (p) => (
              lat: p.lat,
              lng: p.lng,
              meters: haversineKm(p.lat, p.lng, targetLat, targetLng) * 1000.0,
            ),
          )
          .toList();

      final solved = solveTriangulation(obs);
      expect(solved, isNotNull);
      final errMeters =
          haversineKm(solved!.lat, solved.lng, targetLat, targetLng) * 1000.0;
      expect(errMeters, lessThan(5.0));
    });

    test('executeLocationSign：优先 teacherPlace，课程记忆→主→次地点零噪音直试', () async {
      const courseMem = GeoPoint(address: '老图坐标', lat: 31.8400, lng: 117.2900);
      const primary = GeoPoint(address: '主校区', lat: 31.7700, lng: 117.2000);
      const secondary = GeoPoint(address: '屯溪路校区', lat: 31.8440, lng: 117.2950);

      final submitted = <({double lat, double lng, String addr})>[];
      final outcome = await executeLocationSign(
        courseId: 'c1',
        teacherPlace: '翡翠湖科教楼A座',
        preferredLocation: courseMem,
        primaryLocation: primary,
        secondaryLocation: secondary,
        submit: (lat, lng, addr) async {
          submitted.add((lat: lat, lng: lng, addr: addr));
          // 课程记忆 & 主地点模拟超距，次地点模拟命中
          if ((lat - secondary.lat).abs() < 1e-4) {
            return 'success';
          }
          if ((lat - courseMem.lat).abs() < 1e-4) {
            return '距教师指定签到地点 600 米';
          }
          return '距教师指定签到地点 12000 米';
        },
      );

      // 课程记忆超出 -> 直接按 fallback 跳到次地点命中（只提交了 2 次：courseMem + secondary）
      expect(outcome.ok, isTrue);
      expect(outcome.addrSource, 'teacher');
      expect(outcome.usedAddress, '翡翠湖科教楼A座');
      expect(outcome.usedLat, secondary.lat);
      expect(submitted.length, 2);
      expect(submitted.every((e) => e.addr == '翡翠湖科教楼A座'), isTrue);
    });

    test('executeLocationSign：默认关闭三角定位，超距后绝不发起偏移试探', () async {
      const primary = GeoPoint(address: '翡翠湖', lat: 31.7700, lng: 117.2000);
      var callCount = 0;

      final outcome = await executeLocationSign(
        courseId: 'c2',
        teacherPlace: '',
        primaryLocation: primary,
        triangulationEnabled: false,
        submit: (lat, lng, addr) async {
          callCount++;
          return '距教师指定签到地点 500 米';
        },
      );

      expect(outcome.ok, isFalse);
      expect(outcome.usedTriangulation, isFalse);
      expect(callCount, 1);
    });

    test('executeLocationSign：开启三角定位可校准命中，失败后写入 30 分钟冷却', () async {
      const targetLat = 31.7750;
      const targetLng = 117.2070;
      const primary = GeoPoint(address: '翡翠湖', lat: 31.7700, lng: 117.2000);

      // 1) 三点定位反算后距离 < 80m 即判 success
      final okOutcome = await executeLocationSign(
        courseId: 'c3',
        teacherPlace: '科教楼',
        primaryLocation: primary,
        triangulationEnabled: true,
        submit: (lat, lng, addr) async {
          final distM = haversineKm(lat, lng, targetLat, targetLng) * 1000.0;
          if (distM <= 80.0) return 'success';
          return '距教师指定签到地点 ${distM.toStringAsFixed(1)} 米';
        },
      );
      expect(okOutcome.ok, isTrue);
      expect(okOutcome.calibrated, isTrue);
      expect(okOutcome.usedTriangulation, isTrue);
      expect(
        haversineKm(
              okOutcome.usedLat!,
              okOutcome.usedLng!,
              targetLat,
              targetLng,
            ) *
            1000.0,
        lessThan(80.0),
      );

      // 2) 探测始终未命中时触发 30 分钟冷却，期间再次自动触发直接跳过
      final cooldowns = <String, DateTime>{};
      var t = DateTime(2026, 12, 1, 9, 0, 0);
      var tries = 0;

      final failOutcome = await executeLocationSign(
        courseId: 'c4',
        teacherPlace: '未知教室',
        primaryLocation: primary,
        triangulationEnabled: true,
        isAutoTrigger: true,
        probeCooldowns: cooldowns,
        nowProvider: () => t,
        submit: (lat, lng, addr) async {
          tries++;
          return '距教师指定签到地点 950.0 米';
        },
      );
      expect(failOutcome.ok, isFalse);
      expect(cooldowns.containsKey('c4'), isTrue);
      expect(cooldowns['c4'], t.add(const Duration(minutes: 30)));
      final triesAfterFirstFail = tries;
      expect(triesAfterFirstFail, greaterThan(1));

      // 10 分钟后再次自动触发：仅提交初始点 1 次后直接跳过探测
      t = t.add(const Duration(minutes: 10));
      final cooledOutcome = await executeLocationSign(
        courseId: 'c4',
        teacherPlace: '未知教室',
        primaryLocation: primary,
        triangulationEnabled: true,
        isAutoTrigger: true,
        probeCooldowns: cooldowns,
        nowProvider: () => t,
        submit: (lat, lng, addr) async {
          tries++;
          return '距教师指定签到地点 950.0 米';
        },
      );
      expect(cooledOutcome.ok, isFalse);
      expect(cooledOutcome.message, contains('冷却期'));
      expect(tries, triesAfterFirstFail + 1);
    });
  });
}
