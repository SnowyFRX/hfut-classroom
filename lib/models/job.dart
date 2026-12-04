import 'course.dart';

enum JobKind { video, audio, transcript }

enum JobStatus { queued, running, completed, failed, cancelled }

class MediaJob {
  final String id;
  final String title;
  final String course;
  final MediaSource source;
  final JobKind kind;
  final DateTime created;
  DateTime? notBefore;
  JobStatus status;
  String stage;
  double progress;
  String output;
  String error;
  Transcript? transcript;
  MediaJob({
    required this.id,
    required this.title,
    required this.course,
    required this.source,
    required this.kind,
    DateTime? created,
    this.notBefore,
    this.status = JobStatus.queued,
    this.stage = '等待处理',
    this.progress = 0,
    this.output = '',
    this.error = '',
    this.transcript,
  }) : created = created ?? DateTime.now();
  String get kindLabel => switch (kind) {
    JobKind.video => '视频下载',
    JobKind.audio => '音频下载',
    JobKind.transcript => '课程转写',
  };
  bool get active => status == JobStatus.queued || status == JobStatus.running;
  bool get isScheduledPending =>
      status == JobStatus.queued &&
      notBefore != null &&
      notBefore!.isAfter(DateTime.now());
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'course': course,
    'source': source.toJson(),
    'kind': kind.name,
    'created': created.toIso8601String(),
    if (notBefore != null) 'notBefore': notBefore!.toUtc().toIso8601String(),
    'status': status.name,
    'stage': stage,
    'progress': progress,
    'output': output,
    'error': error,
    'transcript': transcript?.toJson(),
  };
  factory MediaJob.fromJson(Map<String, dynamic> v) {
    final status = JobStatus.values.firstWhere(
      (s) => s.name == v['status'],
      orElse: () => JobStatus.failed,
    );
    final parsedNotBefore = v['notBefore'] is String
        ? DateTime.tryParse('${v['notBefore']}')
        : null;
    final keepScheduled =
        status == JobStatus.queued &&
        parsedNotBefore != null &&
        parsedNotBefore.isAfter(DateTime.now());
    final interrupted =
        !keepScheduled &&
        (status == JobStatus.running || status == JobStatus.queued);
    return MediaJob(
      id: '${v['id']}',
      title: '${v['title']}',
      course: '${v['course']}',
      source: MediaSource.fromJson(jsonMap(v['source'])),
      kind: JobKind.values.firstWhere(
        (k) => k.name == v['kind'],
        orElse: () => JobKind.video,
      ),
      created: DateTime.tryParse('${v['created']}'),
      notBefore: parsedNotBefore,
      status: interrupted ? JobStatus.failed : status,
      stage: interrupted ? '应用关闭，任务已中断，可重试' : '${v['stage'] ?? ''}',
      progress: (v['progress'] as num?)?.toDouble() ?? 0,
      output: '${v['output'] ?? ''}',
      error: '${v['error'] ?? ''}',
      transcript: v['transcript'] is Map
          ? Transcript.fromJson(jsonMap(v['transcript']))
          : null,
    );
  }
}
