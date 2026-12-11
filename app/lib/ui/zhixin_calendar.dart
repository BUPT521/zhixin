import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../domain/rules/weekdays.dart' show weekdayNames;
import 'haptics.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';

/// 一周七天的列标签：周日在第 0 列。
///
/// [weekdayNames] 从周一起排，这里按 `DateTime.sunday`（7）取模旋一档，周日落到
/// 第 0 列，与月历网格里 `DateTime(month, month, 1).weekday % 7` 的列号一致。
final List<String> _calendarWeekdays = [
  for (var column = 0; column < DateTime.daysPerWeek; column++)
    weekdayNames[(DateTime.sunday - 1 + column) % DateTime.daysPerWeek],
];

/// 以 iOS 紧凑日历样式呈现的日期选择对话框内容。
///
/// 顶部展示标题与当前选中日期胶囊，中间是按周日到周六排列的月历网格（支持
/// 左右翻月与点击年月标题切换年月选择），底部保留统一的幽灵取消与主色确定按钮。
class ZhixinDatePickerDialog extends StatefulWidget {
  const ZhixinDatePickerDialog({
    super.key,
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
  State<ZhixinDatePickerDialog> createState() => _ZhixinDatePickerDialogState();
}

class _ZhixinDatePickerDialogState extends State<ZhixinDatePickerDialog> {
  late final DateTime _first = DateUtils.dateOnly(widget.firstDate);
  late final DateTime _last = DateUtils.dateOnly(
    widget.lastDate.isBefore(widget.firstDate)
        ? widget.firstDate
        : widget.lastDate,
  );
  late final DateTime _today = DateUtils.dateOnly(widget.today);
  late final DateTime _firstMonth = DateTime(_first.year, _first.month);
  late final DateTime _lastMonth = DateTime(_last.year, _last.month);
  late final int _monthCount =
      (_lastMonth.year - _firstMonth.year) * 12 +
      (_lastMonth.month - _firstMonth.month) +
      1;

  late DateTime _selected;
  late DateTime _displayedMonth;
  late int _pickerYear;
  late final PageController _pageController;
  bool _pickingMonthYear = false;
  bool _programmaticPageChange = false;

  @override
  void initState() {
    super.initState();
    final initial = DateUtils.dateOnly(widget.initialDate);
    _selected = initial.isBefore(_first)
        ? _first
        : (initial.isAfter(_last) ? _last : initial);
    _displayedMonth = DateTime(_selected.year, _selected.month);
    _pickerYear = _displayedMonth.year;
    _pageController = PageController(
      initialPage: _indexOfMonth(_displayedMonth),
    );
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  int _indexOfMonth(DateTime month) {
    final index =
        (month.year - _firstMonth.year) * 12 +
        (month.month - _firstMonth.month);
    return index.clamp(0, _monthCount - 1);
  }

  DateTime _monthAt(int index) =>
      DateTime(_firstMonth.year, _firstMonth.month + index);

  bool get _canGoPrev => _indexOfMonth(_displayedMonth) > 0;
  bool get _canGoNext => _indexOfMonth(_displayedMonth) < _monthCount - 1;

  void _goToMonth(DateTime month, {bool animate = true}) {
    final targetIndex = _indexOfMonth(month);
    final targetMonth = _monthAt(targetIndex);
    setState(() {
      _displayedMonth = targetMonth;
      _pickerYear = targetMonth.year;
    });
    if (!_pageController.hasClients) return;
    final duration = animate
        ? context.motionOf(const ZhixinMotion().fast)
        : Duration.zero;
    _programmaticPageChange = true;
    if (duration == Duration.zero) {
      _pageController.jumpToPage(targetIndex);
      _programmaticPageChange = false;
    } else {
      _pageController
          .animateToPage(
            targetIndex,
            duration: duration,
            curve: const ZhixinMotion().move,
          )
          .whenComplete(() {
            _programmaticPageChange = false;
          });
    }
  }

  void _stepMonth(int delta) {
    final nextIndex = _indexOfMonth(_displayedMonth) + delta;
    if (nextIndex < 0 || nextIndex >= _monthCount) return;
    ZhixinHaptics.selection();
    _goToMonth(_monthAt(nextIndex));
  }

  void _toggleMonthYearPicker() {
    ZhixinHaptics.selection();
    setState(() {
      _pickingMonthYear = !_pickingMonthYear;
      if (_pickingMonthYear) {
        _pickerYear = _displayedMonth.year;
      }
    });
  }

  void _jumpToSelectedMonth() {
    ZhixinHaptics.selection();
    if (_pickingMonthYear) {
      setState(() => _pickingMonthYear = false);
    }
    _goToMonth(DateTime(_selected.year, _selected.month));
  }

  bool _isMonthEnabled(int year, int month) {
    final start = DateTime(year, month, 1);
    final end = DateTime(year, month, DateUtils.getDaysInMonth(year, month));
    return !end.isBefore(_first) && !start.isAfter(_last);
  }

  void _selectMonthFromPicker(int month) {
    if (!_isMonthEnabled(_pickerYear, month)) return;
    ZhixinHaptics.selection();
    final target = DateTime(_pickerYear, month, 1);
    setState(() {
      _pickingMonthYear = false;
      _displayedMonth = target;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageController.hasClients) return;
      _programmaticPageChange = true;
      _pageController.jumpToPage(_indexOfMonth(target));
      _programmaticPageChange = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = context.isLight;
    final scale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.5);
    final weekdayHeight = (24.0 * scale).roundToDouble();
    final cellExtent = (38.0 * scale).roundToDouble();
    final gridHeight = weekdayHeight + 6.0 + cellExtent * 6;
    final fastDuration = context.motionOf(theme.motion.fast);
    final selectedFill = theme.colors.primary.withValues(
      alpha: light ? 0.14 : 0.22,
    );

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildTopBar(theme),
            const CardDivider(gap: 0),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildMonthHeader(theme, fastDuration),
                  SizedBox(height: theme.space.xs),
                  SizedBox(
                    height: gridHeight,
                    child: AnimatedSwitcher(
                      duration: fastDuration,
                      switchInCurve: theme.motion.move,
                      switchOutCurve: theme.motion.move,
                      child: _pickingMonthYear
                          ? _MonthYearPicker(
                              key: const ValueKey('calendar-month-year'),
                              firstYear: _first.year,
                              lastYear: _last.year,
                              selectedYear: _pickerYear,
                              displayedMonth: _displayedMonth,
                              selectedFill: selectedFill,
                              scale: scale,
                              isMonthEnabled: _isMonthEnabled,
                              onYearChanged: (year) {
                                ZhixinHaptics.selection();
                                setState(() => _pickerYear = year);
                              },
                              onMonthSelected: _selectMonthFromPicker,
                            )
                          : _DayGridPager(
                              key: const ValueKey('calendar-day-grid'),
                              controller: _pageController,
                              monthCount: _monthCount,
                              monthAt: _monthAt,
                              firstDate: _first,
                              lastDate: _last,
                              today: _today,
                              selectedDate: _selected,
                              selectedFill: selectedFill,
                              weekdayHeight: weekdayHeight,
                              cellExtent: cellExtent,
                              onPageChanged: (index) {
                                final month = _monthAt(index);
                                if (!_programmaticPageChange) {
                                  ZhixinHaptics.selection();
                                }
                                setState(() {
                                  _displayedMonth = month;
                                  _pickerYear = month.year;
                                });
                              },
                              onDayTap: (date) {
                                ZhixinHaptics.selection();
                                setState(() => _selected = date);
                              },
                            ),
                    ),
                  ),
                ],
              ),
            ),
            const CardDivider(gap: 0),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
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
      ),
    );
  }

  Widget _buildTopBar(ZhixinTheme theme) {
    final pillLabel = '${_selected.year}年${_selected.month}月${_selected.day}日';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                '选择日期',
                style: theme.text.titleMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            button: true,
            label: '回到已选日期 $pillLabel',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _jumpToSelectedMonth,
              child: PressFeedback.tint(
                color: theme.colors.pressed,
                borderRadius: kPillRadius,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: theme.colors.field,
                    shape: const RoundedSuperellipseBorder(
                      borderRadius: kPillRadius,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Text(
                      pillLabel,
                      style: theme.text.labelLarge.copyWith(
                        color: theme.colors.primary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMonthHeader(ZhixinTheme theme, Duration fastDuration) {
    final monthLabel = '${_displayedMonth.year}年${_displayedMonth.month}月';
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Semantics(
            button: true,
            label: _pickingMonthYear ? '返回日历' : '选择年月',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleMonthYearPicker,
              // 选中年月这一句是文字入口，按下压暗一档；缩放会让标题行跟着抖。
              child: PressFeedback.dim(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 8,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          monthLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.titleMedium.copyWith(
                            fontWeight: FontWeight.w600,
                            color: theme.colors.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      AnimatedRotation(
                        turns: _pickingMonthYear ? 0.25 : 0.0,
                        duration: fastDuration,
                        curve: theme.motion.move,
                        child: Icon(
                          FLucideIcons.chevronRight,
                          size: 16,
                          color: theme.colors.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        IgnorePointer(
          ignoring: _pickingMonthYear,
          child: AnimatedOpacity(
            opacity: _pickingMonthYear ? 0.0 : 1.0,
            duration: fastDuration,
            curve: theme.motion.move,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _MonthNavButton(
                  tooltip: '上个月',
                  icon: FLucideIcons.chevronLeft,
                  enabled: _canGoPrev,
                  onPressed: () => _stepMonth(-1),
                ),
                _MonthNavButton(
                  tooltip: '下个月',
                  icon: FLucideIcons.chevronRight,
                  enabled: _canGoNext,
                  onPressed: () => _stepMonth(1),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MonthNavButton extends StatelessWidget {
  const _MonthNavButton({
    required this.tooltip,
    required this.icon,
    required this.enabled,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.zhixin.colors;
    return Semantics(
      button: true,
      enabled: enabled,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onPressed : null,
          child: PressFeedback.tint(
            enabled: enabled,
            shape: BoxShape.circle,
            color: colors.pressed,
            child: SizedBox(
              width: 38,
              height: 38,
              child: Center(
                child: Icon(
                  icon,
                  size: 20,
                  color: enabled
                      ? colors.primary
                      : colors.onSurfaceVariant.withValues(alpha: 0.28),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DayGridPager extends StatelessWidget {
  const _DayGridPager({
    super.key,
    required this.controller,
    required this.monthCount,
    required this.monthAt,
    required this.firstDate,
    required this.lastDate,
    required this.today,
    required this.selectedDate,
    required this.selectedFill,
    required this.weekdayHeight,
    required this.cellExtent,
    required this.onPageChanged,
    required this.onDayTap,
  });

  final PageController controller;
  final int monthCount;
  final DateTime Function(int index) monthAt;
  final DateTime firstDate;
  final DateTime lastDate;
  final DateTime today;
  final DateTime selectedDate;
  final Color selectedFill;
  final double weekdayHeight;
  final double cellExtent;
  final ValueChanged<int> onPageChanged;
  final ValueChanged<DateTime> onDayTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: weekdayHeight,
          child: Row(
            children: [
              for (final label in _calendarWeekdays)
                Expanded(
                  child: Center(
                    child: Text(
                      label,
                      style: theme.text.labelMedium.copyWith(
                        color: theme.colors.onSurfaceVariant.withValues(
                          alpha: 0.78,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: PageView.builder(
            controller: controller,
            itemCount: monthCount,
            onPageChanged: onPageChanged,
            itemBuilder: (context, index) => _MonthGrid(
              month: monthAt(index),
              firstDate: firstDate,
              lastDate: lastDate,
              today: today,
              selectedDate: selectedDate,
              selectedFill: selectedFill,
              cellExtent: cellExtent,
              onDayTap: onDayTap,
            ),
          ),
        ),
      ],
    );
  }
}

class _MonthGrid extends StatelessWidget {
  const _MonthGrid({
    required this.month,
    required this.firstDate,
    required this.lastDate,
    required this.today,
    required this.selectedDate,
    required this.selectedFill,
    required this.cellExtent,
    required this.onDayTap,
  });

  final DateTime month;
  final DateTime firstDate;
  final DateTime lastDate;
  final DateTime today;
  final DateTime selectedDate;
  final Color selectedFill;
  final double cellExtent;
  final ValueChanged<DateTime> onDayTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final daysInMonth = DateUtils.getDaysInMonth(month.year, month.month);
    // 周日列排在最前面：DateTime.sunday == 7，取模后周日落到第 0 列。
    final leadingEmpty = DateTime(month.year, month.month, 1).weekday % 7;
    final circleSize = cellExtent - 2;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var week = 0; week < 6; week++)
          SizedBox(
            height: cellExtent,
            child: Row(
              children: [
                for (var weekday = 0; weekday < 7; weekday++)
                  Expanded(
                    child: _buildCell(
                      theme: theme,
                      day: week * 7 + weekday - leadingEmpty + 1,
                      daysInMonth: daysInMonth,
                      circleSize: circleSize,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildCell({
    required ZhixinTheme theme,
    required int day,
    required int daysInMonth,
    required double circleSize,
  }) {
    if (day < 1 || day > daysInMonth) {
      return const SizedBox.shrink();
    }
    final date = DateTime(month.year, month.month, day);
    final isSelected = DateUtils.isSameDay(date, selectedDate);
    final isToday = DateUtils.isSameDay(date, today);
    final isDisabled = date.isBefore(firstDate) || date.isAfter(lastDate);

    final Color textColor;
    final FontWeight fontWeight;
    if (isDisabled) {
      textColor = theme.colors.onSurfaceVariant.withValues(alpha: 0.30);
      fontWeight = FontWeight.w400;
    } else if (isSelected || isToday) {
      textColor = theme.colors.primary;
      fontWeight = FontWeight.w600;
    } else {
      textColor = theme.colors.onSurface;
      fontWeight = FontWeight.w400;
    }

    return Semantics(
      button: true,
      enabled: !isDisabled,
      selected: isSelected,
      label: '${date.year}年${date.month}月${date.day}日',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: isDisabled ? null : () => onDayTap(date),
        child: Center(
          // 按下时数字下面铺一层圆底：日期格是要连点的，缩放会让整月网格跟着抖。
          child: PressFeedback.tint(
            enabled: !isDisabled,
            shape: BoxShape.circle,
            color: theme.colors.pressed,
            child: SizedBox(
              width: circleSize,
              height: circleSize,
              child: DecoratedBox(
                decoration: isSelected
                    ? BoxDecoration(shape: BoxShape.circle, color: selectedFill)
                    : const BoxDecoration(),
                child: Center(
                  child: Text(
                    '$day',
                    style: TextStyle(
                      fontSize: 16,
                      height: 1.2,
                      fontWeight: fontWeight,
                      color: textColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MonthYearPicker extends StatefulWidget {
  const _MonthYearPicker({
    super.key,
    required this.firstYear,
    required this.lastYear,
    required this.selectedYear,
    required this.displayedMonth,
    required this.selectedFill,
    required this.scale,
    required this.isMonthEnabled,
    required this.onYearChanged,
    required this.onMonthSelected,
  });

  final int firstYear;
  final int lastYear;
  final int selectedYear;
  final DateTime displayedMonth;
  final Color selectedFill;
  final double scale;
  final bool Function(int year, int month) isMonthEnabled;
  final ValueChanged<int> onYearChanged;
  final ValueChanged<int> onMonthSelected;

  @override
  State<_MonthYearPicker> createState() => _MonthYearPickerState();
}

class _MonthYearPickerState extends State<_MonthYearPicker> {
  double get _yearItemExtent => (78 * widget.scale).roundToDouble();
  late final ScrollController _yearController = ScrollController(
    initialScrollOffset: _initialYearOffset(),
  );

  double _initialYearOffset() {
    final index = (widget.selectedYear - widget.firstYear).clamp(
      0,
      widget.lastYear - widget.firstYear,
    );
    return (index * _yearItemExtent - _yearItemExtent).clamp(
      0.0,
      double.infinity,
    );
  }

  @override
  void dispose() {
    _yearController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final yearCount = widget.lastYear - widget.firstYear + 1;

    return Column(
      children: [
        SizedBox(
          height: (40 * widget.scale).roundToDouble(),
          child: ListView.builder(
            controller: _yearController,
            scrollDirection: Axis.horizontal,
            itemExtent: _yearItemExtent,
            itemCount: yearCount,
            itemBuilder: (context, index) {
              final year = widget.firstYear + index;
              final active = year == widget.selectedYear;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                child: Semantics(
                  button: true,
                  selected: active,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => widget.onYearChanged(year),
                    child: PressFeedback.tint(
                      color: theme.colors.pressed,
                      borderRadius: theme.radius.control,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: active
                              ? widget.selectedFill
                              : theme.colors.field,
                          shape: RoundedSuperellipseBorder(
                            borderRadius: theme.radius.control,
                          ),
                        ),
                        child: Center(
                          child: Text(
                            '$year年',
                            style: theme.text.labelLarge.copyWith(
                              fontWeight: active
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: active
                                  ? theme.colors.primary
                                  : theme.colors.onSurface,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: Column(
            children: [
              for (var row = 0; row < 4; row++)
                Expanded(
                  child: Row(
                    children: [
                      for (var col = 0; col < 3; col++)
                        Expanded(
                          child: _buildMonthCell(
                            theme: theme,
                            month: row * 3 + col + 1,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMonthCell({required ZhixinTheme theme, required int month}) {
    final enabled = widget.isMonthEnabled(widget.selectedYear, month);
    final active =
        widget.selectedYear == widget.displayedMonth.year &&
        month == widget.displayedMonth.month;

    final Color textColor;
    if (!enabled) {
      textColor = theme.colors.onSurfaceVariant.withValues(alpha: 0.30);
    } else if (active) {
      textColor = theme.colors.primary;
    } else {
      textColor = theme.colors.onSurface;
    }

    return Padding(
      padding: const EdgeInsets.all(4),
      child: Semantics(
        button: true,
        enabled: enabled,
        selected: active,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? () => widget.onMonthSelected(month) : null,
          child: PressFeedback.tint(
            enabled: enabled,
            color: theme.colors.pressed,
            borderRadius: theme.radius.control,
            child: DecoratedBox(
              decoration: active
                  ? ShapeDecoration(
                      color: widget.selectedFill,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: theme.radius.control,
                      ),
                    )
                  : const BoxDecoration(),
              child: Center(
                child: Text(
                  '$month月',
                  style: theme.text.bodyLarge.copyWith(
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    color: textColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
