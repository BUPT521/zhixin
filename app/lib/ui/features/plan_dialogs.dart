import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../shared/voice_input.dart';
import '../../application/plan_service.dart' show PlanItemConflict;
import '../../domain/models/study.dart';
import '../../domain/models/time_values.dart';
import '../../domain/models/write_result.dart';
import '../design/date_time_dialogs.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';
import '../shared/format.dart';
import '../shared/failure_feedback.dart';
import '../shared/workspace_widgets.dart' show InlineNotice;

/// 新建或修改一条待办时的草稿：名称、可选的开始日期与开始时刻。
class ItemDraft {
  const ItemDraft({required this.title, this.startAt, this.initial});

  final PlanItem? initial;

  final String title;

  /// 开始时间：只选日期时是设备本地当天零点，选了时刻时是带时分的时刻。
  ///
  /// 仓库据此区分两种写法：本地零点存 `YYYY-MM-DD`，带时分的时刻存 UTC
  /// 毫秒时刻（清单 B10）。
  final DateTime? startAt;
}

/// 新建或修改一条待办；写入成功后关闭，失败时保留表单。
class ItemDialog extends StatefulWidget {
  const ItemDialog({
    super.key,
    this.initial,
    this.suggestedTitle,
    required this.onSave,
  });

  final Future<WriteResult> Function(ItemDraft draft) onSave;

  /// 要修改的待办；为空表示新建。
  final PlanItem? initial;
  final String? suggestedTitle;

  @override
  State<ItemDialog> createState() => _ItemDialogState();
}

class _ItemDialogState extends State<ItemDialog> {
  final _title = TextEditingController();
  final _titleFocus = FocusNode();
  DateTime? _date;
  TimeOfDay? _time;
  String? _titleError;
  String? _failure;
  bool _saving = false;
  PlanItem? _initial;
  bool _conflict = false;

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    _initial = widget.initial;
    _title.text = _initial?.title ?? widget.suggestedTitle ?? '';
    _loadDate(_initial?.startAt);
  }

  void _loadDate(DateTime? stored) {
    _date = null;
    _time = null;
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
    _titleFocus.dispose();
    _title.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    // 进入选择器前结束名称输入，返回后可以直接选择时刻或保存。
    _titleFocus.unfocus();
    final picked = await showDueDatePicker(context, _date);
    if (picked == null || !mounted) return;
    setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    _titleFocus.unfocus();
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
    final initial = _initial?.startAt?.toLocal();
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
  Future<void> _save() async {
    if (_saving) return;
    final title = _title.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '请填写待办名称。' : null;
      _saving = _titleError == null;
      _failure = null;
    });
    if (!_saving) return;
    try {
      final result = await widget.onSave(
        ItemDraft(title: title, startAt: _startAt(), initial: _initial),
      );
      if (mounted) Navigator.of(context).pop(result);
    } on PlanItemConflict catch (error) {
      if (!mounted) return;
      final current = error.current;
      final date = current.startAt?.toLocal();
      final when = date == null
          ? '未设开始时间'
          : current.startAt!.isUtc
          ? '${dateText(date)} ${ClockTime(date.hour, date.minute).format()}'
          : dateText(date);
      setState(() {
        if (title == _initial?.title) _title.text = current.title;
        if (_startAt() == _initial?.startAt) _loadDate(current.startAt);
        _initial = current;
        _saving = false;
        _conflict = true;
        _failure = '待办已在别处改为“${current.title}”（$when）。继续保存会采用这里的修改。';
      });
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: _editing ? '修改待办' : '保存待办',
        kind: _editing ? 'plan_item_update' : 'plan_item_save',
      );
      setState(() {
        _saving = false;
        _conflict = false;
        _failure = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final date = _date;
    final time = _time;
    return PopScope<WriteResult>(
      canPop: !_saving,
      child: ZhixinDialogLayout(
        title: Text(_editing ? '修改待办' : '新建待办'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            forui.FTextField(
              focusNode: _titleFocus,
              suffixBuilder: voiceSuffix(_title, enabled: !_saving),
              enabled: !_saving,
              autofocus:
                  !_editing && (widget.suggestedTitle?.trim().isEmpty ?? true),
              textInputAction: TextInputAction.done,
              onSubmit: _editing ? null : (_) => _save(),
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
              onPressed: _saving ? null : _pickDate,
              onCleared: _saving || date == null ? null : _clearDate,
              clearLabel: '清除日期',
              icon: FLucideIcons.calendarDays,
            ),
            if (date != null) ...[
              SizedBox(height: theme.space.gap),
              ZhixinDateField(
                label: '开始时刻（可选）',
                text: time == null
                    ? '全天'
                    : ClockTime(time.hour, time.minute).format(),
                onPressed: _saving ? null : _pickTime,
                onCleared: _saving || time == null
                    ? null
                    : () => setState(() => _time = null),
                clearLabel: '清除时刻',
                icon: FLucideIcons.clock,
              ),
            ],
            if (_failure != null) InlineNotice(message: _failure!),
          ],
        ),
        actions: [
          cancelZhixinButton(context, enabled: !_saving),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _saving ? null : _save,
            child: Text(
              _saving
                  ? '保存中…'
                  : _conflict
                  ? '继续保存'
                  : _failure == null
                  ? '保存'
                  : '重试保存',
            ),
          ),
        ],
      ),
    );
  }
}
