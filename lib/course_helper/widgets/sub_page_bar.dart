import 'package:flutter/material.dart';

import '../../ui/common.dart';
export '../../models/appearance.dart' show PaletteContext;

/// 课程助手子页面统一扁平 AppBar，与主应用面板风格一致。
PreferredSizeWidget courseHelperSubAppBar(
  BuildContext context, {
  required String title,
  List<Widget>? actions,
  PreferredSizeWidget? bottom,
}) {
  final palette = context.palette;
  return AppBar(
    title: Text(title),
    backgroundColor: palette.panel,
    foregroundColor: palette.ink,
    elevation: 0,
    scrolledUnderElevation: 0,
    surfaceTintColor: Colors.transparent,
    shape: Border(bottom: BorderSide(color: palette.lineColor)),
    actions: actions,
    bottom: bottom,
  );
}

/// 课程助手子页面统一细边框卡片装饰。
BoxDecoration courseHelperCardDecoration(
  BuildContext context, {
  bool highlight = false,
}) {
  final palette = context.palette;
  return BoxDecoration(
    color: palette.panel,
    borderRadius: BorderRadius.circular(6),
    border: Border.all(
      color: highlight ? palette.accent : palette.lineColor,
    ),
  );
}
