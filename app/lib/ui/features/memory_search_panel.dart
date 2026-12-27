import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/memory_service.dart';
import '../../application/paged_result.dart';
import '../../domain/models/memory.dart';
import '../shared/copy.dart';
import 'memory_actions.dart';
import 'memory_filter_sheet.dart';
import 'memory_origins.dart';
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

  MemorySearchQuery get _queryCondition => MemorySearchQuery(
    text: _query.text,
    onlyPinned: _onlyPinned,
    onlyDeleted: _onlyDeleted,
  );

  SearchPage<Memory> _pageFetcher(MemorySearchQuery query) {
    return (offset) async {
      final loadingMore = _matches.loadingMore;
      try {
        return await AppScope.of(context).memory.edit
            .search(query, offset: offset, pageSize: _matches.pageSize);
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
  Widget build(BuildContext context) => MemoryOriginsView(
    memories: _matches.items,
    builder: (source, sourceNotice, retrySources) {
      final theme = context.zhixin;
      final query = _queryCondition;
      final page = _matches.page;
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
        onRetry: _notice != null || sourceNotice == null
            ? _search
            : retrySources,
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
        itemBuilder: (context, memory, index) => _memoryTile(
          context,
          memory,
          query: query.text,
          sourceLine: source(memory),
        ),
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
    },
  );

  Widget _memoryTile(
    BuildContext context,
    Memory memory, {
    required String query,
    required Widget? sourceLine,
  }) => memoryRow(
    context,
    memory,
    searchTitle: SearchHighlightText(
      _snippet(memory.content, query),
      query: query,
      maxLines: 3,
    ),
    sourceLine: sourceLine,
    reload: _search,
  );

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
