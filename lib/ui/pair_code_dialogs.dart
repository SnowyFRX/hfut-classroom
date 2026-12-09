import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_controller.dart';
import '../pairing/pair_code.dart';
import '../services/quick_connect.dart';
import 'common.dart';
import 'relay_dialogs.dart';

/// 输入配对码连接（新设备）
Future<bool> showEnterPairCode(BuildContext context, AppController app) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _EnterPairCodeDialog(app),
  );
  return ok == true;
}

/// 生成配对码邀请其他设备
Future<void> showCreatePairCode(BuildContext context, AppController app) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CreatePairCodeDialog(app),
    );

/// 连接诊断
Future<void> showConnectionDiagnostics(
  BuildContext context,
  AppController app,
) =>
    showDialog<void>(context: context, builder: (_) => _DiagnosticsDialog(app));

class _EnterPairCodeDialog extends StatefulWidget {
  final AppController app;
  const _EnterPairCodeDialog(this.app);
  @override
  State<_EnterPairCodeDialog> createState() => _EnterPairCodeDialogState();
}

class _EnterPairCodeDialogState extends State<_EnterPairCodeDialog> {
  final _code = TextEditingController();
  final _focus = FocusNode();
  final _steps = <QuickStep, (QuickStepState, String)>{};
  bool _busy = false;
  bool _done = false;
  String _error = '';
  bool _suggestDiagnostics = false;

  @override
  void dispose() {
    _code.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _valid => PairCode.tryParse(_code.text) != null;

  Future<void> _connect() async {
    if (_busy || !_valid) return;
    setState(() {
      _busy = true;
      _error = '';
      _suggestDiagnostics = false;
      _steps
        ..clear()
        ..addEntries(
          QuickStep.values.map(
            (s) => MapEntry(s, (QuickStepState.pending, '')),
          ),
        );
    });
    try {
      await widget.app.pairWithCode(
        _code.text,
        onProgress: (step, state, detail) {
          if (mounted) setState(() => _steps[step] = (state, detail));
        },
      );
      if (!mounted) return;
      setState(() => _done = true);
    } on QuickConnectException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _suggestDiagnostics = e.suggestDiagnostics;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _suggestDiagnostics = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return AlertDialog(
      title: const Text('输入配对码'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '在已连接的设备上打开「设置 → 连接学校平台 → 生成配对码」，或在主机电脑上点「生成配对码」，然后把 8 位码填到这里。',
              style: TextStyle(fontSize: 13, color: p.mutedText, height: 1.5),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _code,
              focusNode: _focus,
              autofocus: true,
              enabled: !_busy && !_done,
              textAlign: TextAlign.center,
              textCapitalization: TextCapitalization.characters,
              style: const TextStyle(
                fontSize: 26,
                letterSpacing: 4,
                fontFamily: 'monospace',
                fontWeight: FontWeight.w600,
              ),
              inputFormatters: [_PairCodeFormatter()],
              decoration: const InputDecoration(
                hintText: 'XXXX-XXXX',
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _connect(),
            ),
            if (_steps.isNotEmpty) ...[
              const SizedBox(height: 16),
              for (final step in QuickStep.values)
                _StepRow(
                  label: step.label,
                  state: _steps[step]?.$1 ?? QuickStepState.pending,
                  detail: _steps[step]?.$2 ?? '',
                ),
            ],
            if (_error.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(_error, style: TextStyle(color: p.errorColor, fontSize: 13)),
            ],
            if (_done) ...[
              const SizedBox(height: 12),
              Text(
                '连接完成，以后打开应用会自动连接。',
                style: TextStyle(
                  color: p.successColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (!_done && !_busy && widget.app.settings.usingRelay)
          TextButton(
            onPressed: () {
              final navigator = Navigator.of(context);
              navigator.pop(false);
              showRelayPair(navigator.context, widget.app);
            },
            child: const Text('用管理密钥配对'),
          ),
        if (_suggestDiagnostics)
          TextButton(
            onPressed: () => showConnectionDiagnostics(context, widget.app),
            child: const Text('连接诊断'),
          ),
        if (!_done)
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
        if (_done)
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('完成'),
          )
        else
          FilledButton(
            onPressed: _busy || !_valid ? null : _connect,
            child: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(_error.isEmpty ? '连接' : '重试'),
          ),
      ],
    );
  }
}

/// 自动大写、过滤非法字符并在第 4 位后插入连字符
class _PairCodeFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final raw = newValue.text
        .toUpperCase()
        .replaceAll(RegExp(r'[^0-9A-Z]'), '')
        .replaceAll('O', '0')
        .replaceAll(RegExp('[IL]'), '1')
        .replaceAll('U', '');
    final clipped = raw.length > PairCode.length
        ? raw.substring(0, PairCode.length)
        : raw;
    final text = clipped.length > 4
        ? '${clipped.substring(0, 4)}-${clipped.substring(4)}'
        : clipped;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

class _StepRow extends StatelessWidget {
  final String label;
  final QuickStepState state;
  final String detail;
  const _StepRow({
    required this.label,
    required this.state,
    required this.detail,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final (Widget icon, Color color) = switch (state) {
      QuickStepState.pending => (
        Icon(Icons.radio_button_unchecked, size: 18, color: p.lineColor),
        p.mutedText,
      ),
      QuickStepState.running => (
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        p.ink,
      ),
      QuickStepState.done => (
        Icon(Icons.check_circle, size: 18, color: p.successColor),
        p.ink,
      ),
      QuickStepState.warning => (
        const Icon(Icons.info, size: 18, color: Color(0xffb7791f)),
        p.ink,
      ),
      QuickStepState.failed => (
        Icon(Icons.cancel, size: 18, color: p.errorColor),
        p.errorColor,
      ),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 22, child: Center(child: icon)),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(
              TextSpan(
                text: label,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: color,
                  fontSize: 13,
                ),
                children: [
                  if (detail.isNotEmpty)
                    TextSpan(
                      text: '  $detail',
                      style: TextStyle(
                        fontWeight: FontWeight.normal,
                        color: p.mutedText,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CreatePairCodeDialog extends StatefulWidget {
  final AppController app;
  const _CreatePairCodeDialog(this.app);
  @override
  State<_CreatePairCodeDialog> createState() => _CreatePairCodeDialogState();
}

class _CreatePairCodeDialogState extends State<_CreatePairCodeDialog> {
  PairTicket? _ticket;
  PairTicketStatus? _status;
  String _error = '';
  bool _busy = false;
  Timer? _poll;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    unawaited(_create());
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _tick?.cancel();
    final ticket = _ticket;
    if (ticket != null && _status?.state == PairTicketState.waiting) {
      // 关闭窗口即作废未使用的配对码
      unawaited(widget.app.pairBroker.cancel(ticket).catchError((Object _) {}));
    }
    super.dispose();
  }

  Future<void> _create() async {
    _poll?.cancel();
    final old = _ticket;
    if (old != null && _status?.state == PairTicketState.waiting) {
      unawaited(widget.app.pairBroker.cancel(old).catchError((Object _) {}));
    }
    setState(() {
      _busy = true;
      _error = '';
      _ticket = null;
      _status = null;
    });
    try {
      final ticket = await widget.app.createPairCode();
      if (!mounted) {
        unawaited(
          widget.app.pairBroker.cancel(ticket).catchError((Object _) {}),
        );
        return;
      }
      setState(() {
        _ticket = ticket;
        _status = const PairTicketStatus(PairTicketState.waiting);
      });
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _check() async {
    final ticket = _ticket;
    if (ticket == null) return;
    if (DateTime.now().toUtc().isAfter(ticket.expiresAt)) {
      _poll?.cancel();
      setState(() => _status = const PairTicketStatus(PairTicketState.expired));
      return;
    }
    try {
      final status = await widget.app.pairBroker.status(ticket);
      if (!mounted || ticket != _ticket) return;
      setState(() => _status = status);
      if (status.state != PairTicketState.waiting) _poll?.cancel();
    } catch (_) {
      // 网络抖动时下一轮再查
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ticket = _ticket;
    final state = _status?.state;
    final left = ticket?.expiresAt.difference(DateTime.now().toUtc());
    final leftText = left == null || left.isNegative
        ? ''
        : '${left.inMinutes}:${(left.inSeconds % 60).toString().padLeft(2, '0')}';
    return AlertDialog(
      title: const Text('配对码'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_busy)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            if (_error.isNotEmpty)
              Text(_error, style: TextStyle(color: p.errorColor)),
            if (ticket != null) ...[
              Text(
                '在新设备上打开应用，点「输入配对码」，填入：',
                style: TextStyle(color: p.mutedText, fontSize: 13),
              ),
              const SizedBox(height: 14),
              Center(
                child: SelectableText(
                  ticket.code.display,
                  style: TextStyle(
                    fontSize: 38,
                    letterSpacing: 6,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w700,
                    color: state == PairTicketState.waiting
                        ? p.ink
                        : p.mutedText,
                    decoration: state == PairTicketState.expired
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Center(
                child: switch (state) {
                  PairTicketState.claimed => Text(
                    '已被${_status!.claimedBy.isEmpty ? '新设备' : _status!.claimedBy}使用，配对完成',
                    style: TextStyle(
                      color: p.successColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  PairTicketState.expired => Text(
                    '配对码已过期',
                    style: TextStyle(color: p.errorColor),
                  ),
                  _ => Text(
                    '等待输入 · $leftText 后失效 · 只能使用一次',
                    style: TextStyle(color: p.mutedText, fontSize: 12.5),
                  ),
                },
              ),
              const SizedBox(height: 12),
              Text(
                '配对码相当于一次性钥匙：拿到它的人可以用你的中继查看课程。只发给自己的设备。',
                style: TextStyle(color: p.mutedText, fontSize: 12, height: 1.4),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (ticket != null && state == PairTicketState.waiting)
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: ticket.code.display));
              if (context.mounted) toast(context, '已复制配对码');
            },
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('复制'),
          ),
        if (!_busy && state != PairTicketState.claimed)
          TextButton(onPressed: _create, child: const Text('重新生成')),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(state == PairTicketState.claimed ? '完成' : '关闭'),
        ),
      ],
    );
  }
}

class _DiagnosticsDialog extends StatefulWidget {
  final AppController app;
  const _DiagnosticsDialog(this.app);
  @override
  State<_DiagnosticsDialog> createState() => _DiagnosticsDialogState();
}

class _DiagnosticsDialogState extends State<_DiagnosticsDialog> {
  List<DiagItem> _items = const [];
  bool _running = false;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    if (_running) return;
    setState(() {
      _running = true;
      _items = const [];
    });
    try {
      await widget.app.diagnoseConnection((items) {
        if (mounted) setState(() => _items = items);
      });
    } catch (e) {
      if (mounted) {
        setState(
          () => _items = [
            ..._items,
            DiagItem('诊断中断', level: DiagLevel.error, detail: '$e'),
          ],
        );
      }
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final failed = _items.any((i) => i.level == DiagLevel.error);
    return AlertDialog(
      title: const Text('连接诊断'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in _items) _DiagRow(item),
              if (!_running && _items.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  failed ? '发现问题，按上面的建议处理后可重新检测。' : '没有发现问题。',
                  style: TextStyle(
                    color: failed ? p.errorColor : p.successColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (!_running && widget.app.settings.usingRelay)
          TextButton(
            onPressed: () => guarded(context, () async {
              await widget.app.restartClientP2p();
              await _run();
            }),
            child: const Text('重启隧道'),
          ),
        if (!_running)
          TextButton(
            onPressed: () {
              final navigator = Navigator.of(context);
              navigator.pop();
              showEnterPairCode(navigator.context, widget.app);
            },
            child: const Text('重新配对'),
          ),
        TextButton(
          onPressed: _running ? null : _run,
          child: const Text('重新检测'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _DiagRow extends StatelessWidget {
  final DiagItem item;
  const _DiagRow(this.item);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    const warn = Color(0xffb7791f);
    final Widget icon = switch (item.level) {
      DiagLevel.running => const SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      DiagLevel.ok => Icon(Icons.check_circle, size: 18, color: p.successColor),
      DiagLevel.info => Icon(Icons.info_outline, size: 18, color: p.accent),
      DiagLevel.warning => const Icon(
        Icons.warning_amber,
        size: 18,
        color: warn,
      ),
      DiagLevel.error => Icon(Icons.cancel, size: 18, color: p.errorColor),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 22, child: Center(child: icon)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (item.detail.isNotEmpty)
                  Text(
                    item.detail,
                    style: TextStyle(color: p.mutedText, fontSize: 12.5),
                  ),
                if (item.advice.isNotEmpty)
                  Text(
                    item.advice,
                    style: TextStyle(
                      color: item.level == DiagLevel.error
                          ? p.errorColor
                          : p.ink,
                      fontSize: 12.5,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
