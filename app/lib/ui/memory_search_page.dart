import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../app_scope.dart';
import '../application/memory_service.dart';
import '../application/paged_result.dart';
import '../domain/models/memory.dart';
import 'copy.dart';
import 'filter_condition_line.dart';
import 'memory_actions.dart';
import 'memory_filter_sheet.dart';
import 'navigation.dart';
import 'search_page_frame.dart';
import 'search_state.dart';
import 'search_results_view.dart';
import 'workspace_widgets.dart';
import 'zhixin_header.dart';

/// 记忆查找：按正文、类别、适用范围与状态筛选，只查本机。
///
/// 结果沿用记忆页的卡片与操作：来源、有效期与状态一起展示，修改、删除与过期
/// 恢复走同一套弹窗与提交回执；默认只列有效与已过期的记忆，已删除的条目不在
/// 这里重新列出，追溯删除前的改动去数据版本页。查找不调用模型，也不改变回答
/// 时使用的记忆范围。
class MemorySearchPage extends StatefulWidget {
  const MemorySearchPage({super.key});

  @override
  State<MemorySearchPage> createState() => _MemorySearchPageState();
}

class _MemorySearchPageState extends State<MemorySearchPage> {
  final TextEditingController _query = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scroll = ScrollController();

  /// 本页的查找状态：请求序号、输入防抖、分页与结果都在这一份里。
  final SearchState<Memory> _matches = SearchState<Memory>();

  MemoryKind? _kind;
  MemoryScopeFilter _scope = const MemoryScopeFilter.all();
  MemoryStatus _status = MemoryStatus.active;

  /// 范围标识到显示名的对应：打开页面时从记忆页的整屏读法取一次，用于筛选
  /// 选项与来源标签；查找结果不再带回这一份。
  Map<String, String> _scopeLabels = const {};

  /// 查找失败的就地说明；重试按当前条件重取第一页。
  String? _notice;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _matches.addListener(_onSearchChanged);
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
    _matches.dispose();
    _query.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (!mounted) return;
    // 说明只在这一次读取失败之后显示：新的读取一开始（两个失败位都清掉）就收起。
    if (!_matches.isFailed && !_matches.loadMoreFailed) _notice = null;
    setState(() {});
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

  MemorySearchQuery get _queryCondition => MemorySearchQuery(
    text: _query.text,
    kind: _kind,
    scope: _scope,
    status: _status,
  );

  /// 按一组条件取一页：服务按共用分页结果返回，命中总数随页带回。
  ///
  /// 失败说明在这里生成，保留原始调用栈。
  SearchPage<Memory> _pageFetcher(MemorySearchQuery query) {
    return (offset) async {
      final loadingMore = _matches.loadingMore;
      try {
        return await AppScope.of(context).memory.edit
            .search(query, offset: offset, pageSize: kSearchPageSize);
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
    await _matches.refresh(
      active: _status != MemoryStatus.deleted,
      fetch: _pageFetcher(_queryCondition),
    );
  }

  /// 输入变化：先按有条件的读取中显示，等输入停下来再查，只留最后一次。
  void _onTextChanged(String _) {
    final query = _queryCondition;
    _matches.onQueryChanged(
      active: query.status != MemoryStatus.deleted,
      fetch: _pageFetcher(query),
    );
  }

  void _resetFilters() {
    _query.clear();
    setState(() {
      _kind = null;
      _scope = const MemoryScopeFilter.all();
      _status = MemoryStatus.active;
    });
    unawaited(_search());
  }

  /// 只清筛选、保留关键词；条件行里的“清除”走这里。
  void _clearFilters() {
    if (!_filtersActive) return;
    setState(() {
      _kind = null;
      _scope = const MemoryScopeFilter.all();
      _status = MemoryStatus.active;
    });
    unawaited(_search());
  }

  /// 三组条件里有没有不是默认值的一项。
  bool get _filtersActive =>
      _kind != null || !_scope.isAll || _status != MemoryStatus.active;

  /// 当前条件的一句话：类别、状态与适用范围按固定次序拼起来。
  String get _filterSummary => [
    if (_kind != null) '类别：${_kind!.label}',
    if (_status != MemoryStatus.active) '状态：${_status.label}',
    if (!_scope.isAll) '范围：${_scopeOptions[_scope] ?? '全部范围'}',
  ].join(' · ');

  Map<MemoryScopeFilter, String> get _scopeOptions => {
    const MemoryScopeFilter.all(): '全部范围',
    const MemoryScopeFilter.unscoped(): '全部学习（不限定范围）',
    for (final entry in _scopeLabels.entries)
      MemoryScopeFilter.scoped(entry.key): entry.value,
  };

  /// 打开标题栏的筛选面板：类别、状态与适用范围三组，选中一项就生效。
  Future<void> _openFilterSheet() async {
    // 面板改的是整页的条件，打开之前先收起键盘，免得面板与输入法挤在一起。
    _searchFocus.unfocus();
    await showMemoryFilterSheet(
      context,
      kind: _kind,
      status: _status,
      scope: _scope,
      scopeOptions: _scopeOptions,
      onSelected: _selectFilter,
    );
  }

  /// 面板选中一项之后落到页面上，再按新条件重取第一页。
  void _selectFilter(MemoryFilterChoice choice) {
    if (_kind == choice.kind &&
        _status == choice.status &&
        _scope == choice.scope) {
      return;
    }
    setState(() {
      _kind = choice.kind;
      _status = choice.status;
      _scope = choice.scope;
    });
    unawaited(_search());
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return SearchPageFrame(
      title: '查找记忆',
      // 三组条件收进标题栏右侧的一枚筛选入口，与记录、安排两页同一种写法。
      actions: [
        ZhixinHeaderAction(
          key: const ValueKey('memory-search-filter-entry'),
          icon: FLucideIcons.listFilter,
          tooltip: '筛选记忆',
          active: _filtersActive,
          onPressed: _openFilterSheet,
        ),
      ],
      searchFieldKey: const ValueKey('memory-search-field'),
      controller: _query,
      focusNode: _searchFocus,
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
    if (_status == MemoryStatus.deleted) {
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.xs),
        child: EmptyCard(
          icon: FLucideIcons.trash2,
          title: '已删除的记忆不在这里重新列出',
          description: '需要追溯删除前的改动时，打开数据版本查看提交历史、字段变化与恢复入口。',
          action: Wrap(
            spacing: theme.space.sm,
            runSpacing: theme.space.sm,
            alignment: WrapAlignment.center,
            children: [
              forui.FButton(
                mainAxisSize: MainAxisSize.min,
                onPress: () => openDataVersion(context),
                child: const Text('打开数据版本'),
              ),
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: _resetFilters,
                child: const Text('改回有效与已过期'),
              ),
            ],
          ),
        ),
      );
    }

    final query = _queryCondition;
    final page = _matches.page;
    return SearchResultsView<Memory>(
      state: _matches,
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
      itemBuilder: (context, memory, index) => memoryRow(
        context,
        memory,
        _scopeLabels,
        withSourceDetail: true,
        title: _snippet(memory.content, _queryCondition.text),
        reload: _search,
      ),
    );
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
