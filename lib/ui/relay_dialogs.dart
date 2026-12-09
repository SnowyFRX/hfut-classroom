import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../app_controller.dart';
import '../models/course.dart';
import '../services/file_actions.dart';
import '../services/platform_support.dart';
import '../services/qr_decode.dart';
import 'common.dart';
import 'phone_ui.dart';
import 'relay_push_section.dart';
import '../services/campus_time.dart';

Future<void> showRelayPair(BuildContext context, AppController app) =>
    showDialog<void>(context: context, builder: (_) => _RelayPair(app));

class _RelayPair extends StatefulWidget {
  final AppController app;
  const _RelayPair(this.app);
  @override
  State<_RelayPair> createState() => _RelayPairState();
}

class _RelayPairState extends State<_RelayPair> {
  String _url = '', _error = '', _id = '', _verifier = '';
  Uint8List? _image;
  Timer? _timer;
  bool _busy = false;
  late final _origin = widget.app.settings.effectiveRelayBase;
  DateTime? _until;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    _timer?.cancel();
    setState(() {
      _busy = true;
      _error = '';
      _image = null;
    });
    try {
      final result = await widget.app.api.relayRequest(
        '/v1/pair',
        method: 'POST',
      );
      if (!mounted) return;
      _id = result['id'] as String;
      _verifier = result['verifier'] as String;
      _url = result['approvalUrl'] as String;
      final approved = Uri.tryParse(_url);
      if (approved == null ||
          approved.origin != _origin ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(_id) ||
          approved.path != '/pair/$_id') {
        throw StateError('中继返回了无效的配对地址。');
      }
      _image = encodeQrPreview(_url);
      _until = DateTime.now().add(const Duration(minutes: 3));
      _timer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_claim()),
      );
    } catch (_) {
      if (mounted) _error = '无法生成中继二维码，请核对中继地址与访问密钥后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _claim() async {
    if (_busy || !mounted) return;
    if (_until?.isBefore(DateTime.now()) == true ||
        widget.app.settings.effectiveRelayBase != _origin) {
      _timer?.cancel();
      setState(() {
        _image = null;
        _error = '二维码已过期，请重新生成。';
      });
      return;
    }
    _busy = true;
    try {
      final result = await widget.app.api.relayRequest(
        '/v1/pair/$_id',
        method: 'POST',
        data: {'verifier': _verifier},
      );
      if (!mounted) return;
      final token = result['token'];
      if (token is String && token.isNotEmpty) {
        _timer?.cancel();
        await widget.app.connectRelay(token, _origin);
        if (mounted) Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = '中继暂时无法确认配对，可以重试或重新生成。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('网页审批配对中继主机（客户端出码）'),
    scrollable: true,
    content: SizedBox(
      width: 420,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_origin),
          if (_image case final image?) ...[
            Image.memory(image, height: 220, filterQuality: FilterQuality.none),
            Text(
              '配对编号 ${_id.substring(0, 6)}。请在主机侧或已授权浏览器打开此链接，核对编号并输入管理密钥批准。',
            ),
            const SizedBox(height: 6),
            Text(
              '提示：若电脑已开启桌面胖客户端，也可返回「设置 → 连接学校平台」使用「扫主机二维码配对」一扫直连。',
              style: TextStyle(
                fontSize: 12,
                color: context.palette.mutedText,
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton.icon(
                  onPressed: () {
                    final uri = Uri.tryParse(_url);
                    if (uri != null) {
                      unawaited(
                        launchUrl(uri, mode: LaunchMode.externalApplication),
                      );
                    }
                  },
                  icon: const Icon(Icons.open_in_browser_outlined, size: 18),
                  label: const Text('在浏览器打开'),
                ),
                TextButton.icon(
                  onPressed: () => Clipboard.setData(ClipboardData(text: _url)),
                  icon: const Icon(Icons.copy_outlined, size: 18),
                  label: const Text('复制配对链接'),
                ),
              ],
            ),
          ],
          if (_error.isNotEmpty) Text(_error),
          if (_busy && _image == null) const LinearProgressIndicator(),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      TextButton(onPressed: _busy ? null : _start, child: const Text('重新生成')),
    ],
  );
}

Future<void> submitRelayJob(
  AppController app,
  Course course,
  MediaSource source,
  String kind, {
  String? question,
  DateTime? at,
}) async {
  final random = Random.secure();
  final id = List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  await app.api.relayRequest(
    '/v1/jobs',
    method: 'POST',
    data: {
      'requestId': id,
      'courseId': course.id,
      'sourceId': source.id,
      'kind': kind,
      if (at != null) 'notBefore': at.toUtc().toIso8601String(),
      if (question != null) 'question': question,
      if (kind == 'answer' || kind == 'transcript') 'confirmBilling': true,
    },
  );
}

Future<void> showRelayPptJob(
  BuildContext context,
  AppController app,
  Course course,
  MediaSource ppt,
) async {
  final input = TextEditingController();
  var kind = 'scan';
  var minutes = 0;
  try {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('Linux 中继 PPT 任务'),
          scrollable: true,
          content: SizedBox(
            width: 440,
            child: Column(
              children: [
                DropdownButton<String>(
                  value: kind,
                  isExpanded: true,
                  onChanged: (value) => setState(() => kind = value!),
                  items: const [
                    DropdownMenuItem(value: 'scan', child: Text('识别动态二维码')),
                    DropdownMenuItem(value: 'answer', child: Text('生成课堂答题草稿')),
                  ],
                ),
                DropdownButton<int>(
                  value: minutes,
                  isExpanded: true,
                  onChanged: (value) => setState(() => minutes = value!),
                  items: [
                    const DropdownMenuItem(value: 0, child: Text('立即运行')),
                    for (final delay in [1, 5, 15])
                      DropdownMenuItem(
                        value: delay,
                        child: Text('$delay 分钟后运行'),
                      ),
                  ],
                ),
                if (kind == 'answer') ...[
                  TextField(
                    controller: input,
                    maxLines: 4,
                    maxLength: 12000,
                    decoration: const InputDecoration(
                      labelText: '题目（留空时截取 PPT）',
                    ),
                  ),
                  const Text('中继会把所选题目或 PPT 截图发送给阿里云百炼，调用可能计费。'),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('加入后台队列'),
            ),
          ],
        ),
      ),
    );
    if (accepted != true || !context.mounted) return;
    await guarded(context, () async {
      await submitRelayJob(
        app,
        course,
        ppt,
        kind,
        question: kind == 'answer' ? input.text : null,
        at: minutes == 0
            ? null
            : DateTime.now().add(Duration(minutes: minutes)),
      );
      if (context.mounted) toast(context, '任务已加入 Linux 中继队列');
    });
  } finally {
    input.dispose();
  }
}

Future<void> showRelayJobs(BuildContext context, AppController app) =>
    showDialog<void>(context: context, builder: (_) => _RelayJobList(app));

class _RelayJobList extends StatefulWidget {
  final AppController app;
  const _RelayJobList(this.app);
  @override
  State<_RelayJobList> createState() => _RelayJobListState();
}

class _RelayJobListState extends State<_RelayJobList> {
  Timer? _timer;
  int _tab = 0;
  bool _loading = false;
  bool _loadingAccounts = false;
  String _error = '';
  String _accountError = '';
  List<Map<String, dynamic>> _jobs = [];
  List<Map<String, dynamic>> _accounts = [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadAccounts());
    _timer = Timer.periodic(
      const Duration(seconds: 2),
      (_) {
        if (_tab == 0) {
          unawaited(_load());
        }
      },
    );
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final result = await widget.app.api.relayRequest('/v1/jobs');
      if (mounted) {
        setState(() {
          _error = '';
          _jobs = jsonList(result['list']);
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = '暂时无法读取中继任务。');
    } finally {
      _loading = false;
    }
  }

  Future<void> _loadAccounts() async {
    if (_loadingAccounts) return;
    _loadingAccounts = true;
    try {
      final result = await widget.app.api.relayRequest('/v1/helper/accounts');
      final raw = result['accounts'] ?? result['list'];
      if (mounted) {
        setState(() {
          _accountError = '';
          _accounts = jsonList(raw);
        });
      }
    } catch (_) {
      if (mounted) setState(() => _accountError = '暂时无法读取远程课程助手账号。');
    } finally {
      _loadingAccounts = false;
    }
  }

  Future<void> _deleteAccount(String uid) async {
    await widget.app.api.relayRequest(
      '/v1/helper/accounts/$uid',
      method: 'DELETE',
    );
    await _loadAccounts();
    if (mounted) toast(context, '已移除远程账号 $uid');
  }

  Future<void> _showCreateHangupJobDialog() async {
    var kind = 'auto_scan';
    var platform = 'rainClassroom';
    var autoSign = true;
    var autoSubmit = false;
    final courseCtrl = TextEditingController(
      text: widget.app.courses.isNotEmpty ? widget.app.courses.first.id : '',
    );
    final lessonCtrl = TextEditingController();
    final intervalCtrl = TextEditingController(text: '15');
    final delayCtrl = TextEditingController(text: '15');

    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            title: const Text('新建中继挂机任务'),
            scrollable: true,
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: kind,
                    decoration: const InputDecoration(labelText: '任务类型'),
                    items: const [
                      DropdownMenuItem(
                        value: 'auto_scan',
                        child: Text('定时扫 PPT 自动签到 (auto_scan)'),
                      ),
                      DropdownMenuItem(
                        value: 'auto_answer',
                        child: Text('挂机 AI 自动答题 (auto_answer)'),
                      ),
                    ],
                    onChanged: (v) => setState(() => kind = v ?? 'auto_scan'),
                  ),
                  const SizedBox(height: 12),
                  if (kind == 'auto_scan') ...[
                    TextField(
                      controller: courseCtrl,
                      decoration: const InputDecoration(
                        labelText: '直播课程 ID（可选）',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: intervalCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '扫描间隔（秒）',
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('识别后自动提交签到'),
                      value: autoSign,
                      onChanged: (v) => setState(() => autoSign = v),
                    ),
                  ] else ...[
                    DropdownButtonFormField<String>(
                      initialValue: platform,
                      decoration: const InputDecoration(labelText: '课程平台'),
                      items: const [
                        DropdownMenuItem(
                          value: 'rainClassroom',
                          child: Text('雨课堂'),
                        ),
                        DropdownMenuItem(
                          value: 'chaoxing',
                          child: Text('学习通'),
                        ),
                      ],
                      onChanged: (v) =>
                          setState(() => platform = v ?? 'rainClassroom'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: lessonCtrl,
                      decoration: InputDecoration(
                        labelText: platform == 'rainClassroom'
                            ? '课堂 Lesson ID'
                            : '课程 Course ID',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: delayCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '答题提交延时（秒）',
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('自动提交答案'),
                      subtitle: const Text('关闭时仅生成草稿，不自动提交。'),
                      value: autoSubmit,
                      onChanged: (v) => setState(() => autoSubmit = v),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('提交任务'),
              ),
            ],
          ),
        ),
      );

      if (confirmed != true || !mounted) return;
      final random = Random.secure();
      final requestId = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final payload = <String, dynamic>{
        'requestId': requestId,
        'kind': kind,
        if (kind == 'auto_scan') ...{
          if (courseCtrl.text.trim().isNotEmpty)
            'courseId': courseCtrl.text.trim(),
          'interval': int.tryParse(intervalCtrl.text.trim()) ?? 15,
          'autoSign': autoSign,
        } else ...{
          'platform': platform,
          if (lessonCtrl.text.trim().isNotEmpty)
            platform == 'rainClassroom'
                ? 'lessonId'
                : 'courseId': lessonCtrl.text.trim(),
          'delay': int.tryParse(delayCtrl.text.trim()) ?? 15,
          'autoSubmit': autoSubmit,
          'confirmBilling': true,
        },
      };
      await widget.app.api.relayRequest(
        '/v1/jobs',
        method: 'POST',
        data: payload,
      );
      await _load();
      if (mounted) toast(context, '挂机任务已提交至中继队列');
    } finally {
      courseCtrl.dispose();
      lessonCtrl.dispose();
      intervalCtrl.dispose();
      delayCtrl.dispose();
    }
  }

  Future<void> _showRemoteQrLoginDialog() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _RemoteHelperQrLoginDialog(
        app: widget.app,
        onLoggedIn: () => unawaited(_loadAccounts()),
      ),
    );
  }

  Future<void> _download(String jobId, String name) async {
    final temporary = await Directory.systemTemp.createTemp(
      'hfut-relay-artifact-',
    );
    final file = p.join(temporary.path, name);
    try {
      await widget.app.api.downloadRelayArtifact(jobId, name, file);
      if (name == 'ppt.png') {
        if (mounted) {
          final image = await File(file).readAsBytes();
          if (mounted) {
            await showDialog<void>(
              context: context,
              builder: (_) => AlertDialog(
                title: const Text('PPT 二维码'),
                content: Image.memory(image, fit: BoxFit.contain),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            );
          }
        }
      } else if (AppPlatform.mobile) {
        await FileActions.export(file);
      } else {
        final directory = Directory(
          p.join(widget.app.settings.downloadDirectory, '中继任务', jobId),
        );
        await directory.create(recursive: true);
        final output = p.join(directory.path, name);
        await File(file).copy(output);
        if (mounted) toast(context, '已保存到 $output');
      }
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Row(
      children: [
        const Text('中继控制面板'),
        const Spacer(),
        SegmentedButton<int>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment<int>(value: 0, label: Text('后台任务')),
            ButtonSegment<int>(value: 1, label: Text('远程账号')),
            ButtonSegment<int>(value: 2, label: Text('消息推送')),
          ],
          selected: {_tab},
          onSelectionChanged: (s) {
            if (s.isNotEmpty) {
              setState(() => _tab = s.first);
              if (s.first == 1) {
                unawaited(_loadAccounts());
              } else if (s.first == 0) {
                unawaited(_load());
              }
            }
          },
        ),
      ],
    ),
    content: SizedBox(
      width: 580,
      height: 440,
      child: switch (_tab) {
        0 => _buildJobsTab(),
        1 => _buildAccountsTab(),
        _ => SingleChildScrollView(
          child: RelayPushSection(
            service: widget.app.relayPush,
            connectedToRelay:
                widget.app.settings.usingRelay && widget.app.connected,
            phoneLayout: phoneLayout(context),
          ),
        ),
      },
    ),
    actions: [
      if (_tab == 0)
        FilledButton.tonalIcon(
          onPressed: () => guarded(context, _showCreateHangupJobDialog),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('新建挂机任务'),
        )
      else if (_tab == 1)
        FilledButton.tonalIcon(
          onPressed: () => guarded(context, _showRemoteQrLoginDialog),
          icon: const Icon(Icons.qr_code_2_outlined, size: 18),
          label: const Text('扫码登录中继账号'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  );

  Widget _buildJobsTab() {
    if (_error.isNotEmpty) return Text(_error);
    if (_jobs.isEmpty) return const Text('还没有后台任务。');
    return ListView.builder(
      itemCount: _jobs.length,
      itemBuilder: (context, index) {
        final job = _jobs[index], result = jsonMap(_jobs[index]['result']);
        final id = job['id'] as String;
        final kind = switch (job['kind']) {
          'video' => '视频下载',
          'audio' => '音频下载',
          'transcript' => '课堂转写',
          'scan' => 'PPT 二维码',
          'auto_scan' => '自动扫 PPT 签到',
          'auto_answer' => '挂机 AI 答题',
          _ => '课堂答题草稿',
        };
        final state = switch (job['state']) {
          'queued' => '等待运行',
          'running' => '运行中',
          'succeeded' => '已完成',
          'interrupted' => '已中断',
          'cancelled' => '已取消',
          _ => '失败',
        };
        final files = result['files'];
        return ExpansionTile(
          key: ValueKey(id),
          title: Text('$kind · $state'),
          subtitle: job['notBefore'] is String
              ? Text(
                  toCampus(
                    DateTime.parse(job['notBefore'] as String),
                  ).toString().substring(0, 16),
                )
              : null,
          children: [
            if (job['error'] is String) Text(job['error'] as String),
            if (result['draft'] is String)
              SelectableText(result['draft'] as String),
            if (files is List)
              for (final name in files.whereType<String>())
                TextButton(
                  onPressed: () => guarded(context, () => _download(id, name)),
                  child: Text(name == 'ppt.png' ? '查看最新二维码' : name),
                ),
            if (job['state'] == 'queued' || job['state'] == 'running')
              TextButton(
                onPressed: () => guarded(context, () async {
                  await widget.app.api.relayRequest(
                    '/v1/jobs/$id',
                    method: 'DELETE',
                  );
                  await _load();
                }),
                child: const Text('取消任务'),
              ),
          ],
        );
      },
    );
  }

  Widget _buildAccountsTab() {
    if (_accountError.isNotEmpty) return Text(_accountError);
    if (_accounts.isEmpty) {
      return const Center(child: Text('中继端暂无课程助手账号，请点击下方「扫码登录中继账号」。'));
    }
    return ListView.separated(
      itemCount: _accounts.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final acc = _accounts[index];
        final uid = '${acc['uid'] ?? ''}';
        final name = '${acc['name'] ?? uid}';
        final platform = '${acc['platform'] ?? ''}';
        final server = '${acc['server'] ?? ''}';
        final platformLabel = platform == 'chaoxing'
            ? '学习通'
            : server.isNotEmpty
            ? '雨课堂 ($server)'
            : '雨课堂';
        return ListTile(
          title: Text(name),
          subtitle: Text('$platformLabel · UID: $uid'),
          trailing: IconButton(
            tooltip: '删除中继账号',
            icon: const Icon(Icons.delete_outline, size: 18),
            onPressed: uid.isEmpty
                ? null
                : () => guarded(context, () => _deleteAccount(uid)),
          ),
        );
      },
    );
  }
}

class _RemoteHelperQrLoginDialog extends StatefulWidget {
  final AppController app;
  final VoidCallback onLoggedIn;
  const _RemoteHelperQrLoginDialog({
    required this.app,
    required this.onLoggedIn,
  });

  @override
  State<_RemoteHelperQrLoginDialog> createState() =>
      _RemoteHelperQrLoginDialogState();
}

class _RemoteHelperQrLoginDialogState
    extends State<_RemoteHelperQrLoginDialog> {
  String _platform = 'rainClassroom';
  String _server = 'yuketang';
  String? _sessionId;
  Uint8List? _qrImage;
  String _status = '请选择平台并生成二维码';
  bool _busy = false;
  Timer? _pollTimer;

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _startQrLogin() async {
    _pollTimer?.cancel();
    setState(() {
      _busy = true;
      _qrImage = null;
      _status = '正在向中继请求登录二维码…';
    });
    try {
      final result = await widget.app.api.relayRequest(
        '/v1/helper/qr-login/start',
        method: 'POST',
        data: {
          'platform': _platform,
          if (_platform == 'rainClassroom') 'server': _server,
        },
      );
      if (!mounted) return;
      final id = result['id'] as String?;
      final qrUrl = result['qrUrl'] as String?;
      final qrBase64 = result['qrBase64'] as String?;
      Uint8List? imageBytes;
      if (qrBase64 != null && qrBase64.isNotEmpty) {
        imageBytes = base64Decode(qrBase64);
      } else if (qrUrl != null && qrUrl.isNotEmpty) {
        imageBytes = encodeQrPreview(qrUrl);
      }
      if (id == null || id.isEmpty || imageBytes == null) {
        throw StateError('中继未返回有效的登录二维码。');
      }
      setState(() {
        _sessionId = id;
        _qrImage = imageBytes;
        _status = '请使用对应 App 扫码确认登录…';
      });
      _pollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_poll()),
      );
    } catch (e) {
      if (mounted) setState(() => _status = '获取二维码失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _poll() async {
    final id = _sessionId;
    if (id == null || !mounted) return;
    try {
      final result = await widget.app.api.relayRequest(
        '/v1/helper/qr-login/$id',
      );
      if (!mounted) return;
      final state = '${result['status'] ?? result['state'] ?? ''}';
      if (state == 'success' ||
          state == 'loggedIn' ||
          state == 'authenticated' ||
          result['account'] != null) {
        _pollTimer?.cancel();
        widget.onLoggedIn();
        Navigator.pop(context);
        toast(context, '中继端课程助手账号登录成功');
      } else if (state == 'expired' || state == 'failed') {
        _pollTimer?.cancel();
        setState(() => _status = '二维码已过期或登录失败，请重新生成。');
      }
    } catch (_) {
      // 轮询偶发超时不中断等待
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('扫码登录中继端课程助手'),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _platform,
              decoration: const InputDecoration(labelText: '平台'),
              items: const [
                DropdownMenuItem(value: 'rainClassroom', child: Text('雨课堂')),
                DropdownMenuItem(value: 'chaoxing', child: Text('学习通')),
              ],
              onChanged: (v) => setState(() => _platform = v ?? 'rainClassroom'),
            ),
            if (_platform == 'rainClassroom') ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _server,
                decoration: const InputDecoration(labelText: '雨课堂服务器'),
                items: const [
                  DropdownMenuItem(value: 'yuketang', child: Text('标准雨课堂')),
                  DropdownMenuItem(value: 'pro', child: Text('荷塘雨课堂 (Pro)')),
                  DropdownMenuItem(value: 'changjiang', child: Text('长江雨课堂')),
                  DropdownMenuItem(value: 'huanghe', child: Text('黄河雨课堂')),
                ],
                onChanged: (v) => setState(() => _server = v ?? 'yuketang'),
              ),
            ],
            const SizedBox(height: 14),
            if (_qrImage != null)
              Center(
                child: Image.memory(
                  _qrImage!,
                  width: 200,
                  height: 200,
                  filterQuality: FilterQuality.none,
                ),
              ),
            const SizedBox(height: 10),
            Text(_status, textAlign: TextAlign.center),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: _busy ? null : _startQrLogin,
          child: Text(_qrImage == null ? '生成二维码' : '重新生成'),
        ),
      ],
    );
  }
}
