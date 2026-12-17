import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoButton, CupertinoDatePicker, CupertinoDatePickerMode;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import 'haptics.dart';
import 'theme.dart';
import '../shared/workspace_widgets.dart';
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

/// 选一个截止日期：已经过期时先停在原日期上，不能选到过去，最多选到十年后。
///
/// 新建目标与新建事项的截止日期原先各写一遍取今天、定范围与回显的逻辑，
/// 两处只差一个字段状态；范围口径现在只在这里定一次。
Future<DateTime?> showDueDatePicker(
  BuildContext context,
  DateTime? current,
) async {
  final now = AppScope.of(context).timePolicy.now;
  final today = DateTime(now.year, now.month, now.day);
  return showZhixinDatePicker(
    context: context,
    initialDate: current ?? now,
    firstDate: current != null && current.isBefore(today) ? current : today,
    lastDate: DateTime(now.year + 10, now.month, now.day),
  );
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

/// iOS 日期与时间共用的滚轮面板：面板、标题行、取消与确定的返回值只在这里维护。
///
/// [title] 是标题行的文字，[initial] 是打开时的值；[read] 把滚轮交出的时刻换成
/// 这一处实际要交出的值（日期侧因此每次都对齐到当天），[buildPicker] 只负责摆
/// 滚轮，它的回调原样接到这里的状态上。取消返回空，确定交出最后一次读到的值。
Future<T?> _showCupertinoPickerSheet<T>({
  required BuildContext context,
  required String title,
  required T initial,
  required T Function(DateTime) read,
  required Widget Function(T current, ValueChanged<DateTime> onChanged)
  buildPicker,
}) {
  var current = initial;
  return showZhixinSheet<T>(
    context: context,
    builder: (sheetContext) => _CupertinoPickerSheetBody(
      title: title,
      onCancel: () => Navigator.of(sheetContext).pop(),
      onConfirm: () => Navigator.of(sheetContext).pop(current),
      picker: buildPicker(current, (value) {
        final next = read(value);
        if (next != current) {
          current = next;
          ZhixinHaptics.selection();
        }
      }),
    ),
  );
}

Future<DateTime?> _showCupertinoDateSheet({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
}) {
  return _showCupertinoPickerSheet<DateTime>(
    context: context,
    title: '选择日期',
    initial: initialDate,
    // 滚轮给出的是带时刻的日期，读值时就对齐到当天，确定交出的也是当天。
    read: DateUtils.dateOnly,
    buildPicker: (current, onChanged) => CupertinoDatePicker(
      mode: CupertinoDatePickerMode.date,
      initialDateTime: current,
      minimumDate: firstDate,
      maximumDate: lastDate,
      onDateTimeChanged: onChanged,
    ),
  );
}

Future<TimeOfDay?> _showCupertinoTimeSheet({
  required BuildContext context,
  required TimeOfDay initialTime,
  required String helpText,
}) {
  return _showCupertinoPickerSheet<TimeOfDay>(
    context: context,
    title: helpText,
    initial: initialTime,
    // 时间滚轮只交时与分，日期部分固定为 2000 年 1 月 1 日，与滚轮的初值一致。
    read: (value) => TimeOfDay(hour: value.hour, minute: value.minute),
    buildPicker: (current, onChanged) => CupertinoDatePicker(
      mode: CupertinoDatePickerMode.time,
      use24hFormat: true,
      initialDateTime: DateTime(2000, 1, 1, current.hour, current.minute),
      onDateTimeChanged: onChanged,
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
