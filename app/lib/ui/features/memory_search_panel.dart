import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/memory_service.dart';
import '../../application/paged_result.dart';
import '../../domain/models/memory.dart';
import '../../domain/models/zhixin_link.dart';
import '../shared/copy.dart';
import '../shared/format.dart';
import 'memory_actions.dart';
import 'memory_filter_sheet.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_panel_shell.dart';
import '../shared/search_result_widgets.dart';
import '../shared/search_state.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_menu.dart';

/// 记忆查找：按正文、置顶常驻与删除状态筛选，只查本机。
///
/// 结果沿用记忆页的修改、删除与恢复入口；外框、预览状态与筛选胶囊由
/// [SearchPanelShell] 统一渲染。
class MemorySearchPanel extends StatefulWidget {
  const MemorySearchPanel({super.key, this.input, this.preview, this.filter});

  final SearchInput? input;
  final SearchPreview? preview;

  /// 记忆筛选条件；上提到查找页后，在“全部”与单范围之间切换仍保留。
  final ValueNotifier<MemoryFilterChoice>? filter;

  @override
  State<MemorySearchPanel> createState() => _MemorySearchPanelState();
}

class _MemorySearchPanelState extends State<MemorySearchPanel> {
  late final _input = widget.input ?? SearchInput(text: widget.preview?.query);
  TextEditingController get _query => _input.controller;
  FocusNode get _searchFocus => _input.focus;
  final ScrollController _scroll = ScrollController();

  late final SearchState<Memory> _matches = SearchState<Memory>(
    pageSize: widget.preview == null ? kSearchPageSize : searchPreviewSize,
  );

  late final ValueNotifier<MemoryFilterChoice> _filter =
      widget.filter ?? ValueNotifier((onlyPinned: false, onlyDeleted: false));
  bool get _onlyPinned => _filter.value.onlyPinned;
  bool get _onlyDeleted => _filter.value.onlyDeleted;

  /// 讨论来源的记忆要写出来源讨论的标题；来源编号是消息标识，按它缓存读到的名字。
  final Map<String, String> _sourceTitles = {};

  String? _notice;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _matches.addListener(_onSearchChanged);
    _filter.addListener(_onFilterChanged);
    if (widget.preview != null) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => focusSearchAfterTransition(context, _searchFocus),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_search());
  }

  @override
  void dispose() {
    _matches.removeListener(_onSearchChanged);
    _filter.removeListener(_onFilterChanged);
    if (widget.filter == null) _filter.dispose();
    _matches.dispose();
    if (widget.input == null) _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (!mounted) return;
    if (!_matches.isFailed && !_matches.loadMoreFailed) _notice = null;
    publishSearchPreview(
      widget.preview,
      _matches,
      settled: _matches.isFailed || _matches.page != null,
    );
    setState(() {});
  }

  void _onFilterChanged() {
    if (!mounted) return;
    _matches.clear();
    unawaited(_search());
  }

  Future<void> _loadSourceTitles(List<Memory> memories) async {
    final links = <String, ZhixinLink>{};
    for (final memory in memories) {
      final link = memory.link;
      if (link != null &&
          link.kind == ZhixinLinkKind.conversation &&
          !_sourceTitles.containsKey(link.id)) {
        links[link.id] = link;
      }
    }
    if (links.isEmpty) return;
    final discussion = AppScope.of(context).chat.discussion;
    for (final entry in links.entries) {
      try {
        final record = await discussion.conversationOfLink(entry.value);
        _sourceTitles[entry.key] = record?.displayTitle ?? '';
      } catch (_) {
        _sourceTitles[entry.key] = '';
      }
    }
  }

  MemorySearchQuery get _queryCondition => MemorySearchQuery(
    text: _query.text,
    onlyPinned: _onlyPinned,
    onlyDeleted: _onlyDeleted,
  );

  SearchPage<Memory> _pageFetcher(MemorySearchQuery query) {
    return (offset) async {
      final loadingMore = _matches.loadingMore;
      try {
        final page = await AppScope.of(context).memory.edit
            .search(query, offset: offset, pageSize: _matches.pageSize);
        if (page.items.isNotEmpty) await _loadSourceTitles(page.items);
        return page;
      } catch (error, stack) {
        if (mounted && query == _queryCondition) {
          _notice = describeSearchFailure(
            context,
            error,
            stack,
            action: '查找记忆',
            kind: 'memory_search',
            kept: '已经保存的记忆没有改动',
            loadingMore: loadingMore,
          );
        }
        rethrow;
      }
    };
  }

  Future<void> _search() async {
    final query = _queryCondition;
    await _matches.refresh(
      active: true,
      query: query,
      fetch: _pageFetcher(query),
    );
  }

  void _onTextChanged(String _) {
    final query = _queryCondition;
    _matches.onQueryChanged(
      active: true,
      query: query,
      fetch: _pageFetcher(query),
    );
  }

  void _resetFilters() {
    _query.clear();
    _filter.value = (onlyPinned: false, onlyDeleted: false);
  }

  void _clearFilters() {
    if (!_filtersActive) return;
    _filter.value = (onlyPinned: false, onlyDeleted: false);
  }

  bool get _filtersActive => _onlyPinned || _onlyDeleted;

  String get _filterSummary =>
      [if (_onlyPinned) '仅置顶常驻', if (_onlyDeleted) '仅已删除'].join(' · ');

  Future<void> _openFilterSheet() => showMemoryFilterSheet(
    context,
    onlyPinned: _onlyPinned,
    onlyDeleted: _onlyDeleted,
    onSelected: (choice) {
      if (_onlyPinned == choice.onlyPinned &&
          _onlyDeleted == choice.onlyDeleted) {
        return;
      }
      _filter.value = choice;
    },
  );

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final query = _queryCondition;
    final page = _matches.page;
    return SearchPanelShell<Memory>(
      range: SearchRange.memory,
      searchFieldKey: const ValueKey('memory-search-field'),
      filterButtonKey: const ValueKey('memory-search-filter-entry'),
      filterLabel: '置顶与状态',
      input: _input,
      hint: '搜索记忆正文',
      scroll: _scroll,
      state: _matches,
      preview: widget.preview,
      notice: _notice,
      onRetry: _search,
      onChanged: _onTextChanged,
      onSubmitted: (_) => _search(),
      onCleared: _search,
      filtersActive: _filtersActive,
      filterSummary: _filterSummary,
      onOpenFilter: _openFilterSheet,
      onClearFilter: _clearFilters,
      loadingPadding: EdgeInsets.zero,
      entry: const EmptyCard(
        icon: FLucideIcons.search,
        title: '输入要查找的文字',
        description: '可以按正文关键词、置顶与状态查找；查找只在本机完成，不调用模型。',
      ),
      empty: (context) {
        final keyword = query.text.trim();
        if (keyword.isEmpty) {
          if (query.isDefault) {
            return EmptyCard(
              icon: FLucideIcons.brain,
              title: emptyMemory,
              description: memoryEmptyDescription,
            );
          }
          return EmptyCard.filtered(
            title: '没有找到符合条件的记忆',
            description: '可以换一个关键词，或清除筛选后查看有效与已过期的记忆。',
            onClear: _resetFilters,
          );
        }
        return SearchEmptyState(
          message: '${SearchRange.memory.label}里没有找到‘$keyword’',
          description: _filtersActive
              ? '当前筛选：$_filterSummary。可以清除筛选再试。'
              : '可以换一个关键词再试。',
          action: _filtersActive
              ? forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: _clearFilters,
                  child: const Text('清除筛选'),
                )
              : null,
        );
      },
      leading: page == null
          ? null
          : Padding(
              padding: EdgeInsets.only(
                bottom: query.isDefault ? theme.space.sm : theme.space.xs,
              ),
              child: Text(
                query.isDefault
                    ? '没有输入关键词，先列出有效与已过期的记忆；输入关键词或选择筛选可以缩小范围。'
                    : '共 ${page.total ?? page.length} 条命中',
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
      itemBuilder: (context, memory, index) =>
          _memoryTile(context, memory, query: query.text),
    );
  }

  Widget _memoryTile(
    BuildContext context,
    Memory memory, {
    required String query,
  }) {
    final theme = context.zhixin;
    final now = AppScope.of(context).timePolicy.now;
    final expired = memory.active && !memory.isValidAt(now);
    final label = _snippet(memory.content, query);
    final validLine = '有效期：${memory.validLabel}';
    final sourceLine = _sourceText(memory);
    Future<void> run(Future<bool> Function() action) async {
      final changed = await action();
      if (!changed || !context.mounted) return;
      await _search();
    }

    void restore() =>
        run(() => restoreMemory(context, memory, reload: _search));
    void edit() => run(() => editMemory(context, memory, reload: _search));
    void remove() => run(() => deleteMemory(context, memory, reload: _search));
    final canRestore = memory.deleted || expired;
    return ZhixinInteractiveRow(
      rowKey: ValueKey('memory-search-row-${memory.id}'),
      previewTitle: memory.content,
      previewSubtitle: validLine,
      clipRadius: BorderRadius.zero,
      leadingSwipe: ZhixinSwipeAction(
        label: canRestore ? '恢复' : '修改',
        icon: canRestore ? FLucideIcons.rotateCcw : FLucideIcons.pencil,
        onTriggered: canRestore ? restore : edit,
      ),
      trailingSwipe: memory.deleted
          ? null
          : ZhixinSwipeAction(
              label: '删除',
              icon: FLucideIcons.trash2,
              destructive: true,
              onTriggered: remove,
            ),
      contextActions: [
        if (canRestore)
          ZhixinContextAction(
            label: memory.deleted ? '恢复记忆' : '恢复（延长有效期）',
            icon: FLucideIcons.rotateCcw,
            onSelected: restore,
          ),
        if (!memory.deleted)
          ZhixinContextAction(
            label: '修改',
            icon: FLucideIcons.pencil,
            onSelected: edit,
          ),
        if (!memory.deleted)
          ZhixinContextAction(
            label: '删除',
            icon: FLucideIcons.trash2,
            destructive: true,
            onSelected: remove,
          ),
      ],
      child: SearchResultRow(
        key: ValueKey('memory-search-row-${memory.id}'),
        title: SearchHighlightText(label, query: query, maxLines: 3),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (memory.isPinned)
                  const StatusTag('置顶', tone: TagTone.accent, animated: false),
                StatusTag(
                  memory.sourceLabel,
                  tone: memory.hasLink ? TagTone.attention : TagTone.neutral,
                ),
                if (memory.deleted)
                  const StatusTag('已删除', tone: TagTone.muted, animated: false)
                else if (expired)
                  const StatusTag('已过期', tone: TagTone.muted, animated: false),
              ],
            ),
            if (sourceLine.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                sourceLine,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 2),
            Text(
              validLine,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        trailing: moreMenu(
          label: '更多记忆操作',
          items: [
            if (canRestore)
              ZhixinMenuItem(
                label: memory.deleted ? '恢复记忆' : '恢复（延长有效期）',
                onSelected: restore,
              ),
            if (!memory.deleted) ...[
              ZhixinMenuItem(label: '修改', onSelected: edit),
              ZhixinMenuItem(label: '删除', onSelected: remove),
            ],
          ],
        ),
        onTap: memory.deleted ? restore : edit,
      ),
    );
  }

  String _sourceText(Memory memory) {
    final date = memory.createdAt ?? memory.updatedAt;
    final day = date == null ? '' : ' ${monthDay(date)}';
    final link = memory.link;
    if (link == null) return '手动整理';
    switch (link.kind) {
      case ZhixinLinkKind.conversation:
        final title = _sourceTitles[link.id];
        final name = title?.trim() ?? '';
        return name.isEmpty ? '来源已删除' : '来自$day $name';
      case ZhixinLinkKind.question:
        return '来自$day 题目';
      case ZhixinLinkKind.attempt:
        return '来自$day 作答';
      case ZhixinLinkKind.material:
      case ZhixinLinkKind.materialPage:
        return '来自$day 材料';
      case ZhixinLinkKind.learningGoal:
        return '来自$day 标签';
      case ZhixinLinkKind.message:
        return '来自$day 消息';
      case ZhixinLinkKind.planItem:
        return '来自$day 待办';
      case ZhixinLinkKind.memory:
        return '来自$day 记忆';
    }
  }

  String _snippet(String content, String rawQuery) {
    final query = rawQuery.trim();
    if (query.isEmpty) return content;
    final index = content.toLowerCase().indexOf(query.toLowerCase());
    if (index < 0) return content;
    const radius = 60;
    var start = index > radius ? index - radius : 0;
    var end = index + query.length + radius < content.length
        ? index + query.length + radius
        : content.length;
    // 避开 UTF-16 代理对中间位置，防止截断数学符号或表情字符。
    if (start > 0 &&
        start < content.length &&
        _isLowSurrogate(content.codeUnitAt(start)) &&
        _isHighSurrogate(content.codeUnitAt(start - 1))) {
      start--;
    }
    if (end > 0 &&
        end < content.length &&
        _isLowSurrogate(content.codeUnitAt(end)) &&
        _isHighSurrogate(content.codeUnitAt(end - 1))) {
      end++;
    }
    final text = content
        .substring(start, end)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return '${start > 0 ? '…' : ''}$text${end < content.length ? '…' : ''}';
  }

  static bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;
  static bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;
}
