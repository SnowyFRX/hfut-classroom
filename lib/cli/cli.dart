import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import '../models/course.dart';
import '../models/settings.dart';
import '../services/hfut_api.dart';
import '../services/process_tools.dart';
import 'agent_cli.dart';
import 'helper_cli.dart';
import 'jobs.dart';
import 'relay_cli.dart';
import 'store.dart';
import '../services/campus_time.dart';

class CliFailure implements Exception {
  final String code;
  final String message;
  final int exitCode;
  final Map<String, dynamic> details;
  const CliFailure(
    this.code,
    this.message,
    this.exitCode, [
    this.details = const {},
  ]);
}

ArgParser cliParser() {
  final parser = ArgParser();
  for (final name in [
    'json',
    'help',
    'cached',
    'refresh',
    'wait',
    'ensure-transcript',
    'password-stdin',
    'token-stdin',
    'api-key-stdin',
    'resubmit',
    'all-accounts',
    'auto-sign',
    'auto-submit',
    'confirm-billing',
    'relay-token-stdin',
    'relay-access-key-stdin',
    'network-secret-stdin',
  ]) {
    parser.addFlag(name, negatable: false);
  }
  for (final name in [
    'data-dir',
    'session-id',
    'course',
    'teacher',
    'date',
    'from-date',
    'to-date',
    'status',
    'username',
    'challenge-id',
    'captcha',
    'file',
    'source-id',
    'channel',
    'output',
    'at',
    'from',
    'to',
    'every',
    'limit',
    'width',
    'format',
    'job-id',
    'request-id',
    'kind',
    'query',
    'chunk',
    'chunk-size',
    'context',
    'timeout',
    'title',
    'input',
    'summary-id',
    'platform',
    'server',
    'course-id',
    'class-id',
    'cpi',
    'lesson-id',
    'content',
    'uid',
    'interval',
    'duration',
    'delay',
    'mode',
    'relay-url',
    'code',
    'prefer',
    'broker-url',
    'since',
    'categories',
    'enabled',
    'prompt',
    'base-url',
    'model',
    'auto-answer-submit',
    'auto-sign-submit',
    'auto-analyze',
    'push-anomalies',
    'max-steps',
    'error',
    'source',
    'template-id',
    'id',
    'category',
    'description',
    'cron',
    'run-at',
    'auto-summarize',
    'peer-url',
    'network-name',
    'virtual-ip',
    'target-ip',
    'target-port',
    'local-port',
    'frp-server',
    'frp-port',
    'remote-port',
    'role',
    'rpc-port',
  ]) {
    parser.addOption(name);
  }
  return parser;
}

const commandHelp = <String, String>{
  'capabilities': '列出命令、参数、退出码及行为约定',
  'auth status': '验证当前会话；不输出 Token',
  'auth challenge': '获取 CAS 挑战/验证码图片，5 分钟有效',
  'auth login':
      '--username NAME --password-stdin [--challenge-id ID --captcha CODE]；或 HFUT_USERNAME/HFUT_PASSWORD',
  'auth token': '--token-stdin；或 HFUT_TOKEN',
  'auth logout': '删除本地业务会话和 CLI 登录挑战',
  'auth asr-key': '--api-key-stdin；保存转写密钥到系统安全凭据库',
  'sessions list':
      '[--course TEXT --teacher TEXT --date today|yesterday|YYYY-MM-DD --from-date DATE --to-date DATE --status scheduled|live|ended --cached|--refresh]',
  'sessions show': '--session-id ID [--cached]',
  'recordings list': '--session-id ID；返回通道 ID，不输出带签名的媒体 URL',
  'recordings download':
      '--session-id ID [--source-id ID|--channel ppt|teacher|auto --kind video|audio --wait --output DIR]',
  'frames capture':
      '--session-id ID 或 --file PATH；--at 00:15:30.500,120 或 --from 60 --to 180 --every 30；[--channel ppt|teacher|auto --source-id ID --format png|jpg --width 1600 --limit 100 --wait --output DIR]',
  'classroom prepare':
      '--session-id ID 或 --file PATH；[--ensure-transcript --wait --channel auto --output DIR]',
  'transcript generate':
      '--session-id ID 或 --file PATH [--wait --output DIR]；使用已配置的 DashScope，上传音频识别',
  'transcript read':
      '--job-id ID 或 --file transcript.json 或 --session-id ID；[--chunk 1 --chunk-size 80]',
  'transcript search': '同 read，外加 --query TEXT [--context 2 --limit 100]',
  'jobs list': '[--session-id ID --limit 100]',
  'jobs status': '--job-id ID',
  'jobs wait': '--job-id ID [--timeout 300]；超时仍返回任务状态',
  'jobs cancel': '--job-id ID；仅取消本地处理，云端识别可能继续',
  'jobs retry': '--job-id ID [--wait]；已有云端 taskId 时只恢复轮询；提交结果未知须显式 --resubmit',
  'summary save':
      '--session-id ID --input FILE|- [--title TEXT]；保存 Agent 生成的 Markdown',
  'summary list': '[--session-id ID --query TEXT --limit 100]',
  'summary show': '--summary-id ID',
  'helper accounts list': '列出学习通/雨课堂账号（脱敏，不含 Cookie/密码）',
  'helper accounts remove': '--uid UID [--platform chaoxing|rainClassroom]；删除账号及 Cookie',
  'helper login qr':
      '--platform chaoxing|rainClassroom [--server yuketang|pro|changjiang|huanghe --output qr.png --wait --timeout 180]',
  'helper courses list': '[--platform all|chaoxing|rainClassroom]；列出课程（含雨课堂正在上课状态）',
  'helper activities list': '--course-id ID --class-id ID --cpi ID；列出学习通课程活动',
  'helper sign qr': '(--content URL | --file IMAGE_PATH) [--all-accounts]；解析并执行学习通/雨课堂签到',
  'helper scan-watch':
      '--session-id ID [--source-id ID --interval 15 --duration 3600 --auto-sign --all-accounts]；定时截取 PPT 通道帧扫签到码',
  'helper auto-answer':
      '--platform rainClassroom|chaoxing [--lesson-id ID | --course-id ID --class-id ID --cpi ID] [--delay 15 --duration 3600 --auto-submit]',
  'relay mode':
      '[--mode direct|relay|p2p|external --relay-url URL --relay-token-stdin --relay-access-key-stdin]；查看或切换直连/中继/P2P打洞模式',
  'relay status': '[--relay-url URL]；检查当前连接模式及中继 /healthz 连通性',
  'relay join':
      '--code XXXX-XXXX [--prefer https|p2p --broker-url URL]；输入配对码加入中继，自动写入线路、密钥与设备凭据',
  'relay pair-code':
      '[--wait --relay-url URL --broker-url URL]；已连接中继时生成 8 位配对码邀请其他设备',
  'relay pair': '[--relay-url URL --output pair_qr.png --wait --timeout 180]；配对中继设备',
  'relay p2p-config':
      '[--role host|client --peer-url URL --network-name NAME --network-secret-stdin --virtual-ip IP --target-ip IP --target-port PORT --local-port PORT --rpc-port PORT]；配置并生成 EasyTier --no-tun 配置文件',
  'relay p2p-status': '[--rpc-port 15889]；查询当前 EasyTier P2P 打洞或中转对端状态',
  'relay frp-config':
      '[--frp-server HOST --frp-port 7000 --local-port 8765 --remote-port 18765]；配置并生成 frpc 公网代理发布文件（Token 可通过 HFUT_FRP_TOKEN 传入）',
  'relay jobs list': '[--relay-url HTTPS_URL]；查询远端 Linux 中继后台任务',
  'relay jobs status': '--job-id ID [--relay-url HTTPS_URL]；查询远端中继任务状态',
  'relay jobs submit':
      '--session-id ID --source-id ID --kind video|audio|transcript|scan|answer|auto_scan|auto_answer [--request-id ID --confirm-billing --relay-url HTTPS_URL]',
  'relay jobs cancel': '--job-id ID [--relay-url HTTPS_URL]；取消远端中继任务',
  'relay helper accounts': '[--relay-url HTTPS_URL]；通过中继远程查看课程助手账号',
  'relay helper courses':
      '[--platform all|chaoxing|rainClassroom --relay-url HTTPS_URL]；通过中继远程查看课程',
  'relay helper sign-qr':
      '(--content URL | --file IMAGE_PATH) [--all-accounts --relay-url HTTPS_URL]；通过中继远程执行扫码签到',
  'relay notifications list':
      '[--since N --categories csv --limit N --relay-url HTTPS_URL]；拉取中继消息推送',
  'relay notifications prefs':
      '[--categories csv --enabled true|false --relay-url HTTPS_URL]；查看或更新中继推送偏好',
  'relay notifications test': '[--relay-url HTTPS_URL]；向当前设备发送一条中继测试推送',
  'agent config':
      '[--base-url URL --model NAME --enabled true|false --auto-answer-submit true|false --auto-sign-submit true|false --auto-analyze true|false --push-anomalies true|false --max-steps N --api-key-stdin --relay-url URL]；查看或更新内置 Agent 配置（不输出明文 Key）',
  'agent run':
      '[--prompt TEXT --file PATH --template-id ID --session-id ID --course TEXT --relay-url URL]；调用内置 Agent 执行对话与工具调用（支持附件、模板渲染与多会话）',
  'agent analyze':
      '--session-id ID [--course TEXT --relay-url URL]；触发课后/转写分析并保存总结',
  'agent event':
      '--kind quiz|homework|lesson_ended|anomaly|sign [--platform ... --title ... --content ... --session-id ... --course ... --course-id ... --class-id ... --cpi ... --lesson-id ... --source ... --error ... --all-accounts --relay-url URL]；手动或脚本触发 Agent 回调事件',
  'agent runs': '[--limit 20 --relay-url URL]；列出最近 Agent 运行记录与工具轨迹',
  'agent templates list': '[--relay-url URL]；列出所有内置与自定义提示词模板',
  'agent templates save':
      '--title NAME --content TEXT [--category TEXT --description TEXT --id ID --relay-url URL]；保存或更新提示词模板',
  'agent templates delete':
      '--id ID [--relay-url URL]；删除自定义提示词模板（或恢复内置模板默认内容）',
  'agent schedules list': '[--relay-url URL]；列出所有定时任务',
  'agent schedules add':
      '--title NAME --kind transcribe|agent_prompt|auto_scan [--cron "0 21 * * 1-5" | --run-at ISO] [--course TEXT --session-id ID --channel auto|ppt|teacher --template-id ID --prompt TEXT --auto-summarize true|false --relay-url URL]；新增定时任务',
  'agent schedules toggle':
      '--id ID --enabled true|false [--relay-url URL]；启用或停用定时任务',
  'agent schedules run':
      '--id ID [--relay-url URL]；立即触发执行一次定时任务（含定时转文字 ASR）',
  'agent schedules delete': '--id ID [--relay-url URL]；删除定时任务',
};

Future<int> runCli(List<String> arguments) async {
  var command = '';
  CliContext? context;
  try {
    final args = cliParser().parse(arguments);
    command = args.rest.join(' ');
    if (command == 'jobs _run') {
      context = await CliContext.create(args);
      await AgentJobs(context).run(requiredOption(args, 'job-id'));
      return 0;
    }
    if (args['help'] == true || command.isEmpty || command == 'capabilities') {
      if (args['help'] == true && args['json'] != true) {
        stdout.writeln(
          'HFUT Classroom CLI\n${commandHelp.entries.map((e) => '${e.key}\n  ${e.value}').join('\n')}\n所有命令支持 --json、--data-dir。默认输出 JSON。',
        );
      } else {
        emit(command.isEmpty ? 'capabilities' : command, {
          'version': '1.0.0',
          'commands': commandHelp,
          'time': {
            'unit': 'seconds',
            'accepted': ['SS.mmm', 'HH:MM:SS.mmm'],
            'frames': '首个不早于指定时刻的解码画面；actualMs 为媒体相对时间',
          },
          'output': '单个 JSON 对象写 stdout；媒体 URL、Cookie、Token 和密码不输出',
          'jobs': {
            'detached': true,
            'idempotent': true,
            'maxFrames': 1000,
            'defaultFrameLimit': 100,
            'cancel': '本地取消不保证停止已提交的云端任务',
          },
          'exitCodes': {
            '0': 'success or pending job',
            '2': 'invalid arguments',
            '3': 'authentication or human input required',
            '4': 'not found',
            '5': 'network/API failure',
            '6': 'media/IO failure',
            '7': 'failed/cancelled/interrupted job',
          },
        });
      }
      return 0;
    }
    if (!commandHelp.containsKey(command)) {
      throw const CliFailure('invalid_command', '未知命令；请运行 capabilities。', 2);
    }
    context = await CliContext.create(args);
    final data = await context.dispatch(command);
    emit(command, data);
    if (data is Map &&
        ['failed', 'cancelled', 'interrupted'].contains(data['state'])) {
      return 7;
    }
    return 0;
  } catch (error) {
    final failure = error is CliFailure
        ? error
        : error is FormatException || error is ArgParserException
        ? CliFailure(
            'invalid_arguments',
            error is FormatException ? error.message : '$error',
            2,
          )
        : error is ApiException
        ? CliFailure(
            error.needsLogin ? 'authentication_required' : 'api_error',
            error.message,
            error.needsLogin ? 3 : 5,
          )
        : error is ApiToolException
        ? CliFailure('media_error', error.message, 6)
        : error is FileSystemException
        ? const CliFailure('file_error', '文件读写失败，请检查路径、权限和磁盘空间。', 6)
        : const CliFailure('operation_failed', '操作失败，请检查配置或运行环境。', 6);
    stdout.writeln(
      jsonEncode({
        'schemaVersion': 1,
        'ok': false,
        'command': command,
        'error': {
          'code': failure.code,
          'message': failure.message,
          ...failure.details,
        },
      }),
    );
    return failure.exitCode;
  } finally {
    context?.api.close();
  }
}

void emit(String command, dynamic data) => stdout.writeln(
  jsonEncode({
    'schemaVersion': 1,
    'ok': true,
    'command': command,
    'data': data,
  }),
);
String requiredOption(ArgResults args, String name) {
  final value = args[name] as String?;
  if (value == null || value.trim().isEmpty) {
    throw CliFailure('invalid_arguments', '缺少 --$name。', 2);
  }
  return value;
}

int positiveOption(
  ArgResults args,
  String name,
  int fallback, {
  int maximum = 10000,
}) {
  final value = args[name] == null ? fallback : int.tryParse('${args[name]}');
  if (value == null || value < 1 || value > maximum) {
    throw CliFailure('invalid_arguments', '--$name 必须在 1–$maximum 之间。', 2);
  }
  return value;
}

class CliContext {
  final ArgResults args;
  final AgentStore store;
  final HfutApi api;
  final bool usingRelay;
  final String relayBase;
  bool _authenticated = false;
  bool _authLocked = false;
  CliContext(
    this.args,
    this.store,
    this.api, {
    this.usingRelay = false,
    this.relayBase = '',
  });
  static Future<CliContext> create(ArgResults args) async {
    final store = AgentStore(args['data-dir'] as String?);
    await store.initialize();
    final settings = await store.settings();
    final relayArg = (args['relay-url'] as String? ?? '').trim();
    if (relayArg.isNotEmpty) {
      settings.external = false;
      settings.relayMode = RelayConnectionMode.relayHttps;
      settings.relayBase = relayArg;
    }
    var accessKey = (Platform.environment['RELAY_ACCESS_KEY'] ?? '').trim();
    if (accessKey.isEmpty) {
      try {
        accessKey = (await store.secret('relay_access_key')).trim();
      } catch (_) {}
    }
    final api = HfutApi(settings)..setRelayAccessKey(accessKey);
    return CliContext(
      args,
      store,
      api,
      usingRelay: settings.usingRelay,
      relayBase: settings.effectiveRelayBase,
    );
  }

  Future<void> authenticate() async {
    if (_authenticated) return;
    // 中继模式下用配对得到的设备凭据，而不是学校会话
    final token = usingRelay
        ? await credential('RELAY_TOKEN', 'relay_token')
        : await credential('HFUT_TOKEN', 'session_token');
    if (token.isEmpty) {
      if (usingRelay) {
        throw const CliFailure(
          'authentication_required',
          '尚未配对中继，请运行 relay join --code 配对码。',
          3,
        );
      }
      throw const CliFailure(
        'authentication_required',
        '请先在桌面端登录，或使用 auth challenge/login/token。',
        3,
      );
    }
    await api.restoreToken(token);
    _authenticated = true;
  }

  Future<String> credential(String environment, String key) async {
    final value = (Platform.environment[environment] ?? '').trim();
    return value.isEmpty ? await store.secret(key) : value;
  }

  Future<String> secretInput(String flag, String environment) async {
    final value = args[flag] == true
        ? (await stdin.transform(utf8.decoder).join()).trim()
        : (Platform.environment[environment] ?? '');
    if (value.isEmpty) {
      throw CliFailure(
        'secret_required',
        '请通过 --$flag 或 $environment 提供凭据。',
        3,
      );
    }
    return value;
  }

  Future<List<Course>> sessions({bool refresh = false}) async {
    final cached =
        await store.read('sessions.json') ??
        await store.read('courses.json', shared: true);
    if (!refresh && cached is List) {
      return jsonList(cached).map(Course.fromJson).toList();
    }
    if (args['cached'] == true) {
      throw const CliFailure('cache_missing', '尚无课程缓存，请联网刷新。', 4);
    }
    await authenticate();
    final live = await api.courses();
    final catalog = await api.academicCourses();
    final recordings = <Course>[];
    for (var i = 0; i < catalog.length; i += 3) {
      final batch = catalog.skip(i).take(3);
      for (final list in await Future.wait(batch.map(api.academicRecordings))) {
        recordings.addAll(list);
      }
    }
    final result = <String, Course>{for (final c in live) c.id: c};
    String scheduleKey(Course c) =>
        '${c.raw['scheduleId']}:${c.start?.year}:${c.start?.month}:${c.start?.day}';
    final schedules = {
      for (final c in live.where(
        (c) =>
            c.status == 3 &&
            c.start != null &&
            '${c.raw['scheduleId'] ?? ''}'.isNotEmpty,
      ))
        scheduleKey(c): c,
    };
    for (final c in recordings) {
      final original = schedules[scheduleKey(c)];
      if (original == null) {
        result[c.id] = c;
      } else {
        result[original.id] = Course({
          ...original.raw,
          ...c.raw,
          'id': original.id,
          'name': original.name,
          'startTime': original.raw['startTime'],
          'endTime': original.raw['endTime'] ?? c.raw['endTime'],
        });
      }
    }
    final list = result.values.toList()
      ..sort(
        (a, b) =>
            (a.start ?? DateTime(1970)).compareTo(b.start ?? DateTime(1970)),
      );
    await store.write('sessions.json', list.map((c) => c.toJson()).toList());
    await store.write('sessions-meta.json', {
      'updatedAt': DateTime.now().toIso8601String(),
      'count': list.length,
    });
    return list;
  }

  Future<Course> session(String id) async {
    final values = await sessions(refresh: args['refresh'] == true);
    final found = values.where((c) => c.id == id).firstOrNull;
    if (found == null) {
      throw const CliFailure('session_not_found', '找不到课程，请刷新列表后使用返回的 id。', 4);
    }
    return found;
  }

  Map<String, dynamic> courseJson(Course c) => {
    'id': c.id,
    'name': c.name,
    'course': c.subject,
    'teacher': c.teacher,
    'classroom': c.classroom,
    'start': c.start?.toIso8601String(),
    'end': c.end?.toIso8601String(),
    'status': switch (c.status) {
      1 => 'scheduled',
      2 => 'live',
      3 => 'ended',
      _ => 'unknown',
    },
    'hasReplay': c.hasReplay,
    'allowDownload': c.allowDownload,
  };

  String sourceKey(MediaSource source) {
    if (!source.id.contains('://')) return source.id;
    final uri = Uri.tryParse(source.url);
    return 'source:${digest('${source.name}|${uri?.replace(query: '', fragment: '')}').substring(0, 24)}';
  }

  Future<
    ({String url, Map<String, String> headers, String sourceId, String channel})
  >
  replay(
    String sessionId, {
    String? sourceId,
    String channel = 'auto',
    bool audio = false,
  }) async {
    final course = await session(sessionId);
    if (!course.allowDownload) {
      throw const CliFailure('export_forbidden', '课程未允许导出媒体。', 5);
    }
    await authenticate();
    final detail = await api.detail(course);
    if (!detail.course.allowDownload) {
      throw const CliFailure('export_forbidden', '课程未允许导出媒体。', 5);
    }
    final sources = detail.recordings.where((s) => !s.live).toList();
    final source = sourceId != null
        ? sources.where((s) => sourceKey(s) == sourceId).firstOrNull
        : channel == 'ppt'
        ? sources.where((s) => s.isPpt).firstOrNull
        : channel == 'teacher'
        ? sources.where((s) => !s.isPpt).firstOrNull
        : audio
        ? sources.where((s) => !s.isPpt).firstOrNull ?? sources.firstOrNull
        : sources.where((s) => s.isPpt).firstOrNull ?? sources.firstOrNull;
    if (source == null) {
      throw const CliFailure(
        'recording_not_found',
        '未找到所选录播通道，请查看 recordings list。',
        4,
      );
    }
    return (
      url: source.url,
      headers: api.mediaHeaders(source.url),
      sourceId: sourceKey(source),
      channel: source.name,
    );
  }

  Future<dynamic> dispatch(String command) async {
    if (command.startsWith('agent ')) {
      return AgentCli(this).dispatch(command);
    }
    if (command.startsWith('helper ')) {
      return HelperCli(this).dispatch(command);
    }
    if (command.startsWith('relay ')) {
      return RelayCli(this).dispatch(command);
    }
    if (usingRelay && !command.startsWith('auth ')) {
      stderr.writeln('[relay] 当前处于中继代理模式: $relayBase');
    }
    if (command.startsWith('auth ') && !_authLocked) {
      return store.locked('auth', () async {
        _authLocked = true;
        try {
          return await dispatch(command);
        } finally {
          _authLocked = false;
        }
      });
    }
    switch (command) {
      case 'auth status':
        final token = await credential('HFUT_TOKEN', 'session_token');
        if (token.isEmpty) {
          return {'authenticated': false, 'reason': 'missing_session'};
        }
        await authenticate();
        return {
          'authenticated': true,
          'dataDirectory': store.root.path,
          'connectionMode': usingRelay ? 'relay' : 'direct',
          if (usingRelay) 'relayBase': relayBase,
        };
      case 'auth challenge':
        final challenge = await api.prepareLogin();
        await store.saveChallenge(await api.exportLoginChallenge());
        final id = nonce();
        final image = store.path('auth/captcha.png');
        if (challenge.image != null) {
          await File(image).parent.create(recursive: true);
          await File(image).writeAsBytes(challenge.image!, flush: true);
        }
        await store.write('auth/challenge.json', {'id': id});
        return {
          'challengeId': id,
          'needsCaptcha': challenge.needsCaptcha,
          'needsSms': challenge.needsSms,
          'image': challenge.image == null ? null : image,
          'expiresInSeconds': 300,
        };
      case 'auth login':
        final id = args['challenge-id'];
        if (id != null) {
          if (jsonMap(await store.read('auth/challenge.json'))['id'] != id) {
            throw const CliFailure('challenge_invalid', '登录挑战不匹配，请重新获取。', 3);
          }
          await api.importLoginChallenge(await store.challenge());
        } else {
          final challenge = await api.prepareLogin();
          if (challenge.needsSms) {
            throw const CliFailure(
              'challenge_required',
              '学校要求短信认证，请在官方页面完成认证后使用 Token 登录。',
              3,
            );
          }
        }
        final username =
            args['username'] as String? ??
            Platform.environment['HFUT_USERNAME'] ??
            '';
        if (username.isEmpty) {
          throw const CliFailure(
            'username_required',
            '请指定 --username 或 HFUT_USERNAME。',
            3,
          );
        }
        await api.login(
          username,
          await secretInput('password-stdin', 'HFUT_PASSWORD'),
          captcha: args['captcha'] as String? ?? '',
        );
        await store.setSecret('session_token', api.sessionToken);
        await store.setSecret('auto_login', 'enabled');
        await store.clearChallenge();
        return {'authenticated': true};
      case 'auth token':
        await api.loginWithToken(
          await secretInput('token-stdin', 'HFUT_TOKEN'),
        );
        await store.setSecret('session_token', api.sessionToken);
        await store.setSecret('auto_login', 'enabled');
        return {'authenticated': true};
      case 'auth logout':
        await store.setSecret('session_token', '');
        await store.setSecret('auto_login', 'disabled');
        await store.clearChallenge();
        return {'authenticated': false, 'scope': 'local_session'};
      case 'auth asr-key':
        await store.setSecret(
          'dashscope_key',
          await secretInput('api-key-stdin', 'DASHSCOPE_API_KEY'),
        );
        return {'saved': true};
      case 'sessions list':
        if (args['cached'] == true && args['refresh'] == true) {
          throw const CliFailure(
            'invalid_arguments',
            '--cached 与 --refresh 不能同时使用。',
            2,
          );
        }
        if (args['status'] != null &&
            !['scheduled', 'live', 'ended'].contains(args['status'])) {
          throw const CliFailure(
            'invalid_arguments',
            'status 必须为 scheduled、live 或 ended。',
            2,
          );
        }
        var values = await sessions(refresh: args['cached'] != true);
        for (final key in ['course', 'teacher']) {
          final query = args[key] as String?;
          if (query != null) {
            values = values
                .where(
                  (c) =>
                      (key == 'course' ? '${c.subject} ${c.name}' : c.teacher)
                          .toLowerCase()
                          .contains(query.toLowerCase()),
                )
                .toList();
          }
        }
        final day = args['date'] as String?;
        if (day != null) {
          final date = parseDay(day);
          values = values.where((c) => c.occursOn(date)).toList();
        }
        if (args['from-date'] != null) {
          final date = parseDay(args['from-date'] as String);
          values = values
              .where((c) => c.start != null && !c.start!.isBefore(date))
              .toList();
        }
        if (args['to-date'] != null) {
          final date = parseDay(
            args['to-date'] as String,
          ).add(const Duration(days: 1));
          values = values
              .where((c) => c.start != null && c.start!.isBefore(date))
              .toList();
        }
        if (args['status'] != null) {
          values = values
              .where((c) => courseJson(c)['status'] == args['status'])
              .toList();
        }
        final limit = positiveOption(args, 'limit', 1000);
        return {
          'sessions': values.take(limit).map(courseJson).toList(),
          'total': values.length,
          'truncated': values.length > limit,
          'cached': args['cached'],
          'cache': await store.read('sessions-meta.json'),
        };
      case 'sessions show':
        return courseJson(await session(requiredOption(args, 'session-id')));
      case 'recordings list':
        final course = await session(requiredOption(args, 'session-id'));
        await authenticate();
        final detail = await api.detail(course);
        return {
          'session': courseJson(course),
          'sources': detail.recordings
              .map(
                (s) => {
                  'id': sourceKey(s),
                  'name': s.name,
                  'isPpt': s.isPpt,
                  'live': s.live,
                },
              )
              .toList(),
        };
      case 'recordings download':
      case 'frames capture':
      case 'classroom prepare':
      case 'transcript generate':
        final kind = command == 'frames capture'
            ? 'frames'
            : command == 'transcript generate' ||
                  args['ensure-transcript'] == true
            ? 'transcript'
            : command == 'classroom prepare'
            ? 'audio'
            : args['kind'] as String? ?? 'video';
        return AgentJobs(this).submit(kind);
      case 'jobs list':
        return {
          'jobs': await AgentJobs(this).list(
            sessionId: args['session-id'] as String?,
            limit: positiveOption(args, 'limit', 100),
          ),
        };
      case 'jobs status':
        return AgentJobs(this).status(requiredOption(args, 'job-id'));
      case 'jobs wait':
        return AgentJobs(this).wait(
          requiredOption(args, 'job-id'),
          positiveOption(args, 'timeout', 300, maximum: 10800),
        );
      case 'jobs cancel':
        return AgentJobs(this).cancel(requiredOption(args, 'job-id'));
      case 'jobs retry':
        return AgentJobs(this).retry(requiredOption(args, 'job-id'));
      case 'transcript read':
      case 'transcript search':
        return readTranscript(search: command.endsWith('search'));
      case 'summary save':
        return saveSummary();
      case 'summary list':
        return listSummaries();
      case 'summary show':
        final id = requiredOption(args, 'summary-id');
        if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
          throw const CliFailure('invalid_id', '无效总结 ID。', 2);
        }
        final value = await store.read('summaries/$id.json');
        if (value == null) {
          throw const CliFailure('summary_not_found', '找不到总结。', 4);
        }
        return value;
    }
    throw const CliFailure('invalid_command', '未知命令。', 2);
  }

  Future<dynamic> readTranscript({required bool search}) async {
    String? path = args['file'] as String?;
    Map<String, dynamic>? job;
    if (path == null) {
      if (args['job-id'] != null) {
        job = await AgentJobs(this).status(args['job-id'] as String);
      } else {
        final sessionId = requiredOption(args, 'session-id');
        job = (await AgentJobs(this).list(sessionId: sessionId, limit: 10000))
            .where(
              (j) => j['state'] == 'succeeded' && j['kind'] == 'transcript',
            )
            .firstOrNull;
      }
      path = jsonMap(job?['result'])['transcript'] as String?;
    }
    if (path == null || !await File(path).exists()) {
      throw const CliFailure(
        'transcript_not_found',
        '尚无转写结果，请先运行 transcript generate。',
        4,
      );
    }
    final transcript = Transcript.fromJson(
      jsonMap(jsonDecode(await File(path).readAsString())),
    );
    final segments = transcript.segments;
    if (search) {
      final query = requiredOption(args, 'query').toLowerCase();
      final radius = args['context'] == null
          ? 2
          : int.tryParse('${args['context']}');
      if (radius == null || radius < 0 || radius > 20) {
        throw const CliFailure('invalid_arguments', 'context 必须在 0–20 之间。', 2);
      }
      final matches = <Map<String, dynamic>>[];
      final limit = positiveOption(args, 'limit', 100, maximum: 1000);
      var total = 0;
      for (var i = 0; i < segments.length; i++) {
        if (!segments[i].text.toLowerCase().contains(query)) continue;
        total++;
        if (matches.length < limit) {
          matches.add({
            'index': i,
            'segment': segments[i].toJson(),
            'context': [
              for (var k = i - radius; k <= i + radius; k++)
                if (k >= 0 && k < segments.length)
                  {'index': k, ...segments[k].toJson()},
            ],
          });
        }
      }
      return {
        'matches': matches,
        'total': total,
        'truncated': total > matches.length,
        'path': path,
      };
    }
    final chunk = positiveOption(args, 'chunk', 1);
    final size = positiveOption(args, 'chunk-size', 80, maximum: 500);
    final selected = segments.skip((chunk - 1) * size).take(size).toList();
    // Some imported providers return text without sentence timestamps.
    final text = segments.isEmpty
        ? transcript.text
        : selected.map((s) => s.text).join('\n');
    return {
      'path': path,
      'jobId': job?['id'],
      'chunk': chunk,
      'chunkSize': size,
      'chunks': segments.isEmpty
          ? (text.length / 12000).ceil()
          : (segments.length / size).ceil(),
      'totalSegments': segments.length,
      'segments': selected.map((s) => s.toJson()).toList(),
      'text': segments.isEmpty
          ? text.substring(
              ((chunk - 1) * 12000).clamp(0, text.length),
              (chunk * 12000).clamp(0, text.length),
            )
          : text,
      'timestamped': segments.isNotEmpty,
    };
  }

  Future<dynamic> saveSummary() async {
    final sessionId = requiredOption(args, 'session-id');
    final input = requiredOption(args, 'input');
    final text = input == '-'
        ? await stdin.transform(utf8.decoder).join()
        : await File(input).readAsString();
    if (text.trim().isEmpty) {
      throw const CliFailure('empty_summary', '总结内容为空。', 2);
    }
    final id = digest('$sessionId\n$text').substring(0, 32);
    final output = store.path('summaries/$id.md');
    await Directory(p.dirname(output)).create(recursive: true);
    await File(output).writeAsString(text, flush: true);
    final record = {
      'id': id,
      'sessionId': sessionId,
      'title': args['title'] ?? '课堂总结',
      'path': output,
      'text': text,
      'createdAt': DateTime.now().toIso8601String(),
    };
    await store.write('summaries/$id.json', record);
    return record;
  }

  Future<dynamic> listSummaries() async {
    final directory = Directory(store.path('summaries'));
    final values = <Map<String, dynamic>>[];
    if (await directory.exists()) {
      await for (final entity in directory.list()) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        final record = jsonMap(jsonDecode(await entity.readAsString()));
        if (args['session-id'] != null &&
            args['session-id'] != record['sessionId']) {
          continue;
        }
        if (args['query'] != null &&
            !'${record['title']} ${record['text']}'.toLowerCase().contains(
              '${args['query']}'.toLowerCase(),
            )) {
          continue;
        }
        values.add({...record}..remove('text'));
      }
    }
    values.sort((a, b) => '${b['createdAt']}'.compareTo('${a['createdAt']}'));
    return {
      'summaries': values.take(positiveOption(args, 'limit', 100)).toList(),
      'total': values.length,
    };
  }
}

DateTime parseDay(String value) {
  // today / yesterday 按北京时间划分
  final today = campusToday();
  if (value == 'today') return today;
  if (value == 'yesterday') return today.subtract(const Duration(days: 1));
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
    throw const FormatException('日期必须为 today、yesterday 或 YYYY-MM-DD。');
  }
  final date = DateTime.tryParse(value);
  if (date == null || date.toIso8601String().substring(0, 10) != value) {
    throw const FormatException('日期无效。');
  }
  return date;
}
