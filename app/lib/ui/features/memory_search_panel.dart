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
import '../design/filter_condition_line.dart';
import '../shared/format.dart';
import 'memory_actions.dart';
import 'memory_filter_sheet.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_result_widgets.dart';
import '../shared/search_state.dart';
import '../shared/search_results_view.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_menu.dart';

/// 记忆查找：按正文、类别、适用范围与状态筛选，只查本机。
///
/// 结果沿用记忆页的修改、删除与过期恢复入口；行内写正文、来源（“来自 12月15日
/// 泰勒讨论”一类）、有效期与状态，命中的字用主色加粗。默认只列有效与已过期的
/// 记忆，已删除的条目不在这里重新列出，追溯删除前的改动去数据版本页。查找不调用
/// 模型，也不改变回答时使用的记忆范围。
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

  /// 本页的查找状态：请求序号、输入防抖、分页与结果都在这一份里。
  late final SearchState<Memory> _matches = SearchState<Memory>(
    pageSize: widget.preview == null ? kSearchPageSize : searchPreviewSize,
  );

  late final ValueNotifier<MemoryFilterChoice> _filter =
      widget.filter ??
      ValueNotifier((
        onlyPinned: false,
        onlyDeleted: false,
        scope: const MemoryScopeFilter.all(),
      ));
  bool get _onlyPinned => _filter.value.onlyPinned;
  MemoryScopeFilter get _scope => _filter.value.scope;
  bool get _onlyDeleted => _filter.value.onlyDeleted;

  /// 范围标识到显示名的对应：打开页面时从记忆页的整屏读法取一次，用于筛选
  /// 选项与来源标签；查找结果不再带回这一份。
  Map<String, String> _scopeLabels = const {};

  /// 讨论来源的记忆要写出来源讨论的标题；按来源编号缓存这一次读到的名字。
  final Map<String, String> _sourceTitles = {};

  /// 查找失败的就地说明；重试按当前条件重取第一页。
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
    // 范围选项要读应用根上的目标与材料；读不到时仍可按其他条件查找。
    unawaited(_loadScopeOptions());
    // 第一页立即取，首帧就按读取中显示骨架，不先闪一下入口提示。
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
    // 说明只在这一次读取失败之后显示：新的读取一开始（两个失败位都清掉）就收起。
    if (!_matches.isFailed && !_matches.loadMoreFailed) _notice = null;
    _publishPreview();
    setState(() {});
  }

  /// 共享的筛选条件变了：按新条件立即重取第一页。
  void _onFilterChanged() {
    if (!mounted) return;
    setState(() {});
    unawaited(_search());
  }

  /// 把这一组的落定情况交给“全部”页：是否读完、有没有失败、条数与是否还有更多。
  void _publishPreview() {
    final preview = widget.preview;
    if (preview == null) return;
    final state = _matches;
    preview.status.update(
      settled: state.isFailed || state.page != null,
      failed: state.isFailed,
      count: state.total ?? state.items.length,
      hasMore: state.hasMore,
    );
  }

  Future<void> _loadScopeOptions() async {
    try {
      final view = await AppScope.of(context).memory.edit.loadPage();
      if (!mounted) return;
      setState(() => _scopeLabels = view.scopeLabels);
    } catch (_) {
      // 范围名字只是补充说明，读不到时不影响按正文、类别与状态查找。
    }
  }

  /// 补读记忆来源里的讨论标题；读不到时来源仍写成“讨论”。
  Future<void> _loadSourceTitles(List<Memory> memories) async {
    final ids = <String>{};
    for (final memory in memories) {
      final id = memory.sourceId;
      if (memory.sourceKind == MemorySourceKind.conversation &&
          id != null &&
          !_sourceTitles.containsKey(id)) {
        ids.add(id);
      }
    }
    if (ids.isEmpty) return;
    final discussion = AppScope.of(context).chat.discussion;
    for (final id in ids) {
      try {
        final record = await discussion.byId(id);
        _sourceTitles[id] = record?.displayTitle ?? '';
      } catch (_) {
        _sourceTitles[id] = '';
      }
    }
  }

  MemorySearchQuery get _queryCondition => MemorySearchQuery(
    text: _query.text,
    scope: _scope,
    onlyPinned: _onlyPinned,
    onlyDeleted: _onlyDeleted,
  );

  /// 按一组条件取一页：服务按共用分页结果返回，命中总数随页带回。
  ///
  /// 失败说明在这里生成，保留原始调用栈。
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

  /// 立即按当前条件重取第一页；筛选变化、重试与写入之后都走这里。
  Future<void> _search() async {
    await _matches.refresh(active: true, fetch: _pageFetcher(_queryCondition));
  }

  /// 输入变化：先按有条件的读取中显示，等输入停下来再查，只留最后一次。
  void _onTextChanged(String _) {
    final query = _queryCondition;
    _matches.onQueryChanged(active: true, fetch: _pageFetcher(query));
  }

  void _resetFilters() {
    _query.clear();
    _filter.value = (
      onlyPinned: false,
      onlyDeleted: false,
      scope: const MemoryScopeFilter.all(),
    );
  }

  /// 只清筛选、保留关键词；条件行里的“清除”走这里。
  void _clearFilters() {
    if (!_filtersActive) return;
    _filter.value = (
      onlyPinned: false,
      onlyDeleted: false,
      scope: const MemoryScopeFilter.all(),
    );
  }

  /// 三组条件里有没有不是默认值的一项。
  bool get _filtersActive => _onlyPinned || !_scope.isAll || _onlyDeleted;

  /// 当前条件的一句话：置顶、状态与适用范围按固定次序拼起来。
  String get _filterSummary => [
    if (_onlyPinned) '仅置顶常驻',
    if (_onlyDeleted) '仅已删除',
    if (!_scope.isAll) '范围：${_scopeOptions[_scope] ?? '全部范围'}',
  ].join(' · ');

  Map<MemoryScopeFilter, String> get _scopeOptions => {
    const MemoryScopeFilter.all(): '全部范围',
    const MemoryScopeFilter.unscoped(): '全部学习（不限定范围）',
    for (final entry in _scopeLabels.entries)
      MemoryScopeFilter.scoped(entry.key): entry.value,
  };

  /// 打开标题栏的筛选面板：置顶、状态与适用范围三组，选中一项就生效。
  Future<void> _openFilterSheet() async {
    // 面板改的是整页的条件，打开之前先收起键盘，免得面板与输入法挤在一起。
    _searchFocus.unfocus();
    await showMemoryFilterSheet(
      context,
      onlyPinned: _onlyPinned,
      onlyDeleted: _onlyDeleted,
      scope: _scope,
      scopeOptions: _scopeOptions,
      onSelected: _selectFilter,
    );
  }

  /// 面板选中一项之后落到页面上，再按新条件重取第一页。
  void _selectFilter(MemoryFilterChoice choice) {
    if (_onlyPinned == choice.onlyPinned &&
        _onlyDeleted == choice.onlyDeleted &&
        _scope == choice.scope) {
      return;
    }
    _filter.value = choice;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    if (widget.preview != null) return _resultsArea(theme);
    return SearchPageFrame(
      range: SearchRange.memory,
      // 三组条件收进范围条右侧的一枚筛选入口，与记录、事项两页同一种写法。
      actions: [
        SearchFilterButton(
          key: const ValueKey('memory-search-filter-entry'),
          icon: FLucideIcons.listFilter,
          tooltip: '筛选记忆',
          active: _filtersActive,
          onPressed: _openFilterSheet,
        ),
      ],
      searchFieldKey: const ValueKey('memory-search-field'),
      input: _input,
      hint: '搜索记忆正文',
      onChanged: _onTextChanged,
      onSubmitted: (_) => _search(),
      onCleared: _search,
      scroll: _scroll,
      controls: _filtersActive
          ? FilterConditionLine(
              text: '当前筛选：$_filterSummary',
              onClear: _clearFilters,
            )
          : null,
      busy: _matches.isLoading && _matches.page != null,
      results: _resultsArea(theme),
    );
  }

  Widget _resultsArea(ZhixinTheme theme) {
    final query = _queryCondition;
    final page = _matches.page;
    return SearchResultsView<Memory>(
      state: _matches,
      preview: widget.preview,
      controller: _scroll,
      notice: _notice,
      onRetry: _search,
      loadingPadding: EdgeInsets.zero,
      entry: const EmptyCard(
        icon: FLucideIcons.search,
        title: '输入要查找的文字',
        description: '可以按正文关键词、类别、适用范围与状态查找；查找只在本机完成，不调用模型。',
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
                  variant: forui.FButtonVariant.outline,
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
          _memoryTile(context, memory, _scopeLabels, query: query.text),
    );
  }

  /// 一条记忆：正文（命中词主色加粗）、来源、有效期与状态，沿用修改与删除动作。
  Widget _memoryTile(
    BuildContext context,
    Memory memory,
    Map<String, String> scopeLabels, {
    required String query,
  }) {
    final theme = context.zhixin;
    final now = AppScope.of(context).timePolicy.now;
    final expired = memory.active && !memory.isValidAt(now);
    final scope = memoryScopeOf(scopeLabels, memory);
    final label = _snippet(memory.content, query);
    final validLine = ['有效期：${memory.validLabel}', ?scope].join(' · ');
    final sourceLine = _sourceText(memory);
    Future<void> run(Future<bool> Function() action) async {
      final changed = await action();
      if (!changed || !context.mounted) return;
      await _search();
    }

    void restore() =>
        run(() => restoreMemory(context, memory, reload: _search));
    void edit() => run(() => editMemory(context, memory, reload: _search));
    void remove() =>
        run(() => deleteMemory(context, memory, scopeLabels, reload: _search));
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
                  tone: memory.sourceKind == MemorySourceKind.user
                      ? TagTone.neutral
                      : TagTone.attention,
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
        // 点按沿用记忆页的修改入口；已删除的条目点按恢复。
        onTap: memory.deleted ? restore : edit,
      ),
    );
  }

  /// 记忆来源的一句说明：日期 + 来源类型；来自讨论时补上讨论标题。
  ///
  /// 例如“来自 12月15日 泰勒讨论”“来自 11月10日 作答”“来自 11月10日 你的补充”。
  String _sourceText(Memory memory) {
    final date = memory.createdAt ?? memory.updatedAt;
    final day = date == null ? '' : ' ${monthDay(date)}';
    switch (memory.sourceKind) {
      case MemorySourceKind.conversation:
        final title = memory.sourceId == null
            ? null
            : _sourceTitles[memory.sourceId];
        final name = title?.trim() ?? '';
        return '来自$day ${name.isEmpty ? '讨论' : '$name讨论'}';
      case MemorySourceKind.question:
        return '来自$day 题目';
      case MemorySourceKind.attempt:
        return '来自$day 作答';
      case MemorySourceKind.user:
        return '来自$day 你的补充';
      case MemorySourceKind.manual:
        return '手动整理';
      case MemorySourceKind.unknown:
        return '来自本机';
    }
  }

  /// 正文片段：命中位置附近截一段，长内容也能看见关键词。
  String _snippet(String content, String rawQuery) {
    final query = rawQuery.trim();
    if (query.isEmpty) return content;
    final index = content.toLowerCase().indexOf(query.toLowerCase());
    if (index < 0) return content;
    const radius = 60;
    final start = index > radius ? index - radius : 0;
    final end = index + query.length + radius < content.length
        ? index + query.length + radius
        : content.length;
    final text = content
        .substring(start, end)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return '${start > 0 ? '…' : ''}$text${end < content.length ? '…' : ''}';
  }
}
