import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../models/course.dart';
import '../models/job.dart';
import 'storage.dart';

/// Each job is durable independently. An old/empty window cannot replace the
/// entire history when it closes. Tombstones prevent stale windows resurrecting
/// records which the user explicitly removed.
class JobHistory {
  final AppStorage storage;
  final Map<String, String> _saved = {};
  bool loaded = false;
  JobHistory(this.storage);
  String _record(String id) =>
      p.join('history', 'jobs', '${Uri.encodeComponent(id)}.json');
  Future<Set<String>> _removed() async =>
      ((await storage.readJson('history/removed.json')) as List? ?? [])
          .whereType<String>()
          .toSet();

  Future<List<MediaJob>> load({
    String? downloadDirectory,
  }) => storage.exclusive('job-history', () async {
    final removed = await _removed();
    final records = <String, Map<String, dynamic>>{};
    // Migrate without modifying the old index: it remains a recovery source.
    for (final raw in jsonList(await storage.readJson('jobs.json'))) {
      final id = '${raw['id'] ?? ''}';
      if (id.isNotEmpty && !removed.contains(id)) records[id] = raw;
    }
    final directory = Directory(p.join(storage.root.path, 'history', 'jobs'));
    if (await directory.exists()) {
      final names = <String>{};
      await for (final file in directory.list()) {
        if (file is! File) continue;
        final name = p.basename(file.path);
        if (name.endsWith('.json')) names.add(name);
        if (name.endsWith('.json.bak')) {
          names.add(name.substring(0, name.length - 4));
        }
      }
      for (final name in names) {
        final raw = jsonMap(
          await storage.readJson(p.join('history', 'jobs', name)),
        );
        final id = '${raw['id'] ?? ''}';
        if (id.isNotEmpty && !removed.contains(id)) records[id] = raw;
      }
    }
    if (downloadDirectory != null && downloadDirectory.isNotEmpty) {
      await _recoverTranscripts(downloadDirectory, records, removed);
    }
    final result = <MediaJob>[];
    for (final entry in records.entries) {
      final job = MediaJob.fromJson(entry.value);
      result.add(job);
      final filename = _record(entry.key);
      final saved = await storage.readJson(filename);
      if (saved == null ||
          (jsonMap(saved)['transcript'] == null &&
              entry.value['transcript'] is Map)) {
        await storage.writeJson(filename, entry.value);
      }
      // Loaded records remain read-only unless this queue actually changes them.
      _saved[entry.key] = jsonEncode(job.toJson());
    }
    loaded = true;
    result.sort((a, b) => b.created.compareTo(a.created));
    return result;
  });

  Future<void> _recoverTranscripts(
    String directory,
    Map<String, Map<String, dynamic>> records,
    Set<String> removed,
  ) async {
    final root = Directory(directory);
    if (!await root.exists()) return;
    final directories = [root];
    try {
      await for (final entity in root.list(followLinks: false)) {
        if (entity is Directory) directories.add(entity);
      }
      for (final folder in directories) {
        await for (final entity in folder.list(followLinks: false)) {
          if (entity is! File) continue;
          final match = RegExp(
            r'_(\d{13,20}(?:-\d+)?)\.json$',
          ).firstMatch(p.basename(entity.path));
          if (match == null) continue;
          final id = match[1]!;
          final existing = records[id];
          if (removed.contains(id) ||
              (existing != null &&
                  (existing['kind'] != 'transcript' ||
                      existing['transcript'] is Map))) {
            continue;
          }
          Map<String, dynamic> raw;
          try {
            raw = jsonMap(jsonDecode(await entity.readAsString()));
          } on FormatException {
            continue;
          }
          if (raw['text'] is! String || raw['segments'] is! List) continue;
          final base = p.withoutExtension(entity.path);
          final stem = p
              .basename(base)
              .substring(0, p.basename(base).length - id.length - 1);
          final separator = stem.lastIndexOf('_');
          final channel = separator < 0
              ? '恢复的转写'
              : stem.substring(separator + 1);
          final title = separator < 0 ? stem : stem.substring(0, separator);
          final micros = int.tryParse(id.split('-').first);
          var created = (await entity.stat()).modified;
          if (micros != null &&
              micros >= 946684800000000 &&
              micros < 4102444800000000) {
            created = DateTime.fromMicrosecondsSinceEpoch(micros);
          }
          var media = '';
          for (final extension in ['mp3', 'mp4']) {
            if (await File('$base.$extension').exists()) {
              media = '$base.$extension';
              break;
            }
          }
          final job = MediaJob(
            id: id,
            title: title,
            course: folder.path == root.path ? '本地转写' : p.basename(folder.path),
            source: MediaSource(id: 'recovered:$id', name: channel, url: media),
            kind: JobKind.transcript,
            created: created,
            status: JobStatus.completed,
            stage: '已完成 · 从文件恢复',
            progress: 1,
            output: await File('$base.txt').exists()
                ? '$base.txt'
                : entity.path,
            transcript: Transcript.fromJson(raw),
          );
          records[id] = {
            ...job.toJson(),
            if (existing != null) ...{
              'title': existing['title'] ?? job.title,
              'course': existing['course'] ?? job.course,
              'created': existing['created'] ?? job.created.toIso8601String(),
              'source': existing['source'] ?? job.source.toJson(),
            },
          };
        }
      }
    } on FileSystemException {
      // An unavailable output folder must not discard the independent history.
    }
  }

  Future<void> save(List<Map<String, dynamic>> records) async {
    if (!loaded) throw StateError('任务记录尚未读取，不能覆盖历史。');
    await storage.exclusive('job-history', () async {
      final removed = await _removed();
      for (final record in records) {
        final id = '${record['id']}';
        if (removed.contains(id)) continue;
        final encoded = jsonEncode(record);
        if (_saved[id] == encoded) continue;
        await storage.writeJson(_record(id), record);
        _saved[id] = encoded;
      }
    });
  }

  Future<void> remove(String id) => storage.exclusive('job-history', () async {
    final removed = await _removed();
    removed.add(id);
    await storage.writeJson('history/removed.json', removed.toList());
    _saved.remove(id);
  });
}
