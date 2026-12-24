import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/study.dart';
import '../../domain/models/time_values.dart';
import '../design/date_time_dialogs.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';
import '../shared/format.dart';

/// 新建或修改一条待办时的草稿：名称、可选的开始日期与开始时刻。
class ItemDraft {
  const ItemDraft({required this.title, this.startAt});

  final String title;

  /// 开始时间：只选日期时是设备本地当天零点，选了时刻时是带时分的时刻。
  ///
  /// 仓库据此区分两种写法：本地零点存 `YYYY-MM-DD`，带时分的时刻存 UTC
  /// 毫秒时刻（清单 B10）。
  final DateTime? startAt;
}

/// 新建或修改一条待办；[initial] 非空时按它预填，保存后由调用方整份写入。
class ItemDialog extends StatefulWidget {
  const ItemDialog({super.key, this.initial, this.suggestedTitle});

  /// 要修改的待办；为空表示新建。
  final PlanItem? initial;
  final String? suggestedTitle;

  @override
  State<ItemDialog> createState() => _ItemDialogState();
}

class _ItemDialogState extends State<ItemDialog> {
  final _title = TextEditingController();
  DateTime? _date;
  TimeOfDay? _time;
  String? _titleError;

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _title.text = initial?.title ?? widget.suggestedTitle ?? '';
    final stored = initial?.startAt;
    if (stored != null) {
      final startAt = stored.toLocal();
      _date = DateUtils.dateOnly(startAt);
      // 只选日期的待办读成设备本地零点；UTC 时刻即使落在本地零点也算选了时刻。
      if (stored.isUtc || startAt.hour != 0 || startAt.minute != 0) {
        _time = TimeOfDay(hour: startAt.hour, minute: startAt.minute);
      }
    }
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDueDatePicker(context, _date);
    if (picked == null || !mounted) return;
    setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showZhixinTimePicker(
      context: context,
      initialTime: _time ?? const TimeOfDay(hour: 9, minute: 0),
      helpText: '选择开始时刻',
    );
    if (picked == null || !mounted) return;
    setState(() => _time = picked);
  }

  void _clearDate() {
    setState(() {
      _date = null;
      _time = null;
    });
  }

  DateTime? _startAt() {
    final date = _date;
    final time = _time;
    if (date == null) return null;
    if (time == null) return DateUtils.dateOnly(date);
    // 选择器只显示到分钟。仅改名时保留原始时刻，避免丢失秒和毫秒。
    final initial = widget.initial?.startAt?.toLocal();
    if (initial != null &&
        DateUtils.isSameDay(initial, date) &&
        TimeOfDay.fromDateTime(initial) == time) {
      return initial.toUtc();
    }
    return DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    ).toUtc();
  }

  /// 保存按钮保持可点，点按之后统一校验；名称没写时把问题写在字段标题旁。
  void _save() {
    final title = _title.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '先写一个待办名称再保存。' : null;
    });
    if (_titleError != null) return;
    Navigator.of(context).pop(ItemDraft(title: title, startAt: _startAt()));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final date = _date;
    final time = _time;
    return ZhixinDialogLayout(
      title: Text(_editing ? '修改待办' : '新建待办'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _title,
              onChange: (_) => setState(() => _titleError = null),
            ),
            label: ZhixinFieldLabel('待办名称', error: _titleError),
            error: fieldErrorMarker(_titleError),
          ),
          SizedBox(height: theme.space.gap),
          ZhixinDateField(
            label: '开始日期（可选）',
            text: date == null ? '选择日期' : dateText(date),
            onPressed: _pickDate,
            onCleared: date == null ? null : _clearDate,
            clearLabel: '清除日期',
            icon: FLucideIcons.calendarDays,
          ),
          SizedBox(height: theme.space.gap),
          ZhixinDateField(
            label: '开始时刻（可选）',
            text: time == null
                ? '全天'
                : ClockTime(time.hour, time.minute).format(),
            onPressed: date == null ? null : _pickTime,
            onCleared: time == null ? null : () => setState(() => _time = null),
            clearLabel: '清除时刻',
            icon: FLucideIcons.clock,
            hint: date == null ? '先选开始日期，再选时刻。' : null,
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _save),
      ],
    );
  }
}
