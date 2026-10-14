import 'dart:convert';

Map<String, dynamic> jsonMap(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
List<Map<String, dynamic>> jsonList(dynamic value) => value is List
    ? value.whereType<Map>().map(jsonMap).toList()
    : <Map<String, dynamic>>[];
int number(dynamic value, [int fallback = 0]) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? fallback;
DateTime? courseDate(dynamic value) {
  final date = DateTime.tryParse('$value');
  return date != null && date.year >= 2000 && date.year <= 2100 ? date : null;
}

class Course {
  final Map<String, dynamic> raw;
  Course(Map<String, dynamic> value) : raw = Map.unmodifiable(value);
  factory Course.fromJson(Map<String, dynamic> value) => Course(value);
  String get id => '${raw['id'] ?? ''}';
  String get name => '${raw['name'] ?? '未命名课程'}';
  String get subject =>
      '${raw['courseName'] ?? name.split(RegExp(r'[-_]')).first}';
  String get classroom => '${raw['classroomName'] ?? '教室待定'}';
  String get organization => '${raw['organizationName'] ?? ''}';
  String get teacher =>
      '${raw['teacherName'] ?? (name.split('-').length > 1 ? name.split('-')[1] : '')}';
  int get status => number(raw['status']);
  String get statusLabel =>
      '${raw['statusName'] ?? switch (status) {
            1 => '未开始',
            2 => '进行中',
            3 => '已结束',
            _ => '待确认',
          }}';
  DateTime? get start => courseDate(raw['startTime']);
  DateTime? get end => courseDate(raw['endTime']);
  String get webPath => '${raw['moocWebPath'] ?? '/live/$id'}';
  bool get hasReplay => '${raw['resourceId'] ?? ''}'.isNotEmpty;
  bool get allowDownload => ![false, 0, '0'].contains(raw['isAllowDownload']);
  bool occursOn(DateTime day) {
    final begin = start;
    if (begin == null) return false;
    final boundary = DateTime(day.year, day.month, day.day);
    final finish = end != null && end!.isAfter(begin)
        ? end!
        : begin.add(const Duration(minutes: 1));
    return begin.isBefore(boundary.add(const Duration(days: 1))) &&
        finish.isAfter(boundary);
  }

  Map<String, dynamic> toJson() => Map.of(raw);
}

class MediaSource {
  final String id;
  final String name;
  final String url;
  final bool live;
  final bool audio;
  final String quality;
  final List<String> alternativeUrls;
  const MediaSource({
    required this.id,
    required this.name,
    required this.url,
    this.live = false,
    this.audio = false,
    this.quality = '',
    this.alternativeUrls = const [],
  });
  bool get isPpt => RegExp(r'ppt|电脑|课件', caseSensitive: false).hasMatch(name);
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'url': url,
    'live': live,
    'audio': audio,
    'quality': quality,
    'alternativeUrls': alternativeUrls,
  };
  factory MediaSource.fromJson(Map<String, dynamic> value) => MediaSource(
    id: '${value['id'] ?? ''}',
    name: '${value['name'] ?? '画面'}',
    url: '${value['url'] ?? ''}',
    live: value['live'] == true,
    audio: value['audio'] == true,
    quality: '${value['quality'] ?? ''}',
    alternativeUrls: (value['alternativeUrls'] as List? ?? const [])
        .whereType<String>()
        .toList(),
  );
}

class CourseDetail {
  final Course course;
  final List<MediaSource> streams;
  final List<MediaSource> recordings;
  final Map<String, dynamic> raw;
  const CourseDetail({
    required this.course,
    required this.streams,
    required this.recordings,
    required this.raw,
  });
}

class TranscriptSegment {
  final int startMs;
  final int endMs;
  final String text;
  const TranscriptSegment(this.startMs, this.endMs, this.text);
  Map<String, dynamic> toJson() => {
    'startMs': startMs,
    'endMs': endMs,
    'text': text,
  };
}

class Transcript {
  final String text;
  final List<TranscriptSegment> segments;
  const Transcript(this.text, this.segments);
  factory Transcript.fromAsr(Map<String, dynamic> value) {
    final tracks = jsonList(value['transcripts']);
    final segments = <TranscriptSegment>[];
    for (final track in tracks) {
      for (final sentence in jsonList(track['sentences'])) {
        segments.add(
          TranscriptSegment(
            number(sentence['begin_time']),
            number(sentence['end_time']),
            '${sentence['text'] ?? ''}',
          ),
        );
      }
    }
    segments.sort((a, b) => a.startMs.compareTo(b.startMs));
    final text = tracks
        .map((t) => '${t['text'] ?? t['transcript'] ?? ''}')
        .where((t) => t.isNotEmpty)
        .join('\n\n');
    return Transcript(
      text.isEmpty ? segments.map((s) => s.text).join('\n') : text,
      segments,
    );
  }
  factory Transcript.fromJson(Map<String, dynamic> value) => Transcript(
    '${value['text'] ?? ''}',
    jsonList(value['segments'])
        .map(
          (s) => TranscriptSegment(
            number(s['startMs']),
            number(s['endMs']),
            '${s['text'] ?? ''}',
          ),
        )
        .toList(),
  );
  static String timestamp(int ms, {bool srt = false}) {
    final hours = ms ~/ 3600000;
    final minutes = ms ~/ 60000 % 60;
    final seconds = ms ~/ 1000 % 60;
    final base =
        '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    return srt ? '$base,${(ms % 1000).toString().padLeft(3, '0')}' : base;
  }

  String get timestamped =>
      segments.map((s) => '[${timestamp(s.startMs)}] ${s.text}').join('\n');
  String get srt => segments.indexed
      .map(
        (e) =>
            '${e.$1 + 1}\n${timestamp(e.$2.startMs, srt: true)} --> ${timestamp(e.$2.endMs, srt: true)}\n${e.$2.text}\n',
      )
      .join('\n');
  Map<String, dynamic> toJson() => {
    'text': text,
    'segments': segments.map((s) => s.toJson()).toList(),
  };
  String toEncodedJson() =>
      const JsonEncoder.withIndent('  ').convert(toJson());
}
