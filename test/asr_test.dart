import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/asr.dart';
import 'package:hfut_live/services/process_tools.dart';

class AsrAdapter implements HttpClientAdapter {
  final String mode;
  final Cancellation? cancellation;
  int submissions = 0;
  AsrAdapter(this.mode, {this.cancellation});
  @override
  Future<ResponseBody> fetch(
    RequestOptions request,
    Stream<Uint8List>? stream,
    Future<void>? cancelFuture,
  ) async {
    dynamic data;
    if (request.path.endsWith('/transcription')) {
      submissions++;
      expect(request.headers['X-DashScope-Async'], 'enable');
      expect(request.data['input']['file_urls'], [
        'https://audio.test/lesson.mp3',
      ]);
      data = {
        'output': {'task_id': 'test-task', 'task_status': 'PENDING'},
      };
    } else if (request.path.contains('/tasks/')) {
      if (mode == 'cancel') {
        cancellation!.cancel();
        data = {
          'output': {'task_status': 'RUNNING'},
        };
      } else {
        data = {
          'output': {
            'task_status': 'SUCCEEDED',
            'results': [
              mode == 'failed-subtask'
                  ? {
                      'subtask_status': 'FAILED',
                      'message': 'FILE_DOWNLOAD_FAILED',
                    }
                  : {
                      'subtask_status': 'SUCCEEDED',
                      'transcription_url':
                          'https://results.test/transcript.json',
                    },
            ],
          },
        };
      }
    } else {
      expect(request.uri.host, 'results.test');
      expect(request.headers.containsKey('Authorization'), isFalse);
      data = {
        'transcripts': [
          {
            'text': '这是测试课堂。',
            'sentences': [
              {'begin_time': 0, 'end_time': 1200, 'text': '这是测试课堂。'},
            ],
          },
        ],
      };
    }
    return ResponseBody.fromString(
      jsonEncode(data),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test(
    'ASR records submission before polling and resumes without a second submission',
    () async {
      final adapter = AsrAdapter('success');
      final client = Dio()..httpClientAdapter = adapter;
      final asr = CloudAsr(AppSettings(), client: client);
      final events = <String>[];
      await asr.recognizeUrl(
        'https://audio.test/lesson.mp3',
        'test-key',
        Cancellation(),
        onSubmitting: () async {
          events.add('submitting');
        },
        onSubmitted: (id) async {
          events.add(id);
        },
      );
      expect(events, ['submitting', 'test-task']);
      final resumed = await asr.resume('test-task', 'test-key', Cancellation());
      expect(resumed.text, '这是测试课堂。');
      expect(adapter.submissions, 1);
      client.close();
    },
  );
  test(
    'ASR async workflow downloads text without forwarding the credential to storage',
    () async {
      final adapter = AsrAdapter('success');
      final client = Dio()..httpClientAdapter = adapter;
      final asr = CloudAsr(AppSettings(), client: client);
      final result = await asr.recognizeUrl(
        'https://audio.test/lesson.mp3',
        'test-key',
        Cancellation(),
      );
      expect(result.text, '这是测试课堂。');
      expect(result.segments, hasLength(1));
      expect(adapter.submissions, 1);
      client.close();
    },
  );
  test(
    'a successful parent task with failed audio subtask is reported as failure',
    () async {
      final client = Dio()..httpClientAdapter = AsrAdapter('failed-subtask');
      await expectLater(
        CloudAsr(AppSettings(), client: client).recognizeUrl(
          'https://audio.test/lesson.mp3',
          'test-key',
          Cancellation(),
        ),
        throwsA(
          isA<ApiToolException>().having(
            (e) => e.message,
            'message',
            contains('FILE_DOWNLOAD_FAILED'),
          ),
        ),
      );
      client.close();
    },
  );
  test(
    'cancellation interrupts ASR polling without resubmitting the job',
    () async {
      final cancel = Cancellation();
      final adapter = AsrAdapter('cancel', cancellation: cancel);
      final client = Dio()..httpClientAdapter = adapter;
      await expectLater(
        CloudAsr(
          AppSettings(),
          client: client,
        ).recognizeUrl('https://audio.test/lesson.mp3', 'test-key', cancel),
        throwsA(isA<TaskCancelled>()),
      );
      expect(adapter.submissions, 1);
      client.close();
    },
  );
}
