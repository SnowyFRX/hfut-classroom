import 'package:flutter/material.dart';
import 'common.dart';

Future<Color?> showAppColorPicker(
  BuildContext context, {
  required String title,
  required Color initial,
}) => showDialog<Color>(
  context: context,
  builder: (_) => _ColorDialog(title: title, initial: initial),
);

class _ColorDialog extends StatefulWidget {
  final String title;
  final Color initial;
  const _ColorDialog({required this.title, required this.initial});
  @override
  State<_ColorDialog> createState() => _ColorDialogState();
}

class _ColorDialogState extends State<_ColorDialog> {
  late Color color = widget.initial;
  late final input = TextEditingController(text: _hex(color));
  String? error;
  static String _hex(Color color) =>
      '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
  Color? _parse(String value) {
    final text = value.trim().replaceFirst('#', '');
    return RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(text)
        ? Color(0xff000000 | int.parse(text, radix: 16))
        : null;
  }

  void _choose(Color next) => setState(() {
    color = next;
    input.text = _hex(next);
    error = null;
  });
  void _apply() {
    final next = _parse(input.text);
    if (next == null) {
      setState(() => error = '请输入六位颜色代码，例如 #3B82F6');
      return;
    }
    Navigator.pop(context, next);
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rgb = color.toARGB32();
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 390,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: 64,
              width: double.infinity,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: context.palette.lineColor),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('color-hex'),
              controller: input,
              decoration: InputDecoration(
                labelText: '颜色代码',
                hintText: '#3B82F6',
                errorText: error,
              ),
              onSubmitted: (_) => _apply(),
              onChanged: (value) {
                final parsed = _parse(value);
                if (parsed != null) {
                  setState(() {
                    color = parsed;
                    error = null;
                  });
                }
              },
            ),
            const SizedBox(height: 12),
            for (final channel in [('红', 16), ('绿', 8), ('蓝', 0)])
              Row(
                children: [
                  Text(channel.$1),
                  Expanded(
                    child: Slider(
                      value: ((rgb >> channel.$2) & 255).toDouble(),
                      min: 0,
                      max: 255,
                      label: '${(rgb >> channel.$2) & 255}',
                      onChanged: (value) => _choose(
                        Color(
                          (rgb & ~(255 << channel.$2)) |
                              (value.round() << channel.$2),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 28,
                    child: Text(
                      '${(rgb >> channel.$2) & 255}',
                      textAlign: TextAlign.right,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _apply, child: const Text('应用颜色')),
      ],
    );
  }
}
