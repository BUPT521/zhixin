import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/study.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';

/// 新建或修改标签的一次输入。
class GoalDraft {
  const GoalDraft({required this.title, this.dueDate});

  final String title;
  final DateTime? dueDate;
}

/// 新建标签或按 [initial] 预填编辑名称与可选截止日期。
///
/// 放在共用层：多选标签选择器与学习库都要打开它，设计层与共用层不能反向
/// 依赖功能层。
Future<GoalDraft?> showGoalDialog(
  BuildContext context, {
  Tag? initial,
  String suggestedTitle = '',
}) {
  return showZhixinDialog<GoalDraft>(
    context: context,
    builder: (_) =>
        _GoalDialog(initial: initial, suggestedTitle: suggestedTitle),
  );
}

class _GoalDialog extends StatefulWidget {
  const _GoalDialog({this.initial, required this.suggestedTitle});

  final Tag? initial;
  final String suggestedTitle;

  @override
  State<_GoalDialog> createState() => _GoalDialogState();
}

class _GoalDialogState extends State<_GoalDialog> {
  final _title = TextEditingController();
  DateTime? _due;
  String? _titleError;

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    final title = initial?.title ?? widget.suggestedTitle;
    _title.value = TextEditingValue(
      text: title,
      selection: TextSelection.collapsed(offset: title.length),
    );
    if (initial == null) return;
    _due = initial.targetDate == null
        ? null
        : DateTime.tryParse(initial.targetDate!);
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  /// 保存按钮保持可点，点按之后统一校验；名称没写时把问题写在字段标题旁，
  /// 对话框不关闭。
  void _save() {
    final title = _title.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '请输入标签名称。' : null;
    });
    if (_titleError != null) return;
    Navigator.of(context).pop(GoalDraft(title: title, dueDate: _due));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: Text(_editing ? '修改标签' : '新建标签'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _title,
              onChange: (_) => setState(() => _titleError = null),
            ),
            label: ZhixinFieldLabel('标签名称', error: _titleError),
            hint: '例如，高等数学或极限与连续',
            error: fieldErrorMarker(_titleError),
          ),
          SizedBox(height: theme.space.gap),
          // 截止日期与新建事项、记忆的有效期共用同一套日期字段写法。
          ZhixinDueDateField(
            value: _due,
            onChanged: (value) => setState(() => _due = value),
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
