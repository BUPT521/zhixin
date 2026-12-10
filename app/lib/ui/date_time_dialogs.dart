import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoButton, CupertinoDatePicker, CupertinoDatePickerMode;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import 'haptics.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_calendar.dart';
import 'zhixin_dialog.dart';
import 'zhixin_sheet.dart';

/// 选择日期；范围与返回值都按天对齐，初始日期落进范围里再打开。
///
/// iOS 端使用底部毛玻璃面板承载原生滚轮选择器（[CupertinoDatePicker]），
/// Android 与桌面端使用统一外观的紧凑日历对话框（[ZhixinDatePickerDialog]）。
Future<DateTime?> showZhixinDatePicker({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
}) async {
  final first = DateUtils.dateOnly(firstDate);
  final last = DateUtils.dateOnly(lastDate);
  final initial = DateUtils.dateOnly(initialDate);
  final selected = initial.isBefore(first)
      ? first
      : (initial.isAfter(last) ? last : initial);
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    return _showCupertinoDateSheet(
      context: context,
      initialDate: selected,
      firstDate: first,
      lastDate: last,
    );
  }
  final today = AppScope.maybeOf(context)?.timePolicy.now ?? DateTime.now();
  final picked = await showZhixinDialog<DateTime>(
    context: context,
    builder: (_) => ZhixinDatePickerDialog(
      initialDate: selected,
      firstDate: first,
      lastDate: last,
      today: today,
    ),
  );
  return picked == null ? null : DateUtils.dateOnly(picked);
}

/// 选择时间；界面固定 24 小时制，与页面里的时刻写法一致。
///
/// 同一处连续选两次时间时用 [helpText] 说明这次选的是哪一个，例如容量面板的
/// “开始时间”与“结束时间”；不传时仍是“选择时间”。
/// iOS 端使用底部毛玻璃面板承载 24 小时制滚轮选择器。
Future<TimeOfDay?> showZhixinTimePicker({
  required BuildContext context,
  required TimeOfDay initialTime,
  String helpText = '选择时间',
}) {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    return _showCupertinoTimeSheet(
      context: context,
      initialTime: initialTime,
      helpText: helpText,
    );
  }
  return showTimePicker(
    context: context,
    initialTime: initialTime,
    helpText: helpText,
    cancelText: '取消',
    confirmText: '确定',
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
      child: child!,
    ),
  );
}

Future<DateTime?> _showCupertinoDateSheet({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
}) {
  var current = initialDate;
  return showZhixinSheet<DateTime>(
    context: context,
    builder: (sheetContext) => _CupertinoPickerSheetBody(
      title: '选择日期',
      onCancel: () => Navigator.of(sheetContext).pop(),
      onConfirm: () =>
          Navigator.of(sheetContext).pop(DateUtils.dateOnly(current)),
      picker: CupertinoDatePicker(
        mode: CupertinoDatePickerMode.date,
        initialDateTime: initialDate,
        minimumDate: firstDate,
        maximumDate: lastDate,
        onDateTimeChanged: (value) {
          final dateOnly = DateUtils.dateOnly(value);
          if (dateOnly != current) {
            current = dateOnly;
            ZhixinHaptics.selection();
          }
        },
      ),
    ),
  );
}

Future<TimeOfDay?> _showCupertinoTimeSheet({
  required BuildContext context,
  required TimeOfDay initialTime,
  required String helpText,
}) {
  var current = initialTime;
  return showZhixinSheet<TimeOfDay>(
    context: context,
    builder: (sheetContext) => _CupertinoPickerSheetBody(
      title: helpText,
      onCancel: () => Navigator.of(sheetContext).pop(),
      onConfirm: () => Navigator.of(sheetContext).pop(current),
      picker: CupertinoDatePicker(
        mode: CupertinoDatePickerMode.time,
        use24hFormat: true,
        initialDateTime: DateTime(
          2000,
          1,
          1,
          initialTime.hour,
          initialTime.minute,
        ),
        onDateTimeChanged: (value) {
          final next = TimeOfDay(hour: value.hour, minute: value.minute);
          if (next != current) {
            current = next;
            ZhixinHaptics.selection();
          }
        },
      ),
    ),
  );
}

class _CupertinoPickerSheetBody extends StatelessWidget {
  const _CupertinoPickerSheetBody({
    required this.title,
    required this.onCancel,
    required this.onConfirm,
    required this.picker,
  });

  final String title;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;
  final Widget picker;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: theme.space.sm),
          child: Row(
            children: [
              CupertinoButton(
                onPressed: onCancel,
                padding: EdgeInsets.symmetric(horizontal: theme.space.md),
                minimumSize: const Size(56, ZhixinSpace.controlHeight),
                child: Text(
                  '取消',
                  style: theme.text.bodyLarge.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    style: theme.text.titleMedium,
                  ),
                ),
              ),
              CupertinoButton(
                onPressed: onConfirm,
                padding: EdgeInsets.symmetric(horizontal: theme.space.md),
                minimumSize: const Size(56, ZhixinSpace.controlHeight),
                child: Text(
                  '确定',
                  style: theme.text.bodyLarge.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colors.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
        // 标题行与滚轮之间的分隔线：同卡片内的一像素描边线，不再手写 Divider。
        const CardDivider(gap: 0),
        SizedBox(height: 216, child: picker),
      ],
    );
  }
}
