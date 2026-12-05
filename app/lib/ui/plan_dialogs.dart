import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../domain/models/study.dart';
import '../domain/rules/text.dart';
import 'date_time_dialogs.dart';
import 'format.dart';
import 'goal_picker.dart';
import 'theme.dart';
import 'zhixin_dialog.dart';
import 'zhixin_select.dart';

/// 预计用时的下限与上限（分钟），与 `plan_item.est_minutes` 的 CHECK 一致。
///
/// 界面上限校验与库里的约束写同一个数：输入超范围时在对话框里说明，不让它落到
/// 数据库才报一句“事项没有创建”。
const int planItemMinutesMin = 5;
const int planItemMinutesMax = 240;

class ItemDraft {
  const ItemDraft({
    required this.title,
    this.goalId,
    this.note,
    this.dueAt,
    this.minutes,
  });

  final String title;
  final String? goalId;

  /// 一句话说明这次做什么、做到什么程度算完成。
  final String? note;
  final DateTime? dueAt;
  final int? minutes;
}

/// 新建或修改一项学习事项；[initial] 非空时按它预填，保存后由调用方整份写入。
class ItemDialog extends StatefulWidget {
  const ItemDialog({super.key, required this.goals, this.initial});

  final List<LearningGoal> goals;

  /// 要修改的事项；为空表示新建。
  final PlanItem? initial;

  @override
  State<ItemDialog> createState() => _ItemDialogState();
}

class _ItemDialogState extends State<ItemDialog> {
  final _title = TextEditingController();
  final _note = TextEditingController();
  final _minutes = TextEditingController();
  GoalChoice _goal = GoalChoice.unassigned;
  DateTime? _due;

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    if (initial == null) return;
    _title.text = initial.title;
    _note.text = initial.note ?? '';
    _minutes.text = initial.estMinutes?.toString() ?? '';
    _goal = GoalChoice(initial.goalId);
    _due = initial.dueAt;
  }

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    _minutes.dispose();
    super.dispose();
  }

  /// 归属选项：进行中的目标只写名称；事项原来归属的目标已经暂停或结束时，
  /// 在后面补一个状态，当前归属仍然看得见，也不会被误认为可以选的新目标。
  Map<GoalChoice, String> get _goalOptions => {
    GoalChoice.unassigned: goalUnassigned,
    for (final goal in widget.goals)
      GoalChoice(goal.id): goal.active
          ? goal.title
          : '${goal.title}（${goal.status.label}）',
  };

  /// 预计时长的输入问题；没有填写时为空。
  String? get _minutesError {
    final text = _minutes.text.trim();
    if (text.isEmpty) return null;
    final minutes = int.tryParse(text);
    if (minutes == null) return '预计时长要填整数分钟';
    if (minutes < planItemMinutesMin || minutes > planItemMinutesMax) {
      return '预计时长在 $planItemMinutesMin 到 $planItemMinutesMax 分钟之间';
    }
    return null;
  }

  bool get _canSave => _title.text.trim().isNotEmpty && _minutesError == null;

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
              onChange: (_) => setState(() {}),
            ),
            label: const Text('事项名称'),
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
          forui.FTextField(
            control: .managed(
              controller: _minutes,
              onChange: (_) => setState(() {}),
            ),
            keyboardType: TextInputType.number,
            label: const Text(
              '预计时长（分钟，可选，$planItemMinutesMin–$planItemMinutesMax）',
            ),
            error: switch (_minutesError) {
              final message? => Text(message),
              null => null,
            },
          ),
          SizedBox(height: theme.space.gap),
          // 截止日期与新建目标用同一套写法：选中之后回显日期，旁边可以清除。
          Row(
            children: [
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: () async {
                  final now = AppScope.of(context).timePolicy.now;
                  final today = DateTime(now.year, now.month, now.day);
                  // 修改已经过期的截止日期时，先停在原来的日期上，不能选到过去。
                  final picked = await showZhixinDatePicker(
                    context: context,
                    initialDate: _due ?? now,
                    firstDate: _due != null && _due!.isBefore(today)
                        ? _due!
                        : today,
                    lastDate: DateTime(now.year + 10, now.month, now.day),
                  );
                  if (context.mounted && picked != null) {
                    setState(() => _due = picked);
                  }
                },
                child: Text(_due == null ? '选择截止日期（可选）' : dateText(_due)),
              ),
              if (_due != null)
                forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => setState(() => _due = null),
                  child: const Text('清除日期'),
                ),
            ],
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        forui.FButton(
          mainAxisSize: MainAxisSize.min,
          onPress: _canSave
              ? () {
                  Navigator.of(context).pop(
                    ItemDraft(
                      title: _title.text.trim(),
                      goalId: _goal.goalId,
                      note: nullableText(_note.text),
                      dueAt: _due,
                      minutes: int.tryParse(_minutes.text.trim()),
                    ),
                  );
                }
              : null,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
