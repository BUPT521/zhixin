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
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import 'memory_actions.dart';
import 'memory_filter_sheet.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_panel_shell.dart';
import '../shared/search_result_widgets.dart';
import '../shared/search_state.dart';
import '../shared/workspace_widgets.dart';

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

  /// 只有查找成功且没有对应讨论才是来源已删除。失败的来源下次仍可补读。
  final Map<String, ({String? title, String? failure})> _sources = {};
  bool _retryingSources = false;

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

  String? _sourceFailure(Memory memory) {
    final link = memory.link;
    if (link == null || link.kind != ZhixinLinkKind.conversation) return null;
    return _sources[link.id]?.failure;
  }

  Future<void> _retrySources() async {
    if (_retryingSources) return;
    setState(() => _retryingSources = true);
    try {
      await _loadSourceTitles(
        _matches.items.where((memory) => _sourceFailure(memory) != null),
      );
    } finally {
      if (mounted) setState(() => _retryingSources = false);
    }
  }

  Future<void> _loadSourceTitles(Iterable<Memory> memories) async {
    final links = <String, ZhixinLink>{};
    for (final memory in memories) {
      final link = memory.link;
      if (link != null &&
          link.kind == ZhixinLinkKind.conversation &&
          _sources[link.id]?.title == null) {
        links[link.id] = link;
      }
    }
    if (links.isEmpty || !mounted) return;
    final discussion = AppScope.of(context).chat.discussion;
    for (final entry in links.entries) {
      try {
        final record = await discussion.conversationOfLink(entry.value);
        if (!mounted) return;
        _sources[entry.key] = (title: record?.displayTitle, failure: null);
      } catch (error, stack) {
        if (!mounted) return;
        if (_sources[entry.key]?.title != null) continue;
        _sources[entry.key] = (
          title: null,
          failure: describeFailure(
            context,
            error,
            stack,
            action: '读取记忆来源',
            kind: 'memory_source_read',
            kept: '记忆正文仍可查看',
            next: retryInline,
          ),
        );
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
    final sourceNotice = _matches.items
        .map(_sourceFailure)
        .nonNulls
        .firstOrNull;
    final retrySources = _retryingSources ? null : _retrySources;
    final panel = SearchPanelShell<Memory>(
      range: SearchRange.memory,
      searchFieldKey: const ValueKey('memory-search-field'),
      filterButtonKey: const ValueKey('memory-search-filter-entry'),
      filterLabel: '置顶与状态',
      input: _input,
      hint: '搜索记忆正文',
      scroll: _scroll,
      state: _matches,
      preview: widget.preview,
      notice: _notice ?? sourceNotice,
      onRetry: _notice != null || sourceNotice == null ? _search : retrySources,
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
        description: '按关键词、置顶或状态查找。',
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
            description: '换个关键词，或清除筛选重试。',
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
              padding: EdgeInsets.only(bottom: theme.space.xs),
              child: Text(
                query.isDefault
                    ? '共 ${page.total ?? page.length} 条'
                    : '共 ${page.total ?? page.length} 条命中',
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
      itemBuilder: (context, memory, index) =>
          _memoryTile(context, memory, query: query.text),
    );
    // “全部”预览只渲染分组结果，来源的部分失败跟在本组末尾。
    if (widget.preview == null || sourceNotice == null) return panel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        panel,
        InlineNotice(message: sourceNotice, onRetry: retrySources),
      ],
    );
  }

  Widget _memoryTile(
    BuildContext context,
    Memory memory, {
    required String query,
  }) => memoryRow(
    context,
    memory,
    searchTitle: SearchHighlightText(
      _snippet(memory.content, query),
      query: query,
      maxLines: 3,
    ),
    sourceLine: _sourceText(memory),
    reload: _search,
  );

  String _sourceText(Memory memory) {
    final date = memory.createdAt ?? memory.updatedAt;
    final day = date == null ? '' : ' ${monthDay(date)}';
    final link = memory.link;
    if (link == null) return '手动整理';
    switch (link.kind) {
      case ZhixinLinkKind.conversation:
        final source = _sources[link.id];
        if (source == null || source.failure != null) return '来源暂时无法读取';
        final title = source.title;
        return title == null ? '来源已删除' : '来自$day $title';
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
