import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_controller.dart';
import '../services/classroom_answer.dart';
import '../services/qr_notifier.dart';
import 'live_schedule_dialog.dart';
import 'common.dart';

class ClassroomAssistantMenu extends StatelessWidget {
  final AppController app;
  final bool labeled;
  const ClassroomAssistantMenu({
    super.key,
    required this.app,
    this.labeled = false,
  });

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: '课堂助手',
      icon: labeled ? null : const Icon(Icons.school_outlined, size: 21),
      child: labeled
          ? const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.school_outlined, size: 18),
                  SizedBox(width: 6),
                  Text('课堂助手'),
                  Icon(Icons.arrow_drop_down, size: 18),
                ],
              ),
            )
          : null,
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'scan', child: Text('直播 PPT 扫码')),
        const PopupMenuItem(value: 'answer', child: Text('课堂答题')),
        const PopupMenuItem(value: 'schedule', child: Text('定时播放列表')),
        if (app.page == 1 && app.playback.tiles.isNotEmpty)
          const PopupMenuItem(value: 'feishu', child: Text('检测并通知飞书')),
      ],
      onSelected: (action) {
        switch (action) {
          case 'schedule':
            showLiveSchedule(context, app);
          case 'scan':
            showLivePptScanner(context, app);
          case 'answer':
            showDialog<void>(
              context: context,
              builder: (_) => _AnswerDialog(app: app),
            );
          case 'feishu':
            guarded(context, () => app.qr.detect(force: true));
        }
      },
    );
  }
}

Future<void> showLivePptScanner(BuildContext context, AppController app) =>
    showDialog<void>(
      context: context,
      builder: (_) => _LiveCodeDialog(app: app),
    );

class _LiveCodeDialog extends StatefulWidget {
  final AppController app;
  const _LiveCodeDialog({required this.app});

  @override
  State<_LiveCodeDialog> createState() => _LiveCodeDialogState();
}

class _LiveCodeDialogState extends State<_LiveCodeDialog> {
  PptScanner get scanner => widget.app.pptScanner;

  @override
  void initState() {
    super.initState();
    scanner.setVisible(true);
  }

  @override
  void dispose() {
    scanner.setVisible(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scanner,
    builder: (context, _) => _dialog(context),
  );

  Widget _dialog(BuildContext context) {
    final code = scanner.code;
    return AlertDialog(
      title: const Text('直播 PPT 扫码'),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: scanner.background,
              onChanged: widget.app.setBackgroundScan,
              title: const Text('后台识别'),
              subtitle: const Text('关闭此窗口后继续识别当前直播的 PPT 画面'),
            ),
            if (!widget.app.playback.tiles.any(
              (tile) => tile.source.live && tile.source.isPpt,
            ))
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text('在课程详情点「播放 PPT 并扫码」，或在播放工作台打开直播的 PPT 通道。'),
              ),
            Text(code == null ? scanner.status : '用雨课堂或学习通官方客户端扫描当前二维码。'),
            if (code != null) ...[
              const SizedBox(height: 12),
              Image.memory(
                code.preview,
                height: 210,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.none,
              ),
              const SizedBox(height: 12),
              SelectableText(code.text, maxLines: 3),
            ],
          ],
        ),
      ),
      actions: [
        if (code != null)
          TextButton.icon(
            onPressed: () => Clipboard.setData(ClipboardData(text: code.text)),
            icon: const Icon(Icons.copy_outlined),
            label: const Text('复制二维码内容'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _AnswerDialog extends StatefulWidget {
  final AppController app;
  const _AnswerDialog({required this.app});

  @override
  State<_AnswerDialog> createState() => _AnswerDialogState();
}

class _AnswerDialogState extends State<_AnswerDialog> {
  final _input = TextEditingController();
  final _agent = ClassroomAnswer();
  CancelToken? _request;
  Uint8List? _png;
  bool _capturing = false;
  bool _importing = false;
  List<String> _questions = const [];
  int _selectedQuestion = 0;
  String _answer = '';
  String _error = '';

  Future<void> _importQuestions() async {
    setState(() {
      _importing = true;
      _error = '';
    });
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        dialogTitle: '导入课程助手题目',
      );
      if (picked == null || !mounted) return;
      final path = picked.files.single.path;
      if (path == null) throw StateError('无法读取所选文件。');
      final file = File(path);
      if (await file.length() > 2 * 1024 * 1024) {
        throw StateError('题目文件须小于 2 MB。');
      }
      final questions = courseHelperQuestions(await file.readAsString());
      if (questions.isEmpty) throw StateError('文件中没有找到可识别的文字题目。');
      if (!mounted) return;
      setState(() {
        _questions = questions;
        _selectQuestion(0);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = switch (error) {
          StateError() => error.message,
          FormatException() => '文件不是有效的 JSON。',
          _ => '无法导入题目文件。',
        };
      });
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _selectQuestion(int index) {
    _selectedQuestion = index;
    _input.text = _questions[index];
    _png = null;
    _answer = '';
    _error = '';
  }

  Future<void> _capture() async {
    setState(() {
      _capturing = true;
      _error = '';
    });
    final bytes = await captureLivePpt(widget.app.playback);
    if (!mounted) return;
    setState(() {
      _capturing = false;
      if (bytes == null) {
        _error = '没有可用的 PPT 帧。请先播放直播的 PPT 通道。';
      } else {
        _png = bytes;
      }
    });
  }

  Future<void> _generate() async {
    final token = CancelToken();
    setState(() {
      _request = token;
      _error = '';
      _answer = '';
    });
    try {
      final key = await widget.app.storage.secret('dashscope_key');
      if (!mounted || token.isCancelled) return;
      final answer = await _agent.generate(
        apiKey: key,
        input: _input.text,
        png: _png,
        cancelToken: token,
      );
      if (mounted && !token.isCancelled) setState(() => _answer = answer);
    } catch (error) {
      if (mounted && !token.isCancelled) {
        setState(
          () => _error = error is StateError ? error.message : '无法读取答题配置。',
        );
      }
    } finally {
      if (mounted) setState(() => _request = null);
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    _agent.close();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final busy = _request != null;
    final preparing = _capturing || _importing;
    final png = _png;
    return AlertDialog(
      title: const Text('课堂答题'),
      scrollable: true,
      content: SizedBox(
        width: 540,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_questions.length > 1)
              DropdownButton<int>(
                isExpanded: true,
                value: _selectedQuestion,
                onChanged: busy || preparing
                    ? null
                    : (index) {
                        if (index != null) {
                          setState(() => _selectQuestion(index));
                        }
                      },
                items: [
                  for (final (index, question) in _questions.indexed)
                    DropdownMenuItem(
                      value: index,
                      child: Text(
                        '${index + 1}. ${question.replaceAll('\n', ' ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            TextField(
              controller: _input,
              enabled: !busy,
              minLines: 3,
              maxLines: 6,
              maxLength: 12000,
              decoration: const InputDecoration(
                labelText: '题目与选项',
                hintText: '粘贴题目文字或课程助手题目 JSON',
                counterText: '',
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: busy || preparing ? null : _importQuestions,
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(_importing ? '正在导入…' : '导入课程助手题目'),
                ),
                OutlinedButton.icon(
                  onPressed: busy || preparing ? null : _capture,
                  icon: const Icon(Icons.screenshot_monitor_outlined),
                  label: Text(_capturing ? '正在截取…' : '截取当前 PPT'),
                ),
                if (png != null)
                  TextButton(
                    onPressed: busy || preparing
                        ? null
                        : () => setState(() => _png = null),
                    child: const Text('移除截图'),
                  ),
              ],
            ),
            if (png != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Image.memory(png, height: 128, fit: BoxFit.contain),
              ),
            const SizedBox(height: 8),
            const Text('生成时会把题目及所选截图发送给阿里云百炼，调用可能计费。'),
            if (busy) const LinearProgressIndicator(),
            if (_error.isNotEmpty)
              Text(_error, style: TextStyle(color: context.palette.errorColor)),
            if (_answer.isNotEmpty) ...[
              const Divider(height: 24),
              const Text('建议答案', style: TextStyle(fontWeight: FontWeight.w600)),
              SelectableText(_answer),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: _answer)),
                  icon: const Icon(Icons.copy_outlined),
                  label: const Text('复制答案'),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy
              ? () => _request?.cancel()
              : () => Navigator.pop(context),
          child: Text(busy ? '取消生成' : '关闭'),
        ),
        FilledButton(
          onPressed: busy || preparing ? null : _generate,
          child: const Text('生成建议答案'),
        ),
      ],
    );
  }
}
