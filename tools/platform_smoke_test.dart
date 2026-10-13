// Opt-in real-school smoke test. Credentials are supplied only through the process environment.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/hfut_api.dart';

void main() {
  final username = Platform.environment['HFUT_TEST_USERNAME'] ?? '';
  final password = Platform.environment['HFUT_TEST_PASSWORD'] ?? '';
  test(
    'actual school login, calendar and recording resources',
    () async {
      final api = HfutApi(AppSettings());
      try {
        await api.prepareLogin();
        await api.login(username, password);
        expect(api.authenticated, isTrue);
        final courses = await api.courses();
        expect(courses, isNotEmpty);
        print(
          'Live records: ${courses.length}; ended: ${courses.where((c) => c.status == 3).length}',
        );
        final catalog = await api.academicCourses();
        print('Academic courses: ${catalog.length}');
        if (catalog.isNotEmpty) {
          print('Catalog fields: ${catalog.first.raw.keys.join(', ')}');
          final recordings = await api.academicRecordings(catalog.first);
          print('Recording resources in first course: ${recordings.length}');
          if (recordings.isNotEmpty) {
            print(
              'Recording resource fields: ${recordings.first.raw.keys.join(', ')}',
            );
            final detail = await api.detail(recordings.first);
            print(
              'Recording channels: ${detail.recordings.length}; detail fields: ${detail.raw.keys.join(', ')}',
            );
            final files = detail.raw['fileList'];
            if (files is List && files.isNotEmpty && files.first is Map) {
              print(
                'Recording file fields: ${(files.first as Map).keys.join(', ')}',
              );
            }
            expect(detail.recordings, isNotEmpty);
          }
        }
      } finally {
        api.close();
      }
    },
    skip: username.isEmpty || password.isEmpty,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

// ignore_for_file: avoid_print
