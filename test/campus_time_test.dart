import 'package:cron/cron.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/services/campus_time.dart';

void main() {
  test('绝对时刻转北京墙钟，与设备时区无关', () {
    final wall = toCampus(DateTime.utc(2026, 12, 8, 7, 49));
    expect(wall.isUtc, isFalse);
    expect(
      [wall.year, wall.month, wall.day, wall.hour, wall.minute],
      [2026, 12, 8, 15, 49],
    );
    // 跨日
    final late = toCampus(DateTime.utc(2026, 12, 31, 17, 30));
    expect([late.year, late.month, late.day, late.hour], [2027, 1, 1, 1]);
  });

  test('北京墙钟转 UTC；往返一致', () {
    final wall = DateTime(2026, 12, 8, 15, 49);
    expect(campusToUtc(wall), DateTime.utc(2026, 12, 8, 7, 49));
    expect(toCampus(campusToUtc(wall)), wall);
    final utc = DateTime.utc(2026, 1, 1);
    expect(campusToUtc(utc), utc);
  });

  test('campusNow 与 UTC 当前时间相差 8 小时', () {
    final now = campusNow();
    final utc = DateTime.now().toUtc();
    final asUtc = DateTime.utc(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute,
      now.second,
    );
    expect(asUtc.difference(utc).inMinutes.round(), closeTo(480, 1));
    expect(campusToday().hour, 0);
  });

  test('字符串解析：带时区按绝对时刻，不带时区视为北京时间', () {
    expect(
      parseInstant('2026-12-08T15:49:00'),
      DateTime.utc(2026, 12, 8, 7, 49),
    );
    expect(
      parseInstant('2026-12-08T07:49:00Z'),
      DateTime.utc(2026, 12, 8, 7, 49),
    );
    expect(
      parseInstant('2026-12-08T16:49:00+09:00'),
      DateTime.utc(2026, 12, 8, 7, 49),
    );
    expect(parseInstant(''), isNull);
    final wall = parseCampus('2026-12-08T07:49:00Z')!;
    expect([wall.hour, wall.minute], [15, 49]);
    expect(parseCampus('2026-12-08 15:49:00')!.hour, 15);
    expect(asCampusWall(DateTime.utc(2026, 12, 8, 13)).hour, 21);
    expect(asCampusWall(DateTime(2026, 12, 8, 21)).hour, 21);
  });

  test('毫秒时间戳按北京时间显示', () {
    final ms = DateTime.utc(2026, 12, 8, 1, 5).millisecondsSinceEpoch;
    expect(campusFromMillis(ms).hour, 9);
  });

  test('Cron 表达式按北京墙钟匹配：工作日 21:00', () {
    final schedule = Schedule.parse('0 21 * * 1-5');
    // 2026-12-08 是周二；北京 21:00 = UTC 13:00
    final wall = toCampus(DateTime.utc(2026, 12, 8, 13));
    expect(
      schedule.shouldRunAt(
        DateTime(wall.year, wall.month, wall.day, wall.hour, wall.minute),
      ),
      isTrue,
    );
    final tokyoWall = DateTime(2026, 12, 8, 22); // 同一时刻的东京墙钟不应触发
    expect(schedule.shouldRunAt(tokyoWall), isFalse);
  });

  test('untilCampus：不带时区的预约按北京时间计算剩余时间', () {
    final target = campusNow().add(const Duration(minutes: 30));
    expect(untilCampus(target).inMinutes, inInclusiveRange(29, 30));
  });
}
