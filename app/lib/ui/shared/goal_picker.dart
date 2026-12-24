import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_toast.dart';
import 'goal_dialog.dart';
import 'failure_feedback.dart';
import 'workspace_widgets.dart';

/// 没有归属时的统一写法；00 与 02 文档都写“无归属”，界面不再写“单独记录”。
const goalUnassigned = '无归属';

/// 归属的标签已经删除时的统一写法。
const goalDeleted = '标签已删除';

/// 表单里选择归属时的标签；选项本身见 [goalChoiceOptionsFrom]。
const goalSelectLabel = '标签（可选）';

/// 一条内容归属的标签名称：没有归属、标签已删除与正常三种情况各一句。
///
/// 记录页、安排页、两个查找页与材料页原先各写一份，同一个已经删除的标签会读出
/// “标签已删除”与“已删除的标签”两种说法，材料页还把它当成“无归属”。名称只从
/// 这里取，页面不再自己拼。
String goalNameOf(Iterable<Tag> goals, String? goalId) {
  if (goalId == null) return goalUnassigned;
  for (final goal in goals) {
    if (goal.id == goalId) return goal.title;
  }
  return goalDeleted;
}

/// 一条内容在标签胶囊上的写法：正常标签是“标签：名称”，没有归属与已经
/// 删除各用 [goalNameOf] 给的那一句，不再在前面重复“标签：”。
String goalTagLabel(Iterable<Tag> goals, String? goalId) {
  final name = goalNameOf(goals, goalId);
  return name == goalUnassigned || name == goalDeleted ? name : '标签：$name';
}

/// 一次明确的归属选择；`goalId` 为空表示不归属任何标签。
///
/// 选择器、下拉与提交都用这一个容器，页面不再各自用 0 当哨兵。
class GoalChoice {
  const GoalChoice(this.goalId);

  /// 不归属任何标签。
  static const unassigned = GoalChoice(null);

  final String? goalId;

  @override
  bool operator ==(Object other) =>
      other is GoalChoice && other.goalId == goalId;

  @override
  int get hashCode => goalId.hashCode;
}

/// 材料导入等处只缓存标签的编号、名称与是否有效，选项只列仍然有效的标签。
Map<GoalChoice, String> goalChoiceOptionsFrom(
  Iterable<({String id, String title, bool active})> goals,
) => {
  GoalChoice.unassigned: goalUnassigned,
  for (final goal in goals)
    if (goal.active) GoalChoice(goal.id): goal.title,
};

/// 让用户选择这次内容的归属；列表里始终保留“无归属”。
///
/// 返回空表示没有选择、直接关掉，调用方不写入任何归属。这一种单选入口只留给
/// 导入与新建表单的默认标签；材料、讨论与题目的改标签入口用 [showTagPicker]。
Future<GoalChoice?> showGoalChoice(
  BuildContext context, {
  required List<Tag> goals,
  String? initialGoalId,
  String title = '选择标签',
  String note = '可选择标签，也可只把内容保存在本机。',
}) {
  return showZhixinSheet<GoalChoice>(
    context: context,
    title: title,
    subtitle: note,
    detents: standardSheetDetents,
    builder: (context) {
      return ZhixinSheetList(
        children: [
          GroupCard(
            children: [
              ZhixinSheetOption(
                title: goalUnassigned,
                subtitle: '独立问题与讨论可直接回答和继续',
                selected: initialGoalId == null,
                onPress: () => Navigator.of(context).pop(GoalChoice.unassigned),
              ),
              for (final goal in goals)
                ZhixinSheetOption(
                  title: goal.title,
                  subtitle: goal.targetDate == null
                      ? null
                      : '截止 ${goal.targetDate}',
                  selected: initialGoalId == goal.id,
                  onPress: () => Navigator.of(context).pop(GoalChoice(goal.id)),
                ),
            ],
          ),
        ],
      );
    },
  );
}

/// 多选标签面板：搜索、新建、常用与非常用分组，末尾列出未使用标签并可删除。
///
/// 返回完整的选择列表；直接关掉返回空。新建的标签由 [onCreate] 负责写库并返回
/// 带主键的标签，未使用标签只在 [onDelete] 返回 true 后从面板和选择中移除。
Future<List<Tag>?> showTagPicker(
  BuildContext context, {
  required List<Tag> tags,
  required List<Tag> selected,
  Set<String> unusedTagIds = const {},
  String title = '选择标签',
  String subtitle = '可多选；常用标签会出现在学习库筛选条上。',
  Future<Tag?> Function()? onCreate,
  Future<bool> Function(Tag tag)? onDelete,
}) {
  return showZhixinSheet<List<Tag>>(
    context: context,
    title: title,
    subtitle: subtitle,
    detents: largeSheetDetents,
    // 多选面板同时显示搜索、分组和保存操作，打开时优先展示可选标签。
    initialDetent: largeSheetDetents.last,
    builder: (context) => _TagPickerSheet(
      tags: tags,
      selected: selected,
      unusedTagIds: unusedTagIds,
      onCreate: onCreate,
      onDelete: onDelete,
    ),
  );
}

/// 读标签目录后打开多选面板；材料、讨论与题目的改标签入口共用。
Future<List<Tag>?> showTagPickerFor(
  BuildContext context, {
  required List<Tag> selected,
  String title = '选择标签',
}) async {
  final scope = AppScope.of(context);
  final List<Tag> all;
  final Set<String> unused;
  try {
    final (tags, unusedIds) = await (
      scope.study.plan.allTags(),
      scope.study.plan.unusedTagIds(),
    ).wait;
    all = tags;
    unused = unusedIds;
  } catch (error, stack) {
    if (!context.mounted) return null;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '读取标签列表',
        kind: 'tag_picker_read',
        kept: '已有标签没有改动',
        next: retryNext,
      ),
    );
    return null;
  }
  if (!context.mounted) return null;
  final plan = scope.study.plan;
  return showTagPicker(
    context,
    tags: all,
    selected: selected,
    unusedTagIds: unused,
    title: title,
    onCreate: () async {
      final draft = await showGoalDialog(context);
      if (draft == null) return null;
      try {
        final created = await plan.createTag(
          title: draft.title,
          targetDate: draft.dueDate == null ? null : formatDate(draft.dueDate!),
        );
        return Tag(
          id: created.id,
          title: draft.title.trim(),
          targetDate: draft.dueDate == null ? null : formatDate(draft.dueDate!),
        );
      } catch (error, stack) {
        if (context.mounted) {
          showToast(
            context,
            describeFailure(
              context,
              error,
              stack,
              action: '新建标签',
              kind: 'tag_picker_create',
              kept: '标签没有创建，已有标签没有改动',
              next: retryNext,
            ),
          );
        }
        return null;
      }
    },
    onDelete: (tag) async {
      final confirmed = await confirmZhixin(
        context: context,
        title: '删除标签「${tag.title}」',
        content: const Text('这个标签没有被任何材料、讨论或题目使用。删除后可以撤销。'),
        confirmLabel: '删除',
        destructive: true,
      );
      if (!confirmed) return false;
      try {
        await plan.deleteGoal(tag.id);
        // 已被别处删除时也不再保留这条旧选项。
        return true;
      } catch (error, stack) {
        if (context.mounted) {
          showToast(
            context,
            describeFailure(
              context,
              error,
              stack,
              action: '删除标签',
              kind: 'tag_picker_delete',
              kept: '标签与已有内容都还在',
              next: retryNext,
            ),
          );
        }
        return false;
      }
    },
  );
}

class _TagPickerSheet extends StatefulWidget {
  const _TagPickerSheet({
    required this.tags,
    required this.selected,
    required this.unusedTagIds,
    this.onCreate,
    this.onDelete,
  });

  final List<Tag> tags;
  final List<Tag> selected;
  final Set<String> unusedTagIds;
  final Future<Tag?> Function()? onCreate;
  final Future<bool> Function(Tag tag)? onDelete;

  @override
  State<_TagPickerSheet> createState() => _TagPickerSheetState();
}

class _TagPickerSheetState extends State<_TagPickerSheet> {
  final _query = TextEditingController();
  late final List<Tag> _all = [...widget.tags];
  late final Map<String, Tag> _selected = {
    for (final tag in widget.selected) tag.id: tag,
  };
  String _keyword = '';
  bool _busy = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  bool _matches(Tag tag) {
    final keyword = _keyword.trim().toLowerCase();
    if (keyword.isEmpty) return true;
    return tag.title.toLowerCase().contains(keyword);
  }

  void _toggle(Tag tag) {
    setState(() {
      if (_selected.remove(tag.id) == null) _selected[tag.id] = tag;
    });
  }

  Future<void> _create() async {
    final onCreate = widget.onCreate;
    if (onCreate == null || _busy) return;
    setState(() => _busy = true);
    try {
      final tag = await onCreate();
      if (tag == null || !mounted) return;
      setState(() {
        _all.add(tag);
        _selected[tag.id] = tag;
        _keyword = '';
        _query.clear();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(Tag tag) async {
    final onDelete = widget.onDelete;
    if (onDelete == null || _busy) return;
    setState(() => _busy = true);
    try {
      final deleted = await onDelete(tag);
      if (!mounted || !deleted) return;
      setState(() {
        _all.removeWhere((item) => item.id == tag.id);
        _selected.remove(tag.id);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final pinned = [
      for (final tag in _all)
        if (tag.isPinned &&
            !widget.unusedTagIds.contains(tag.id) &&
            _matches(tag))
          tag,
    ];
    final loose = [
      for (final tag in _all)
        if (!tag.isPinned &&
            !widget.unusedTagIds.contains(tag.id) &&
            _matches(tag))
          tag,
    ];
    final unused = [
      for (final tag in _all)
        if (widget.unusedTagIds.contains(tag.id) && _matches(tag)) tag,
    ];
    final empty = pinned.isEmpty && loose.isEmpty && unused.isEmpty;
    return ZhixinSheetList(
      children: [
        ZhixinSearchField(
          key: const ValueKey('tag-picker-search'),
          controller: _query,
          hint: '按名称查找标签',
          onChanged: (text) => setState(() => _keyword = text),
          onCleared: () => setState(() => _keyword = ''),
        ),
        if (pinned.isNotEmpty) ...[
          const ZhixinSheetSection(title: '常用标签', first: false),
          GroupCard(children: [for (final tag in pinned) _option(theme, tag)]),
        ],
        if (loose.isNotEmpty) ...[
          const ZhixinSheetSection(title: '非常用标签'),
          GroupCard(children: [for (final tag in loose) _option(theme, tag)]),
        ],
        if (unused.isNotEmpty) ...[
          const ZhixinSheetSection(
            title: '未使用标签',
            description: '没有被任何材料、讨论或题目使用，可以删除。',
          ),
          GroupCard(
            children: [
              for (final tag in unused) _option(theme, tag, deletable: true),
            ],
          ),
        ],
        if (empty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: theme.space.lg),
            child: Text(
              _keyword.trim().isEmpty ? '还没有标签' : '没有找到匹配的标签',
              textAlign: TextAlign.center,
              style: theme.text.bodyMedium.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
        if (widget.onCreate != null) ...[
          const ZhixinSheetSection(title: '新建'),
          GroupCard(
            children: [
              GroupRow(
                key: const ValueKey('tag-picker-create'),
                icon: FLucideIcons.plus,
                title: '新建标签',
                onPress: _busy ? null : () => unawaited(_create()),
                chevron: false,
              ),
            ],
          ),
        ],
        Padding(
          padding: EdgeInsets.only(top: theme.space.lg),
          child: forui.FButton(
            key: const ValueKey('tag-picker-save'),
            onPress: _busy
                ? null
                : () => Navigator.of(context).pop([
                    for (final tag in _all)
                      if (_selected.containsKey(tag.id)) _selected[tag.id]!,
                  ]),
            child: Text('保存（已选 ${_selected.length} 个）'),
          ),
        ),
      ],
    );
  }

  Widget _option(ZhixinTheme theme, Tag tag, {bool deletable = false}) {
    final selected = _selected.containsKey(tag.id);
    final delete = deletable && widget.onDelete != null
        ? IconButton(
            key: ValueKey('tag-picker-delete-${tag.id}'),
            tooltip: '删除标签',
            onPressed: _busy ? null : () => unawaited(_delete(tag)),
            icon: Icon(
              FLucideIcons.trash2,
              size: 18,
              color: theme.colors.onSurfaceVariant,
            ),
          )
        : null;
    return GroupRow(
      key: ValueKey('tag-picker-option-${tag.id}'),
      title: tag.title,
      subtitle: tag.targetDate == null ? null : '截止 ${tag.targetDate}',
      icon: tag.isPinned ? FLucideIcons.star : null,
      suffix:
          delete ??
          (selected
              ? Icon(FLucideIcons.check, size: 20, color: theme.colors.primary)
              : null),
      onPress: () => _toggle(tag),
      chevron: false,
    );
  }
}
