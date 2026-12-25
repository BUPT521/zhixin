import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoButton, CupertinoDatePicker, CupertinoDatePickerMode;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import 'haptics.dart';
import 'theme.dart';
import '../shared/workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_sheet.dart';

/// 选择日期；范围与返回值都按天对齐，初始日期落进范围里再打开。
///
/// iOS 端使用底部毛玻璃面板承载原生滚轮选择器（[CupertinoDatePicker]），
/// Android 与桌面端使用 Forui 现成的月历（[forui.FCalendar]），取消与确定
/// 沿用本应用对话框的按钮。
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
    // 月历按固定日格排七列，比确认框更宽；两侧边距收小一档给月历让位置。
    insetPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 24),
    builder: (_) => _ZhixinDatePickerDialog(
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
/// 新建标签与新建事项的截止日期原先各写一遍取今天、定范围与回显的逻辑，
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

/// Android 与桌面端的日期对话框：Forui 月历加统一的取消与确定。
///
/// 范围、初始日期与今天由调用方给出；点选只更新这一次要交出的日期，点“确定”
/// 才关掉对话框并返回。标题行与日格的大小按对话框实际宽度排，窄屏上不横向
/// 溢出，放大字号时只收月历内部的比例。
class _ZhixinDatePickerDialog extends StatefulWidget {
  const _ZhixinDatePickerDialog({
    required this.initialDate,
    required this.firstDate,
    required this.lastDate,
    required this.today,
  });

  final DateTime initialDate;
  final DateTime firstDate;
  final DateTime lastDate;
  final DateTime today;

  @override
  State<_ZhixinDatePickerDialog> createState() =>
      _ZhixinDatePickerDialogState();
}

class _ZhixinDatePickerDialogState extends State<_ZhixinDatePickerDialog> {
  late final DateTime _first = DateUtils.dateOnly(widget.firstDate);
  late final DateTime _last = DateUtils.dateOnly(
    widget.lastDate.isBefore(widget.firstDate)
        ? widget.firstDate
        : widget.lastDate,
  );

  late DateTime _selected;

  @override
  void initState() {
    super.initState();
    final initial = DateUtils.dateOnly(widget.initialDate);
    _selected = initial.isBefore(_first)
        ? _first
        : (initial.isAfter(_last) ? _last : initial);
  }

  /// Forui 要求今天落在可选范围里，范围整体在将来或过去时把今天收进最近的
  /// 一天：那个月里本来就没有“今天”可高亮，收边之后只是让选中态有一处起点。
  DateTime get _today {
    final today = DateUtils.dateOnly(widget.today);
    return today.isBefore(_first)
        ? _first
        : (today.isAfter(_last) ? _last : today);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.only(top: theme.space.xl, bottom: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: theme.space.lg),
            child: Semantics(
              header: true,
              child: Text('选择日期', style: theme.text.titleMedium),
            ),
          ),
          SizedBox(height: theme.space.lg),
          Flexible(
            child: SingleChildScrollView(
              child: Padding(
                // 取消 FCalendar 自带的内边距与边框后，这里与标题和底部按钮共用同一档
                // 水平边距，避免七列网格按外框宽度计算后向右偏出并被裁切。
                padding: EdgeInsets.symmetric(horizontal: theme.space.lg),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final width = constraints.maxWidth;
                    // 日格按七列均分可用宽度，收在 24 到 56 之间：窄屏不横向溢出，
                    // 平板上也不把日格拉得过大。
                    final daySize = (width / DateTime.daysPerWeek)
                        .floorToDouble()
                        .clamp(24.0, 56.0);
                    final gridWidth = daySize * DateTime.daysPerWeek;
                    final scale = MediaQuery.textScalerOf(context).scale(1);
                    final maxScale = (1 + (gridWidth - 274) / 128).clamp(
                      1.0,
                      3.0,
                    );
                    final effectiveScale = scale > maxScale ? maxScale : scale;
                    // 年份范围标题（如“2020年 – 2029年”）比年月标题宽出一截；
                    // 窄屏上若实际宽度小于标题所需最小宽度，按比例整行缩放避免溢出。
                    final headerMinWidth = 336.0 * effectiveScale;
                    return Center(
                      child: MediaQuery(
                        data: MediaQuery.of(context).copyWith(
                          textScaler: TextScaler.linear(effectiveScale),
                        ),
                        child: forui.FCalendar.grid(
                          control: forui.FGridCalendarControl(
                            start: _first,
                            end: _last,
                            today: _today,
                            initial: _selected,
                          ),
                          selectionControl:
                              forui.FDateSelectionControl.managedSingle(
                                initial: _selected,
                                // 再点一次已选日期不取消选择：这个对话框总要交出一
                                // 个日期。
                                toggleable: false,
                                onChange: (date) {
                                  if (date == null) return;
                                  ZhixinHaptics.selection();
                                  _selected = DateTime(
                                    date.year,
                                    date.month,
                                    date.day,
                                  );
                                },
                              ),
                          style: forui.FCalendarStyleDelta.delta(
                            decoration: const forui.DecorationDelta.value(
                              BoxDecoration(),
                            ),
                            padding: const forui.EdgeInsetsGeometryDelta.value(
                              EdgeInsets.zero,
                            ),
                            headerStyle: forui.FCalendarHeaderStyleDelta.delta(
                              tappablePadding: const .value(
                                EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 4,
                                ),
                              ),
                              buttonStyle: const forui.FButtonStyleDelta.delta(
                                iconContentStyle: .delta(
                                  padding: .value(EdgeInsets.all(8)),
                                  constraints: BoxConstraints(
                                    minWidth: 40,
                                    minHeight: 40,
                                  ),
                                ),
                              ),
                            ),
                            dayPickerStyle:
                                forui.FCalendarDayPickerStyleDelta.delta(
                                  daySize: Size.square(daySize),
                                ),
                            monthPickerStyle:
                                forui.FCalendarMonthPickerStyleDelta.delta(
                                  monthSize: Size(
                                    daySize * DateTime.daysPerWeek / 3,
                                    daySize,
                                  ),
                                ),
                            yearPickerStyle:
                                forui.FCalendarYearPickerStyleDelta.delta(
                                  yearSize: Size(
                                    daySize * DateTime.daysPerWeek / 3,
                                    daySize,
                                  ),
                                ),
                          ),
                          headerBuilder: (context, _, _, child) =>
                              gridWidth >= headerMinWidth
                              ? child
                              : FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: AlignmentDirectional.centerStart,
                                  child: SizedBox(
                                    width: math.max(gridWidth, headerMinWidth),
                                    child: child,
                                  ),
                                ),
                          dayBuilder:
                              (context, styles, localizations, date, variants) {
                                final style = styles.resolve(variants);
                                return DecoratedBox(
                                  decoration: style.background,
                                  child: DecoratedBox(
                                    decoration: style.foreground,
                                    child: Center(
                                      // 只写日号：中文的“日”字在等分的日格里放大字号
                                      // 后会换行。
                                      child: Text(
                                        '${date.day}',
                                        style: style.textStyle,
                                      ),
                                    ),
                                  ),
                                );
                              },
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          SizedBox(height: theme.space.lg),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: theme.space.lg),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                cancelZhixinButton(context),
                SizedBox(width: theme.space.sm),
                confirmZhixinButton(
                  context,
                  label: '确定',
                  onPress: () => Navigator.of(context).pop(_selected),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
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
