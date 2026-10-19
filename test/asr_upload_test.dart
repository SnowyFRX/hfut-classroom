import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/asr.dart';
import 'package:hfut_live/services/process_tools.dart';
import 'asr_test.dart' show AsrAdapter;

class UploadAdapter extends AsrAdapter {
  final Cancellation? cancelOnUpload;
  int uploads = 0;
  UploadAdapter({this.cancelOnUpload}) : super('success');
  @override
  Future<ResponseBody> fetch(
    RequestOptions request,
    Stream<Uint8List>? stream,
    Future<void>? cancelFuture,
  ) async {
    if (request.path.endsWith('/uploads')) {
      expect(request.headers['Authorization'], 'Bearer test-key');
      expect(request.queryParameters['model'], AppSettings().asrModel);
      return ResponseBody.fromString(
        jsonEncode({
          'data': {
            'upload_host': 'https://uploads.test',
            'upload_dir': 'temporary/model',
            'signature': 'signed-policy',
            'policy': 'private-policy',
            'oss_access_key_id': 'upload-only-key',
            'max_file_size_mb': 100,
          },
        }),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    if (request.uri.host == 'uploads.test') {
      expect(request.headers.containsKey('Authorization'), isFalse);
      final form = request.data as FormData;
      expect(
        form.fields.any((item) => item.value.contains('test-key')),
        isFalse,
      );
      expect(form.fields.toMap()['x-oss-object-acl'], 'private');
      expect(form.files, hasLength(1));
      if (stream != null) await stream.drain<void>();
      uploads++;
      cancelOnUpload?.cancel();
      return ResponseBody.fromString('', 200);
    }
    if (request.path.endsWith('/transcription')) {
      expect(request.headers['X-DashScope-OssResourceResolve'], 'enable');
      expect(
        (request.data['input']['file_urls'] as List).single,
        startsWith('oss://temporary/model/'),
      );
      // The shared adapter checks the remaining submission/poll/result contract.
      request.data['input']['file_urls'] = ['https://audio.test/lesson.mp3'];
    }
    return super.fetch(request, stream, cancelFuture);
  }
}

extension _Entries on List<MapEntry<String, String>> {
  Map<String, String> toMap() => Map.fromEntries(this);
}

void main() {
  test(
    'temporary upload separates provider credentials and records one submission',
    () async {
      final root = await Directory.systemTemp.createTemp('hfut-upload-');
      final audio = File('${root.path}/fixture.mp3');
      await audio.writeAsBytes([1, 2, 3, 4]);
      final adapter = UploadAdapter();
      final client = Dio()..httpClientAdapter = adapter;
      addTearDown(() async {
        client.close();
        await root.delete(recursive: true);
      });
      final events = <String>[];
      final result = await CloudAsr(AppSettings(), client: client)
          .transcribeUploaded(
            audio.path,
            'test-key',
            Cancellation(),
            onSubmitting: () async => events.add('submitting'),
            onSubmitted: (id) async => events.add(id),
          );
      expect(result.text, '这是测试课堂。');
      expect(adapter.uploads, 1);
      expect(adapter.submissions, 1);
      expect(events, ['submitting', 'test-task']);
    },
  );

  test(
    'cancelling upload prevents a billable transcription submission',
    () async {
      final root = await Directory.systemTemp.createTemp('hfut-upload-cancel-');
      final audio = File('${root.path}/fixture.mp3');
      await audio.writeAsBytes([1, 2, 3]);
      final cancellation = Cancellation();
      final adapter = UploadAdapter(cancelOnUpload: cancellation);
      final client = Dio()..httpClientAdapter = adapter;
      addTearDown(() async {
        client.close();
        await root.delete(recursive: true);
      });
      await expectLater(
        CloudAsr(
          AppSettings(),
          client: client,
        ).transcribeUploaded(audio.path, 'test-key', cancellation),
        throwsA(isA<TaskCancelled>()),
      );
      expect(adapter.submissions, 0);
    },
  );
}
