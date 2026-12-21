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
  LearningGoal? initial,
}) {
  return showZhixinDialog<GoalDraft>(
    context: context,
    builder: (_) => _GoalDialog(initial: initial),
  );
}

class _GoalDialog extends StatefulWidget {
  const _GoalDialog({this.initial});

  final LearningGoal? initial;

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
    if (initial == null) return;
    _title.text = initial.title;
    _due = initial.targetDate == null
        ? null
        : DateTime.tryParse(initial.targetDate!);
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  /// 保存按钮保持可点，点按之后统一校验；名称没写时把问题写在字段下方，
  /// 对话框不关闭。
  void _save() {
    final title = _title.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '先写一个标签名称再保存。' : null;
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
            label: const Text('标签名称'),
            hint: '期中前过完极限与连续',
            error: _titleError == null ? null : Text(_titleError!),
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
