import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import 'navigation.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_toast.dart';
import '../shared/goal_dialog.dart';
import '../shared/failure_feedback.dart';
import '../shared/workspace_widgets.dart';

/// 多选标签页面：搜索、新建、常用与非常用分组，末尾列出未使用标签并可删除。
///
/// 返回完整的选择列表；直接关掉返回空。新建的标签由 [onCreate] 负责写库并返回
/// 带主键的标签，未使用标签只在 [onDelete] 返回 true 后从页面和选择中移除。
Future<List<Tag>?> showTagPicker(
  BuildContext context, {
  required List<Tag> tags,
  required List<Tag> selected,
  Set<String> unusedTagIds = const {},
  String title = '选择标签',
  String? subtitle,
  Future<Tag?> Function()? onCreate,
  Future<bool> Function(Tag tag)? onDelete,
}) {
  return showTaskPage<List<Tag>>(
    context: context,
    title: title,
    subtitle: subtitle,
    builder: (context) => _TagPickerBody(
      tags: tags,
      selected: selected,
      unusedTagIds: unusedTagIds,
      onCreate: onCreate,
      onDelete: onDelete,
    ),
  );
}

/// 读标签目录后打开多选页面；材料、讨论与题目的改标签入口共用。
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
        content: const Text('未被任何内容使用，删除后可撤销。'),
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
              next: retryNext,
            ),
          );
        }
        return false;
      }
    },
  );
}

class _TagPickerBody extends StatefulWidget {
  const _TagPickerBody({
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
  State<_TagPickerBody> createState() => _TagPickerBodyState();
}

class _TagPickerBodyState extends State<_TagPickerBody> {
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              if (_all.isNotEmpty)
                ZhixinSearchField(
                  key: const ValueKey('tag-picker-search'),
                  controller: _query,
                  hint: '按名称查找标签',
                  onChanged: (text) => setState(() => _keyword = text),
                  onCleared: () => setState(() => _keyword = ''),
                ),
              if (pinned.isNotEmpty) ...[
                const ZhixinSheetSection(title: '常用标签', first: false),
                GroupCard(
                  children: [for (final tag in pinned) _option(theme, tag)],
                ),
              ],
              if (loose.isNotEmpty) ...[
                const ZhixinSheetSection(title: '非常用标签'),
                GroupCard(
                  children: [for (final tag in loose) _option(theme, tag)],
                ),
              ],
              if (unused.isNotEmpty) ...[
                const ZhixinSheetSection(title: '未使用标签'),
                GroupCard(
                  children: [
                    for (final tag in unused)
                      _option(theme, tag, deletable: true),
                  ],
                ),
              ],
              if (empty &&
                  (_keyword.trim().isNotEmpty || widget.onCreate == null))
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
                SizedBox(height: theme.space.gap),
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
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(vertical: theme.space.sm),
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
    return Semantics(
      selected: selected,
      key: ValueKey('tag-picker-option-${tag.id}'),
      child: GroupRow(
        title: tag.title,
        subtitle: tag.targetDate == null ? null : '截止 ${tag.targetDate}',
        icon: tag.isPinned ? FLucideIcons.star : null,
        suffix: selected
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    FLucideIcons.check,
                    size: 20,
                    color: theme.colors.primary,
                  ),
                  ?delete,
                ],
              )
            : delete,
        onPress: () => _toggle(tag),
        chevron: false,
      ),
    );
  }
}
