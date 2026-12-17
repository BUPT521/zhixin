import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/study.dart';
import '../../domain/rules/text.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';

/// 新建或修改目标的一次输入。
class GoalDraft {
  const GoalDraft({required this.title, this.scope, this.dueDate});

  final String title;
  final String? scope;
  final DateTime? dueDate;
}

/// 创建目标时不改变其他目标的状态；[initial] 非空时按它预填，保存后整份写入。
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
  final _scope = TextEditingController();
  DateTime? _due;
  String? _titleError;

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    if (initial == null) return;
    _title.text = initial.title;
    _scope.text = initial.description;
    _due = initial.targetDate == null
        ? null
        : DateTime.tryParse(initial.targetDate!);
  }

  @override
  void dispose() {
    _title.dispose();
    _scope.dispose();
    super.dispose();
  }

  /// 保存按钮保持可点，点按之后统一校验；名称没写时把问题写在字段下方，
  /// 对话框不关闭。
  void _save() {
    final title = _title.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '先写一个目标名称再保存。' : null;
    });
    if (_titleError != null) return;
    Navigator.of(context).pop(
      GoalDraft(title: title, scope: nullableText(_scope.text), dueDate: _due),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: Text(_editing ? '修改学习目标' : '新建学习目标'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _title,
              onChange: (_) => setState(() => _titleError = null),
            ),
            label: const Text('目标名称'),
            hint: '周五前完成极限章节作业',
            error: _titleError == null ? null : Text(_titleError!),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(controller: _scope),
            label: const Text('相关材料范围（可选）'),
            hint: '教材第 8 章',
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
