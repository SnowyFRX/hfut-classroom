/// Seconds or HH:MM:SS.mmm, never a frame number (recordings may have VFR).
double parseTime(String value) {
  final parts = value.split(':');
  if (parts.isEmpty || parts.length > 3) throw FormatException('无效时间：$value');
  var seconds = 0.0;
  for (var i = 0; i < parts.length; i++) {
    final number = double.tryParse(parts[i]);
    if (number == null ||
        !number.isFinite ||
        number < 0 ||
        (parts.length > 1 && i > 0 && number >= 60) ||
        (i < parts.length - 1 && number != number.floorToDouble())) {
      throw FormatException('无效时间：$value');
    }
    seconds = seconds * 60 + number;
  }
  return seconds;
}

List<double> frameTimes({
  String? at,
  String? from,
  String? to,
  String? every,
  int limit = 100,
}) {
  if (limit < 1 || limit > 1000) {
    throw const FormatException('limit 必须在 1–1000 之间。');
  }
  final result = <double>[];
  if (at != null) {
    if (from != null || to != null || every != null) {
      throw const FormatException('at 和范围采样不能同时指定。');
    }
    result.addAll(at.split(',').map((s) => parseTime(s.trim())));
  } else {
    if (to == null || every == null) {
      throw const FormatException('请指定 --at，或 --from/--to/--every。');
    }
    final start = parseTime(from ?? '0');
    final end = parseTime(to);
    final interval = parseTime(every);
    if (interval <= 0 || end < start) {
      throw const FormatException('采样间隔必须大于零，结束时间不能早于开始时间。');
    }
    final count = ((end - start) / interval + 1e-9).floor() + 1;
    if (count > limit) {
      throw const FormatException('截图数量超过 limit，请增大间隔或显式提高 --limit（最多 1000）。');
    }
    result.addAll(List.generate(count, (i) => start + i * interval));
  }
  final sorted = result.toSet().toList()..sort();
  if (sorted.isEmpty || sorted.length > limit) {
    throw const FormatException('截图数量超过 limit。');
  }
  return sorted;
}
