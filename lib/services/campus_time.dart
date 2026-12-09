/// 统一的北京时间（UTC+8）工具。
///
/// 学校课表、签到、预约等「墙钟时间」一律按北京时间理解，与设备时区无关。
/// 约定：
/// - 课表等墙钟时间用不带时区的 `DateTime`（isUtc == false）保存北京时间的年月日时分。
/// - 「现在」与它比较时必须用 [campusNow]，不能用 `DateTime.now()`。
/// - 需要绝对时刻（上报服务器、持久化、定时器）时用 [campusToUtc]。
/// - 显示服务器给出的绝对时刻（UTC、毫秒时间戳）时先用 [toCampus] 转成北京墙钟。
library;

/// 北京时间相对 UTC 的偏移（中国不实行夏令时）
const campusUtcOffset = Duration(hours: 8);

/// 把一个绝对时刻转成北京时间墙钟（不带时区）。
/// 不带时区的输入按设备本地时刻理解（与 `DateTime.now()` 一致）。
DateTime toCampus(DateTime instant) {
  final t = instant.toUtc().add(campusUtcOffset);
  return DateTime(
    t.year,
    t.month,
    t.day,
    t.hour,
    t.minute,
    t.second,
    t.millisecond,
    t.microsecond,
  );
}

/// 当前的北京时间墙钟，可直接与课表时间比较
DateTime campusNow() => toCampus(DateTime.now());

/// 北京时间墙钟 → UTC 绝对时刻。已是 UTC 的值原样返回。
DateTime campusToUtc(DateTime wall) => wall.isUtc
    ? wall
    : DateTime.utc(
        wall.year,
        wall.month,
        wall.day,
        wall.hour,
        wall.minute,
        wall.second,
        wall.millisecond,
        wall.microsecond,
      ).subtract(campusUtcOffset);

/// 北京时间今天 0 点（墙钟）
DateTime campusToday() {
  final now = campusNow();
  return DateTime(now.year, now.month, now.day);
}

/// 毫秒时间戳 → 北京时间墙钟（学习通、雨课堂接口常用）
DateTime campusFromMillis(int millis) =>
    toCampus(DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true));

/// 解析时间字符串：带时区（Z / +08:00）的按绝对时刻转北京墙钟；不带时区的视为北京墙钟。
DateTime? parseCampus(String? text) {
  final raw = (text ?? '').trim();
  if (raw.isEmpty) return null;
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return null;
  final hasZone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$').hasMatch(raw);
  return hasZone ? toCampus(parsed) : parsed;
}

/// 距离某个北京墙钟时刻还有多久（已过去则为负）
Duration untilCampus(DateTime wall) =>
    campusToUtc(wall).difference(DateTime.now().toUtc());

/// 两个日期（北京墙钟）是否同一天
bool sameCampusDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// 统一成北京墙钟：UTC 值转换，不带时区的值视为已是北京墙钟
DateTime asCampusWall(DateTime t) => t.isUtc ? toCampus(t) : t;

/// 解析为绝对时刻：带时区的按原样；不带时区的视为北京墙钟。返回 UTC。
DateTime? parseInstant(String? text) {
  final raw = (text ?? '').trim();
  if (raw.isEmpty) return null;
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return null;
  final hasZone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$').hasMatch(raw);
  return hasZone ? parsed.toUtc() : campusToUtc(parsed);
}
