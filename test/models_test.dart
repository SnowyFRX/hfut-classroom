import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/hfut_api.dart';
import 'package:hfut_live/services/process_tools.dart';
import 'package:hfut_live/app_controller.dart';

void main() {
  test(
    'calendar merges a lesson with its recording without dropping future lessons',
    () {
      final past = Course({
        'id': 'live-past',
        'name': '程序设计',
        'scheduleId': 's1',
        'status': 3,
        'startTime': '2026-10-13 08:00:00',
      });
      final future = Course({
        'id': 'live-future',
        'name': '程序设计',
        'scheduleId': 's2',
        'status': 1,
        'startTime': '2026-10-14 08:00:00',
      });
      final record = Course({
        'id': 'recording:r1',
        'name': '程序设计',
        'scheduleId': 's1',
        'status': 3,
        'startTime': '2026-10-13 08:01:00',
        '_recordingResource': true,
        '_resourceId': 'r1',
      });
      final merged = AppController.mergeCourseRecords([past, future], [record]);
      expect(merged, hasLength(2));
      expect(merged.first.raw['_resourceId'], 'r1');
      expect(merged.last.status, 1);
    },
  );
  test('CAS AES matches the independent Python cryptography vector', () {
    expect(
      HfutApi.encryptPassword('test123', '0123456789abcdef'),
      'wimqsozORw4JqtZqxZ+NkQ==',
    );
  });
  test('calendar preserves overnight lessons but rejects 1970 timestamps', () {
    final course = Course({
      'startTime': '2026-10-13 23:00:00',
      'endTime': '2026-10-14 01:00:00',
    });
    expect(course.occursOn(DateTime(2026, 10, 13)), isTrue);
    expect(course.occursOn(DateTime(2026, 10, 14)), isTrue);
    expect(course.occursOn(DateTime(2026, 10, 15)), isFalse);
    expect(Course({'startTime': '1970-01-25 05:02:39'}).start, isNull);
  });
  test('replay parser never treats ended live streams as recorded media', () {
    expect(
      HfutApi.recordingSources({
        'itemList': [
          {'url': 'rtmp://host/live/old'},
        ],
      }),
      isEmpty,
    );
    final sources = HfutApi.recordingSources({
      'resource': {
        'fileList': [
          {'id': 'a', 'name': '老师', 'httpUrl0': 'https://host/replay.mp4'},
          {'id': 'b', 'httpUrl0': 'https://host/replay.mp4'},
        ],
      },
    });
    expect(sources, hasLength(1));
    expect(sources.single.live, isFalse);
  });
  test('hidden resource still yields its visible replay files', () {
    // 平台把旧课资源标为 isVisible=0（不在列表显示），文件本身仍可播放
    final sources = HfutApi.recordingSources({
      'resource': {
        'isVisible': 0,
        'fileList': [
          {
            'id': 'a',
            'sceneName': '教师',
            'isVisible': 1,
            'httpPath': 'http://host/vod/teacher_HD.mp4',
          },
          {
            'id': 'b',
            'sceneName': 'PPT',
            'isVisible': 0,
            'httpPath': 'http://host/vod/ppt_HD.mp4',
          },
        ],
      },
    });
    expect(sources.map((s) => s.name), ['教师']);
  });
  test('proxy mapping preserves query signatures and unrelated hosts', () {
    final settings = AppSettings(external: true);
    expect(
      settings.rewriteUrl('http://172.31.241.177:81/live/a.m3u8?sig=a%2Fb'),
      'https://livelocal.cxmlbt-tec.top:30081/live/a.m3u8?sig=a%2Fb',
    );
    expect(
      settings.rewriteUrl('https://example.org/a.mp4'),
      'https://example.org/a.mp4',
    );
  });
  test('transcript exporter supports provider schemas and millisecond SRT', () {
    final result = Transcript.fromAsr({
      'transcripts': [
        {
          'transcript': '课堂内容。',
          'sentences': [
            {'begin_time': 1050, 'end_time': 2100, 'text': '课堂内容。'},
          ],
        },
      ],
    });
    expect(result.text, '课堂内容。');
    expect(result.srt, contains('00:00:01,050 --> 00:00:02,100'));
    expect(Transcript.fromJson(result.toJson()).text, result.text);
  });
  test(
    'file names stay valid on Windows and audio size has bounded bitrate',
    () {
      expect(safeFilename('CON'), '_CON');
      expect(safeFilename('课/堂?'), '课_堂_');
      expect(ProcessTools.targetBitrate(3600, 50), inInclusiveRange(16, 128));
      expect(ProcessTools.targetBitrate(100000, 1), 16);
    },
  );
}
