import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/services/asr.dart';

void main() {
  test(
    'ASR file server supports ranges and only serves the selected secret path',
    () async {
      final root = await Directory.systemTemp.createTemp('hfut-audio-test-');
      final file = File('${root.path}/课程.mp3');
      await file.writeAsBytes(List.generate(100, (i) => i));
      final server = AudioFileServer(file);
      final port = await server.start();
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await server.close();
        if (root.path.contains('hfut-audio-test-')) {
          await root.delete(recursive: true);
        }
      });
      final url = Uri.parse('http://127.0.0.1:$port${server.accessPath}');
      final request = await client.getUrl(url);
      request.headers.set('Range', 'bytes=10-19');
      final response = await request.close();
      expect(response.statusCode, 206);
      expect(response.headers.value('Content-Range'), 'bytes 10-19/100');
      expect(
        await response.expand((part) => part).toList(),
        List.generate(10, (i) => i + 10),
      );
      final forbidden = await (await client.getUrl(
        Uri.parse('http://127.0.0.1:$port/'),
      )).close();
      expect(forbidden.statusCode, 404);
      await forbidden.drain();
      final invalidRequest = await client.getUrl(url);
      invalidRequest.headers.set('Range', 'bytes=120-150');
      final invalid = await invalidRequest.close();
      expect(invalid.statusCode, 416);
      await invalid.drain();
    },
  );
}
