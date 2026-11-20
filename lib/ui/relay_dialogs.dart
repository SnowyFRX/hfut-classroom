import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../app_controller.dart';
import '../models/course.dart';
import '../services/file_actions.dart';
import '../services/platform_support.dart';
import '../services/qr_decode.dart';
import 'common.dart';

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
  late final _origin = widget.app.settings.relayBase;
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
      if (mounted) _error = '无法生成中继二维码，请核对 HTTPS 地址后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _claim() async {
    if (_busy || !mounted) return;
    if (_until?.isBefore(DateTime.now()) == true ||
        widget.app.settings.relayBase != _origin) {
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
    title: const Text('扫码连接 Linux 中继'),
    scrollable: true,
    content: SizedBox(
      width: 420,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_origin),
          if (_image case final image?) ...[
            Image.memory(image, height: 220, filterQuality: FilterQuality.none),
            Text('配对编号 ${_id.substring(0, 6)}。扫码后核对编号并输入中继管理密钥。'),
            TextButton(
              onPressed: () => Clipboard.setData(ClipboardData(text: _url)),
              child: const Text('复制配对链接'),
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
  bool _loading = false;
  String _error = '';
  List<Map<String, dynamic>> _jobs = [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _timer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_load()),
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
    title: const Text('中继后台任务'),
    content: SizedBox(
      width: 520,
      height: 420,
      child: _error.isNotEmpty
          ? Text(_error)
          : _jobs.isEmpty
          ? const Text('还没有后台任务。')
          : ListView.builder(
              itemCount: _jobs.length,
              itemBuilder: (context, index) {
                final job = _jobs[index],
                    result = jsonMap(_jobs[index]['result']);
                final id = job['id'] as String;
                final kind = switch (job['kind']) {
                  'video' => '视频下载',
                  'audio' => '音频下载',
                  'transcript' => '课堂转写',
                  'scan' => 'PPT 二维码',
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
                          DateTime.parse(
                            job['notBefore'] as String,
                          ).toLocal().toString().substring(0, 16),
                        )
                      : null,
                  children: [
                    if (job['error'] is String) Text(job['error'] as String),
                    if (result['draft'] is String)
                      SelectableText(result['draft'] as String),
                    if (files is List)
                      for (final name in files.whereType<String>())
                        TextButton(
                          onPressed: () =>
                              guarded(context, () => _download(id, name)),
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
            ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  );
}
