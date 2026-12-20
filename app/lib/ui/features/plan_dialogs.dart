import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/study.dart';
import '../../domain/rules/text.dart';
import '../shared/goal_picker.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_select.dart';

class ItemDraft {
  const ItemDraft({required this.title, this.goalId, this.note, this.dueAt});

  final String title;
  final String? goalId;

  /// 一句话说明这次做什么、做到什么程度算完成。
  final String? note;
  final DateTime? dueAt;
}

/// 新建或修改一项学习事项；[initial] 非空时按它预填，保存后由调用方整份写入。
class ItemDialog extends StatefulWidget {
  const ItemDialog({
    super.key,
    required this.goals,
    this.initial,
    this.suggestedTitle,
    this.initialGoalId,
  });

  final List<LearningGoal> goals;

  /// 要修改的事项；为空表示新建。
  final PlanItem? initial;
  final String? suggestedTitle;

  /// 新建时的默认目标。
  final String? initialGoalId;

  @override
  State<ItemDialog> createState() => _ItemDialogState();
}

class _ItemDialogState extends State<ItemDialog> {
  final _title = TextEditingController();
  final _note = TextEditingController();
  GoalChoice _goal = GoalChoice.unassigned;
  DateTime? _due;
  String? _titleError;

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _title.text = initial?.title ?? widget.suggestedTitle ?? '';
    if (initial == null) {
      final goalId = widget.initialGoalId;
      if (goalId != null &&
          widget.goals.any((goal) => goal.id == goalId && goal.active)) {
        _goal = GoalChoice(goalId);
      }
      return;
    }
    _note.text = initial.note;
    _goal = GoalChoice(initial.goalId);
    _due = initial.dueAt;
  }

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  /// 归属选项：保留无归属与全部未删除的目标。
  Map<GoalChoice, String> get _goalOptions => {
    GoalChoice.unassigned: goalUnassigned,
    for (final goal in widget.goals) GoalChoice(goal.id): goal.title,
  };

  /// 保存按钮保持可点，点按之后统一校验；名称没写时把问题写在字段下方。
  void _save() {
    final title = _title.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '先写一个事项名称再保存。' : null;
    });
    if (_titleError != null) return;
    Navigator.of(context).pop(
      ItemDraft(
        title: title,
        goalId: _goal.goalId,
        note: nullableText(_note.text),
        dueAt: _due,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: Text(_editing ? '修改学习事项' : '新建学习事项'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _title,
              onChange: (_) => setState(() => _titleError = null),
            ),
            label: const Text('事项名称'),
            error: _titleError == null ? null : Text(_titleError!),
          ),
          SizedBox(height: theme.space.gap),
          ZhixinSelect<GoalChoice>(
            value: _goal,
            label: goalSelectLabel,
            options: _goalOptions,
            onChange: (value) =>
                setState(() => _goal = value ?? GoalChoice.unassigned),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(controller: _note),
            minLines: 1,
            maxLines: 3,
            label: const Text('说明（可选）'),
            hint: '合上笔记重做第 8 题，写清放缩依据',
          ),
          SizedBox(height: theme.space.gap),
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
