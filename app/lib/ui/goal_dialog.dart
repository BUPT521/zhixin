import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../domain/models/study.dart';
import '../domain/rules/text.dart';
import 'date_time_dialogs.dart';
import 'format.dart';
import 'theme.dart';
import 'zhixin_dialog.dart';
import 'zhixin_form.dart';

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
    _scope.text = initial.scopeText ?? '';
    _due = initial.dueDate == null ? null : DateTime.tryParse(initial.dueDate!);
  }

  @override
  void dispose() {
    _title.dispose();
    _scope.dispose();
    super.dispose();
  }

  Future<void> _pickDue() async {
    final now = AppScope.of(context).timePolicy.now;
    final today = DateTime(now.year, now.month, now.day);
    // 修改已经过期的截止日期时，先停在原来的日期上，不能选到过去。
    final picked = await showZhixinDatePicker(
      context: context,
      initialDate: _due ?? now,
      firstDate: _due != null && _due!.isBefore(today) ? _due! : today,
      lastDate: DateTime(now.year + 10, now.month, now.day),
    );
    if (mounted && picked != null) setState(() => _due = picked);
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
          ZhixinDateField(
            label: '截止日期（可选）',
            text: _due == null ? '选择日期' : dateText(_due),
            onPressed: _pickDue,
            onCleared: _due == null ? null : () => setState(() => _due = null),
            clearLabel: '清除日期',
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        forui.FButton(
          mainAxisSize: MainAxisSize.min,
          onPress: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
