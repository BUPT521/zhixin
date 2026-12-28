import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoButton, CupertinoDatePicker, CupertinoDatePickerMode;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart'
    show FilteringTextInputFormatter, LengthLimitingTextInputFormatter;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import 'haptics.dart';
import 'theme.dart';
import '../shared/format.dart' show dayLabel;
import '../shared/workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_form.dart' show FormMessage, ZhixinFieldLabel, fieldErrorMarker;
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
  final end = DateUtils.dateOnly(lastDate);
  final last = end.isBefore(first) ? first : end;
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
    insetPadding: EdgeInsets.symmetric(
      horizontal: 14,
      vertical: MediaQuery.sizeOf(context).height < 480 ? 4 : 20,
    ),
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
/// iOS 端沿用系统滚轮，其他平台直接输入时分，避免双圈表盘的指针遮住数字。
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
  return showZhixinDialog<TimeOfDay>(
    context: context,
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    builder: (_) =>
        _ZhixinTimePickerDialog(initialTime: initialTime, helpText: helpText),
  );
}

class _ZhixinTimePickerDialog extends StatefulWidget {
  const _ZhixinTimePickerDialog({
    required this.initialTime,
    required this.helpText,
  });

  final TimeOfDay initialTime;
  final String helpText;

  @override
  State<_ZhixinTimePickerDialog> createState() =>
      _ZhixinTimePickerDialogState();
}

class _ZhixinTimePickerDialogState extends State<_ZhixinTimePickerDialog> {
  final _hourFocus = FocusNode();
  final _minuteFocus = FocusNode();
  late final _hour = _field(
    widget.initialTime.hour,
    _hourFocus,
    next: _minuteFocus,
  );
  late final _minute = _field(widget.initialTime.minute, _minuteFocus);
  bool _submitted = false;

  TextEditingController _field(int start, FocusNode focus, {FocusNode? next}) {
    var text = start.toString().padLeft(2, '0');
    final controller = TextEditingController(text: text);
    // 进入一格时可直接替换原值，同一格内再次点按仍能逐位修改。
    focus.addListener(() {
      if (focus.hasFocus) {
        controller.selection = TextSelection(
          baseOffset: 0,
          extentOffset: text.length,
        );
      }
    });
    controller.addListener(() {
      if (text == controller.text) return;
      text = controller.text;
      if (_submitted) setState(() {});
      if (next != null && text.length == 2 && int.parse(text) < 24) {
        next.requestFocus();
      }
    });
    return controller;
  }

  @override
  void dispose() {
    _hour.dispose();
    _minute.dispose();
    _hourFocus.dispose();
    _minuteFocus.dispose();
    super.dispose();
  }

  int? _read(TextEditingController controller, int limit) {
    final value = int.tryParse(controller.text);
    return value != null && value < limit ? value : null;
  }

  void _confirm() {
    final hour = _read(_hour, 24);
    final minute = _read(_minute, 60);
    if (hour == null || minute == null) {
      FocusScope.of(context).unfocus();
      setState(() => _submitted = true);
      return;
    }
    Navigator.of(context).pop(TimeOfDay(hour: hour, minute: minute));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final strings = MaterialLocalizations.of(context);
    final hourError = _submitted && _read(_hour, 24) == null;
    final minuteError = _submitted && _read(_minute, 60) == null;
    Widget input({required bool hour}) => Expanded(
      child: forui.FTextField(
        control: .managed(controller: hour ? _hour : _minute),
        focusNode: hour ? _hourFocus : _minuteFocus,
        label: ZhixinFieldLabel(
          hour ? strings.timePickerHourLabel : strings.timePickerMinuteLabel,
        ),
        error: fieldErrorMarker(
          (hour ? hourError : minuteError) ? strings.invalidTimeLabel : null,
        ),
        style: forui.FTextFieldStyleDelta.delta(
          contentTextStyle: .delta([
            .all(
              forui.TextStyleDelta.value(
                theme.text.figureLarge.copyWith(color: theme.colors.onSurface),
              ),
            ),
          ]),
          contentPadding: const .value(EdgeInsets.all(8)),
        ),
        textAlign: TextAlign.center,
        keyboardType: TextInputType.number,
        textInputAction: hour ? TextInputAction.next : TextInputAction.done,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(2),
        ],
      ),
    );
    return ZhixinDialogLayout(
      title: Text(widget.helpText),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              input(hour: true),
              SizedBox(width: theme.space.md),
              input(hour: false),
            ],
          ),
          if (hourError || minuteError)
            FormMessage(error: strings.invalidTimeLabel),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '确定', onPress: _confirm),
      ],
    );
  }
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
  late DateTime _selected = widget.initialDate;
  late final _today = DateUtils.dateOnly(widget.today);
  late final _canChooseToday =
      !_today.isBefore(widget.firstDate) && !_today.isAfter(widget.lastDate);
  late final _calendar = forui.FGridCalendarController(
    start: widget.firstDate,
    end: widget.lastDate,
    // Forui 要求参考日落在范围内。只有真正的今天才显示快捷操作和描边。
    today: _canChooseToday ? _today : widget.initialDate,
    initial: widget.initialDate,
  );

  @override
  void dispose() {
    _calendar.dispose();
    super.dispose();
  }

  void _select(DateTime? date) {
    if (date == null || DateUtils.isSameDay(date, _selected)) return;
    ZhixinHaptics.selection();
    // Forui 以 UTC 表示日历日期，直接取年月日，避免时区换算改变日期。
    setState(() => _selected = DateUtils.dateOnly(date));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final title = Semantics(
      header: true,
      child: Text('选择日期', style: theme.text.titleMedium),
    );
    final selected = Semantics(
      liveRegion: true,
      child: Text(
        '${_selected.year}年${dayLabel(_selected)}',
        style: theme.text.bodyMedium.copyWith(
          color: theme.colors.onSurfaceVariant,
        ),
      ),
    );
    final today = _canChooseToday
        ? forui.FButton(
            mainAxisSize: MainAxisSize.min,
            variant: forui.FButtonVariant.secondary,
            onPress: () {
              _calendar.jumpToDayPicker(_today);
              _select(_today);
            },
            child: const Text('今天'),
          )
        : null;
    final actions = Wrap(
      alignment: WrapAlignment.end,
      spacing: theme.space.sm,
      children: [
        cancelZhixinButton(context),
        confirmZhixinButton(
          context,
          label: '确定',
          onPress: () => Navigator.of(context).pop(_selected),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        // 矮屏若把日期、今天与操作上下固定，日历中间只能露出月份标题。
        // 宽度足够时将确认区移到右侧，极窄的分屏让标题一起滚动。
        final short = bounds.maxHeight < 430;
        final split = short && bounds.maxWidth >= 454;
        final inset = short ? theme.space.sm : theme.space.lg;
        final calendar = LayoutBuilder(
          builder: (context, grid) => _buildCalendar(
            context,
            grid,
            height: split ? bounds.maxHeight - inset * 2 : null,
          ),
        );
        if (split) {
          return Padding(
            padding: EdgeInsets.all(inset),
            child: Row(
              children: [
                Expanded(child: SingleChildScrollView(child: calendar)),
                SizedBox(width: theme.space.lg),
                SizedBox(
                  width: (bounds.maxWidth / 3).clamp(148.0, 186.0),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        title,
                        SizedBox(height: theme.space.xs),
                        selected,
                        if (today != null) ...[
                          SizedBox(height: theme.space.sm),
                          today,
                        ],
                        SizedBox(height: theme.space.md),
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: actions,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        final header = Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      title,
                      SizedBox(height: theme.space.xs),
                      FittedBox(fit: BoxFit.scaleDown, child: selected),
                    ],
                  ),
                ),
                if (today != null) ...[SizedBox(width: theme.space.sm), today],
              ],
            ),
            SizedBox(height: theme.space.md),
            HairlineDivider(color: theme.colors.outlineVariant),
            SizedBox(height: theme.space.sm),
          ],
        );
        return SizedBox(
          width: 360,
          child: Padding(
            padding: EdgeInsets.all(inset),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!short) header,
                Flexible(
                  child: SingleChildScrollView(
                    child: short
                        ? Column(children: [header, calendar])
                        : calendar,
                  ),
                ),
                SizedBox(height: theme.space.md),
                actions,
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildCalendar(
    BuildContext context,
    BoxConstraints constraints, {
    double? height,
  }) {
    final width = constraints.maxWidth;
    final daySize = (width / DateTime.daysPerWeek).floorToDouble();
    final gridWidth = daySize * DateTime.daysPerWeek;
    // 最多六周和一行星期。按可用高度调节行距，保留七列原有的点击宽度。
    final cellHeight = height == null
        ? daySize
        : ((height - 56) / 7).floorToDouble().clamp(32.0, daySize);
    final periodSize = Size(gridWidth / 3, daySize);
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final maxScale = (daySize / 34).clamp(1.0, 1.4);
    return Center(
      child: MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale.clamp(0.0, maxScale))),
        child: forui.FCalendar.grid(
          control: forui.FGridCalendarControl(controller: _calendar),
          selectionControl: forui.FDateSelectionControl.liftedSingle(
            value: _selected,
            toggleable: false,
            onChange: _select,
          ),
          style: forui.FCalendarStyleDelta.delta(
            decoration: const forui.DecorationDelta.value(BoxDecoration()),
            padding: const forui.EdgeInsetsGeometryDelta.value(EdgeInsets.zero),
            headerStyle: const forui.FCalendarHeaderStyleDelta.delta(
              tappablePadding: .value(EdgeInsets.symmetric(vertical: 8)),
              buttonStyle: forui.FButtonStyleDelta.delta(
                iconContentStyle: .delta(
                  padding: .value(EdgeInsets.all(8)),
                  constraints: BoxConstraints(minWidth: 44, minHeight: 44),
                ),
              ),
            ),
            dayPickerStyle: forui.FCalendarDayPickerStyleDelta.delta(
              daySize: Size(daySize, cellHeight),
            ),
            monthPickerStyle: forui.FCalendarMonthPickerStyleDelta.delta(
              monthSize: periodSize,
            ),
            yearPickerStyle: forui.FCalendarYearPickerStyleDelta.delta(
              yearSize: periodSize,
            ),
          ),
          // 年代范围比年月长，只有这一行在窄屏上需要额外缩放。
          headerBuilder: (context, controller, _, child) {
            if (controller.type != forui.FCalendarPickerGridType.year) {
              return child;
            }
            return FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: 336 * MediaQuery.textScalerOf(context).scale(1),
                child: child,
              ),
            );
          },
          dayBuilder: _buildDay,
        ),
      ),
    );
  }

  Widget _buildDay(
    BuildContext context,
    forui.FCalendarDayStyles styles,
    forui.FLocalizations localizations,
    DateTime date,
    Set<forui.FCalendarDayVariant> variants,
  ) {
    final colors = context.zhixin.colors;
    final selected = variants.contains(forui.FCalendarDayVariant.single);
    final today = _canChooseToday && DateUtils.isSameDay(date, _today);
    final focused = variants.contains(forui.FCalendarDayVariant.focused);
    final active =
        variants.contains(forui.FCalendarDayVariant.hovered) ||
        variants.contains(forui.FCalendarDayVariant.pressed);
    final text = styles.resolve(variants).textStyle;
    return Padding(
      padding: const EdgeInsets.all(3),
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected
              ? colors.primary
              : active
              ? colors.primarySoft
              : null,
          border: focused || (today && !selected)
              ? Border.all(
                  color: selected ? colors.onPrimary : colors.primary,
                  width: focused ? 2 : 1,
                )
              : null,
        ),
        child: Center(
          child: Text(
            '${date.day}',
            style: text.copyWith(
              decoration: TextDecoration.none,
              fontWeight: selected || today ? FontWeight.w600 : text.fontWeight,
              color: selected
                  ? colors.onPrimary
                  : today
                  ? colors.primary
                  : text.color,
            ),
          ),
        ),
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
        Flexible(child: SizedBox(height: 216, child: picker)),
      ],
    );
  }
}
