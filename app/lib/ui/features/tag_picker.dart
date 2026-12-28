import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/uuid_v5.dart' show normalizeKnowledgeTagName;
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import 'navigation.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_toast.dart';
import '../shared/goal_dialog.dart';
import '../shared/failure_feedback.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';

/// 确认后标签可能已在别处使用，此时仍保留在列表，只撤下删除入口。
typedef TagRemoval = ({bool removed, String? receiptId});

/// 多选标签页面：搜索、新建、常用与非常用分组，末尾列出未使用标签并可删除。
///
/// 返回完整的选择列表；直接关掉返回空。新建的标签由 [onCreate] 负责写库并返回
/// 带主键的标签。取消或写入失败时返回 null，保留原来的选择和查找词。
Future<List<Tag>?> showTagPicker(
  BuildContext context, {
  required List<Tag> tags,
  required List<Tag> selected,
  Set<String> unusedTagIds = const {},
  String title = '选择标签',
  String? subtitle,
  Future<Tag?> Function(String title)? onCreate,
  Future<TagRemoval?> Function(Tag tag)? onDelete,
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
  final version = scope.dataVersion.value;
  bool current() => scope.isCurrentData(version);
  final plan = scope.study.plan;
  final List<Tag> all;
  final Set<String> unused;
  try {
    final (tags, unusedIds) = await (plan.allTags(), plan.unusedTagIds()).wait;
    all = tags;
    unused = unusedIds;
  } catch (error, stack) {
    if (!context.mounted || !current()) return null;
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
  if (!context.mounted || !current()) return null;
  final picked = await showTagPicker(
    context,
    tags: all,
    selected: selected,
    unusedTagIds: unused,
    title: title,
    onCreate: (title) async {
      if (!context.mounted || !current()) return null;
      final draft = await showGoalDialog(context, suggestedTitle: title);
      if (draft == null || !context.mounted || !current()) return null;
      try {
        final created = await plan.createTag(
          title: draft.title,
          targetDate: draft.dueDate == null ? null : formatDate(draft.dueDate!),
        );
        if (!context.mounted || !current()) return null;
        if (!created.result.changed) {
          final existing = await plan.tagById(created.id);
          if (!context.mounted || !current()) return null;
          showToast(
            context,
            existing == null
                ? '标签已变化，请重新选择'
                : '已选中已有的「${existing.title}」，原有设置不变',
          );
          return existing;
        }
        return Tag(
          id: created.id,
          title: draft.title.trim(),
          targetDate: draft.dueDate == null ? null : formatDate(draft.dueDate!),
        );
      } catch (error, stack) {
        if (context.mounted && current()) {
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
      if (!context.mounted || !current()) return null;
      final confirmed = await confirmZhixin(
        context: context,
        title: '删除标签「${tag.title}」',
        content: const Text('未被任何内容使用，删除后可撤销。'),
        confirmLabel: '删除',
        destructive: true,
      );
      if (!confirmed || !context.mounted || !current()) return null;
      try {
        final result = await plan.deleteGoal(tag.id, onlyIfUnused: true);
        if (!context.mounted || !current()) return null;
        if (!result.changed && await plan.tagById(tag.id) != null) {
          if (!context.mounted || !current()) return null;
          showToast(context, result.skippedReason ?? '标签已变化，未删除');
          return (removed: false, receiptId: null);
        }
        // 已被别处删除时也不再保留这条旧选项。
        return current() ? (removed: true, receiptId: result.receiptId) : null;
      } catch (error, stack) {
        if (context.mounted && current()) {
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
        return null;
      }
    },
  );
  return current() ? picked : null;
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
  final Future<Tag?> Function(String title)? onCreate;
  final Future<TagRemoval?> Function(Tag tag)? onDelete;

  @override
  State<_TagPickerBody> createState() => _TagPickerBodyState();
}

class _TagPickerBodyState extends State<_TagPickerBody> {
  final _query = TextEditingController();
  late final List<Tag> _all = [...widget.tags];
  late final Set<String> _unused = {...widget.unusedTagIds};
  late final Set<String> _selected = {for (final tag in widget.selected) tag.id}
    ..retainAll(_all.map((tag) => tag.id));
  String _keyword = '';
  bool _busy = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _filter(String text) {
    final term = normalizeKnowledgeTagName(text);
    if (term != _keyword) setState(() => _keyword = term);
  }

  void _toggle(Tag tag) {
    setState(() {
      if (!_selected.remove(tag.id)) _selected.add(tag.id);
    });
  }

  Future<void> _create() async {
    final onCreate = widget.onCreate;
    if (onCreate == null || _busy) return;
    setState(() => _busy = true);
    try {
      final tag = await onCreate(_query.text.trim());
      if (tag == null || !mounted) return;
      setState(() {
        final index = _all.indexWhere((item) => item.id == tag.id);
        if (index == -1) {
          _all.add(tag);
        } else {
          _all[index] = tag;
        }
        _selected.add(tag.id);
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
      final result = await onDelete(tag);
      if (!mounted || result == null) return;
      if (!result.removed) {
        setState(() => _unused.remove(tag.id));
        return;
      }
      final index = _all.indexOf(tag);
      final wasSelected = _selected.contains(tag.id);
      setState(() {
        _all.remove(tag);
        _selected.remove(tag.id);
      });
      if (result.receiptId case final receipt?) {
        showUndoToast(
          context,
          '已删除标签「${tag.title}」',
          receipt,
          onUndone: () {
            if (!mounted || _all.any((t) => t.id == tag.id)) return;
            setState(() {
              _all.insert(index.clamp(0, _all.length), tag);
              if (wasSelected) _selected.add(tag.id);
            });
          },
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final pinned = <Tag>[];
    final loose = <Tag>[];
    final unused = <Tag>[];
    for (final tag in _all) {
      if (_keyword.isNotEmpty &&
          !normalizeKnowledgeTagName(tag.title).contains(_keyword)) {
        continue;
      }
      final group = _unused.contains(tag.id)
          ? unused
          : tag.isPinned
          ? pinned
          : loose;
      group.add(tag);
    }
    final empty = pinned.isEmpty && loose.isEmpty && unused.isEmpty;
    final compactCreate = widget.onCreate != null && _all.length > 8 && !empty;
    Widget group(String title, List<Tag> tags, {bool deletable = false}) =>
        SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(
              child: ZhixinSheetSection(title: title, first: false),
            ),
            SliverGroupCard(
              itemCount: tags.length,
              itemBuilder: (context, index) =>
                  _option(theme, tags[index], deletable: deletable),
            ),
          ],
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CustomScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              if (_all.isNotEmpty || _query.text.isNotEmpty)
                SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Expanded(
                        child: ZhixinSearchField(
                          key: const ValueKey('tag-picker-search'),
                          controller: _query,
                          hint: '按名称查找标签',
                          onChanged: _filter,
                          onCleared: () => _filter(''),
                        ),
                      ),
                      if (compactCreate)
                        IconButton(
                          key: const ValueKey('tag-picker-create'),
                          tooltip: '新建标签',
                          icon: const Icon(FLucideIcons.plus),
                          onPressed: _busy ? null : _create,
                        ),
                    ],
                  ),
                ),
              if (pinned.isNotEmpty) group('常用标签', pinned),
              if (loose.isNotEmpty) group('非常用标签', loose),
              if (unused.isNotEmpty) group('未使用标签', unused, deletable: true),
              if (empty && (_keyword.isNotEmpty || widget.onCreate == null))
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: theme.space.lg),
                    child: Text(
                      _keyword.isEmpty ? '还没有标签' : '没有找到匹配的标签',
                      textAlign: TextAlign.center,
                      style: theme.text.bodyMedium.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              if (widget.onCreate != null && !compactCreate)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(top: theme.space.gap),
                    child: GroupCard(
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
                  ),
                ),
            ],
          ),
        ),
        ZhixinToastClearance(
          ridesAboveKeyboard: true,
          includesBottomPadding: false,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: theme.space.sm),
            child: forui.FButton(
              key: const ValueKey('tag-picker-save'),
              onPress: _busy
                  ? null
                  : () => Navigator.of(context).pop([
                      for (final tag in _all)
                        if (_selected.contains(tag.id)) tag,
                    ]),
              child: Text('保存（已选 ${_selected.length} 个）'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _option(ZhixinTheme theme, Tag tag, {bool deletable = false}) {
    final selected = _selected.contains(tag.id);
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
