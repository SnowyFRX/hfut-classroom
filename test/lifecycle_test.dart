import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/models/academic_course.dart';
import 'package:hfut_live/models/course.dart';
import 'package:hfut_live/models/job.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/services/hfut_api.dart';
import 'package:hfut_live/services/job_history.dart';
import 'package:hfut_live/services/job_queue.dart';
import 'package:hfut_live/services/storage.dart';
import 'package:path/path.dart' as p;

class TestStorage extends AppStorage {
  final secrets = <String, String>{};
  TestStorage(super.root);
  @override
  Future<String> secret(String key) async => secrets[key] ?? '';
  @override
  Future<void> setSecret(String key, String value) async {
    secrets[key] = value;
  }
}

class LoginApi extends HfutApi {
  String mode = 'valid';
  bool captcha = false;
  bool rejectCaptcha = false;
  int restores = 0;
  int logins = 0;
  int renewals = 0;
  int refreshes = 0;
  final started = Completer<void>();
  Completer<void>? gate;
  LoginApi() : super(AppSettings());
  @override
  String get sessionToken => 'renewed-test-token';
  @override
  Future<void> restoreToken(String token) async {
    restores++;
    if (!started.isCompleted) started.complete();
    await gate?.future;
    if (mode == 'network') throw const ApiException('网络暂时不可用');
    if (mode == 'invalid') throw const ApiException('会话过期', needsLogin: true);
  }

  @override
  Future<void> loginWithToken(String token) async {
    renewals++;
    if (mode == 'invalid') throw const ApiException('会话过期', needsLogin: true);
  }

  @override
  Future<LoginChallenge> prepareLogin() async =>
      LoginChallenge({}, captcha, false, null);
  @override
  Future<void> login(
    String username,
    String password, {
    String captcha = '',
    void Function(String)? onStage,
  }) async {
    logins++;
    if (rejectCaptcha) throw const ApiException('请填写验证码', needsCaptcha: true);
  }

  @override
  Future<List<Course>> courses({void Function(int, int)? onProgress}) async {
    refreshes++;
    return [];
  }

  @override
  Future<List<AcademicCourse>> academicCourses() async => [];
}

MediaJob fixtureJob(String id, {String text = '课堂内容'}) => MediaJob(
  id: id,
  title: '测试课堂',
  course: '数学',
  source: const MediaSource(id: 'teacher', name: '老师', url: 'test.mp3'),
  kind: JobKind.transcript,
  status: JobStatus.completed,
  stage: '已完成',
  progress: 1,
  transcript: Transcript(text, [TranscriptSegment(0, 1000, text)]),
);

void main() {
  late Directory root;
  late TestStorage storage;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('hfut-lifecycle-');
    storage = TestStorage(root);
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  AppController controller(LoginApi api) => AppController(
    storage,
    AppSettings(downloadDirectory: p.join(root.path, 'downloads')),
    api: api,
  );
  test(
    'startup restores a saved session without waiting to show cached data',
    () async {
      storage.secrets['session_token'] = 'saved-test-token';
      final api = LoginApi()..gate = Completer<void>();
      final app = controller(api);
      final initializing = app.initialize();
      await api.started.future;
      expect(app.ready, isTrue);
      expect(app.restoringSession, isTrue);
      api.gate!.complete();
      await initializing;
      expect(app.connected, isTrue);
      expect(api.restores, 1);
      expect(api.logins, 0);
      await app.shutdown();
    },
  );
  test(
    'temporary network failure keeps credentials and refresh reconnects',
    () async {
      storage.secrets['session_token'] = 'saved-test-token';
      final api = LoginApi()..mode = 'network';
      final app = controller(api);
      await app.initialize();
      expect(app.connected, isFalse);
      expect(await storage.secret('session_token'), 'saved-test-token');
      expect(api.renewals, 0);
      api.mode = 'valid';
      await app.refresh();
      expect(app.connected, isTrue);
      expect(api.refreshes, 1);
      await app.shutdown();
    },
  );
  test(
    'expired session uses saved password only when CAS needs no verification',
    () async {
      storage.secrets.addAll({
        'session_token': 'expired',
        'username': 'fixture-user',
        'password': 'fixture-password',
      });
      final api = LoginApi()..mode = 'invalid';
      final app = controller(api);
      await app.initialize();
      expect(api.logins, 1);
      expect(app.connected, isTrue);
      expect(await storage.secret('session_token'), 'renewed-test-token');
      await app.shutdown();
    },
  );
  test(
    'server captcha rejection preserves password and asks for user input after one attempt',
    () async {
      storage.secrets.addAll({
        'session_token': 'expired',
        'username': 'fixture-user',
        'password': 'fixture-password',
      });
      final api = LoginApi()
        ..mode = 'invalid'
        ..captcha = true
        ..rejectCaptcha = true;
      final app = controller(api);
      await app.initialize();
      expect(api.logins, 1);
      expect(app.challenge?.needsCaptcha, isTrue);
      expect(app.message, contains('验证码'));
      expect(await storage.secret('password'), 'fixture-password');
      await app.shutdown();
    },
  );
  test(
    'advertised captcha does not block automatic login when server accepts an empty code',
    () async {
      storage.secrets.addAll({'username': 'fixture', 'password': 'fixture'});
      final api = LoginApi()..captcha = true;
      final app = controller(api);
      await app.initialize();
      expect(api.logins, 1);
      expect(app.connected, isTrue);
      await app.setAutomaticLogin(false);
      expect(await storage.secret('auto_login'), 'disabled');
      await app.shutdown();
    },
  );
  test(
    'closing while login is pending cannot reconnect a closed app',
    () async {
      storage.secrets['session_token'] = 'saved-test-token';
      final api = LoginApi()..gate = Completer<void>();
      final app = controller(api);
      final starting = app.initialize();
      await api.started.future;
      await app.shutdown();
      api.gate!.complete();
      await starting;
      expect(app.connected, isFalse);
      expect(api.refreshes, 0);
    },
  );
  test(
    'explicit logout disables automatic password login while keeping saved credentials',
    () async {
      storage.secrets.addAll({
        'session_token': 'saved',
        'username': 'fixture',
        'password': 'fixture',
      });
      final first = controller(LoginApi());
      await first.initialize();
      await first.logout();
      await first.shutdown();
      final api = LoginApi();
      final next = controller(api);
      await next.initialize();
      expect(next.connected, isFalse);
      expect(api.restores + api.logins, 0);
      expect(await storage.secret('password'), 'fixture');
      await next.shutdown();
    },
  );
  test(
    'history survives two windows saving and an unloaded window closing',
    () async {
      final a = JobHistory(storage);
      final b = JobHistory(AppStorage(root));
      await a.load();
      await b.load();
      await Future.wait([
        a.save([fixtureJob('one').toJson()]),
        b.save([fixtureJob('two').toJson()]),
      ]);
      final queue = JobQueue(storage, LoginApi(), AppSettings());
      await queue
          .shutdown(); // This queue has never loaded the persisted history.
      final restored = await JobHistory(storage).load();
      expect(restored.map((j) => j.id).toSet(), {'one', 'two'});
      expect(restored.every((j) => j.transcript?.text == '课堂内容'), isTrue);
      queue.api.close();
    },
  );
  test(
    'stale window does not overwrite a newer result or resurrect removed history',
    () async {
      final a = JobHistory(storage);
      await a.load();
      final original = fixtureJob('one');
      await a.save([original.toJson()]);
      final b = JobHistory(AppStorage(root));
      final stale = await b.load();
      original.transcript = const Transcript('新结果', []);
      await a.save([original.toJson()]);
      await b.save(stale.map((j) => j.toJson()).toList());
      expect((await JobHistory(storage).load()).single.transcript?.text, '新结果');
      await a.remove('one');
      stale.single.stage = '旧窗口关闭';
      await b.save(stale.map((j) => j.toJson()).toList());
      expect(await JobHistory(storage).load(), isEmpty);
    },
  );
  test(
    'legacy transcript migrates and valid backup survives a corrupt primary',
    () async {
      final original = fixtureJob('legacy');
      await storage.writeJson('jobs.json', [original.toJson()]);
      final history = JobHistory(storage);
      expect((await history.load()).single.transcript?.text, '课堂内容');
      original.stage = '第二次保存';
      await history.save([original.toJson()]);
      await File(
        p.join(root.path, 'history', 'jobs', 'legacy.json'),
      ).writeAsString('{broken');
      await File(p.join(root.path, 'jobs.json')).writeAsString('{broken');
      final restored = await JobHistory(storage).load();
      expect(restored.single.transcript?.text, '课堂内容');
    },
  );
  test(
    'orphaned output recovers once and explicit removals remain removed',
    () async {
      const id = '1792004866671042';
      final output = Directory(p.join(root.path, 'downloads', '数学'));
      await output.create(recursive: true);
      final base = p.join(output.path, '数学 · 10-15 08_00_教师_$id');
      await File('$base.json').writeAsString(
        jsonEncode(
          const Transcript('已恢复', [
            TranscriptSegment(1000, 2000, '已恢复'),
          ]).toJson(),
        ),
      );
      await File('$base.txt').writeAsString('已恢复');
      final history = JobHistory(storage);
      final restored = await history.load(
        downloadDirectory: output.parent.path,
      );
      expect(restored.single.id, id);
      expect(restored.single.title, '数学 · 10-15 08_00');
      expect(restored.single.transcript?.segments.single.startMs, 1000);
      expect(
        (await JobHistory(storage).load(downloadDirectory: output.parent.path)),
        hasLength(1),
      );
      await history.remove(id);
      expect(
        await JobHistory(storage).load(downloadDirectory: output.parent.path),
        isEmpty,
      );
    },
  );
  test(
    'completed export repairs an interrupted metadata record and stays durable without the export',
    () async {
      const id = '1792004866671042';
      final original = fixtureJob(id)
        ..transcript = null
        ..status = JobStatus.running;
      await storage.writeJson('jobs.json', [original.toJson()]);
      final output = Directory(p.join(root.path, 'downloads', '数学'));
      await output.create(recursive: true);
      final file = File(p.join(output.path, '数学_教师_$id.json'));
      await file.writeAsString(
        jsonEncode(const Transcript('完整结果', []).toJson()),
      );
      final restored = await JobHistory(
        storage,
      ).load(downloadDirectory: output.parent.path);
      expect(restored.single.status, JobStatus.completed);
      expect(restored.single.transcript?.text, '完整结果');
      await file.delete();
      expect(
        (await JobHistory(storage).load()).single.transcript?.text,
        '完整结果',
      );
    },
  );
  test(
    'corrupt JSON uses backup, and writing again does not replace good backup with corruption',
    () async {
      await storage.writeJson('settings.json', {'version': 1});
      await storage.writeJson('settings.json', {'version': 2});
      await File(p.join(root.path, 'settings.json')).writeAsString('partial');
      expect((await storage.readJson('settings.json'))['version'], 1);
      await storage.writeJson('settings.json', {'version': 3});
      await File(p.join(root.path, 'settings.json')).writeAsString('partial');
      expect((await storage.readJson('settings.json'))['version'], 1);
    },
  );
}
