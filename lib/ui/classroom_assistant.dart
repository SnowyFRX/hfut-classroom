import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_controller.dart';
import '../services/classroom_answer.dart';
import '../services/qr_notifier.dart';
import 'live_schedule_dialog.dart';
import 'common.dart';

class ClassroomAssistantMenu extends StatelessWidget {
  final AppController app;
  const ClassroomAssistantMenu({super.key, required this.app});

  @override
  Widget build(BuildContext context) {
    final hasPpt = app.playback.tiles.any(
      (tile) => tile.source.live && tile.source.isPpt,
    );
    return PopupMenuButton<String>(
      tooltip: '课堂助手',
      icon: const Icon(Icons.school_outlined),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'scan',
          enabled: hasPpt || app.pptScanner.background,
          child: const Text('直播 PPT 扫码'),
        ),
        const PopupMenuItem(value: 'answer', child: Text('课堂答题')),
        const PopupMenuItem(value: 'schedule', child: Text('定时播放列表')),
      ],
      onSelected: (action) {
        if (action == 'schedule') {
          showLiveSchedule(context, app);
          return;
        }
        showDialog<void>(
          context: context,
          builder: (_) => action == 'scan'
              ? _LiveCodeDialog(app: app)
              : _AnswerDialog(app: app),
        );
      },
    );
  }
}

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
  String _answer = '';
  String _error = '';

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
    final png = _png;
    return AlertDialog(
      title: const Text('课堂答题'),
      scrollable: true,
      content: SizedBox(
        width: 540,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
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
                  onPressed: busy || _capturing ? null : _capture,
                  icon: const Icon(Icons.screenshot_monitor_outlined),
                  label: Text(_capturing ? '正在截取…' : '截取当前 PPT'),
                ),
                if (png != null)
                  TextButton(
                    onPressed: busy || _capturing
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
          onPressed: busy || _capturing ? null : _generate,
          child: const Text('生成建议答案'),
        ),
      ],
    );
  }
}
