import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/paged_result.dart';
import '../../application/plan_search.dart';
import '../../domain/models/study.dart';
import '../shared/failure_feedback.dart';
import '../design/filter_condition_line.dart';
import '../shared/format.dart';
import '../shared/goal_picker.dart';
import 'navigation.dart';
import 'plan_filter_sheet.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_result_widgets.dart';
import '../shared/search_state.dart';
import '../shared/search_results_view.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_toast.dart';

/// 事项的查找：在当前的目标、状态与截止日期之内，按标题与说明查事项。
///
/// 关键词匹配事项标题与说明；目标、状态与日期三档筛选不在这一页另摆一行，
/// 而是与全部事项共用同一份条件与同一张筛选面板，标题栏右侧的筛选按钮改的就是
/// 这一份，因此回到列表看到的也是同一组结果。
/// 结果按时间从晚到早排，分页继续加载，超过四十条时也能翻到最早一条；查询
/// 全部在本机完成，断网或没有配置模型时同样可用。第一页、翻页与请求序号由共用的
/// [SearchState] 负责，查询条件留在页面上，换条件时发起一次新的查找。
class PlanSearchPanel extends StatefulWidget {
  const PlanSearchPanel({
    super.key,
    this.input,
    this.preview,
    this.search,
    this.filter,
  });

  /// 查找读法；为空时走应用根里的事项服务，测试可以换一份。
  final PlanSearchRunner? search;

  /// 与事项页共用的筛选；为空时按不筛选处理，测试可以不传。
  final ValueNotifier<PlanFilter>? filter;

  final SearchInput? input;
  final SearchPreview? preview;

  @override
  State<PlanSearchPanel> createState() => _PlanSearchPanelState();
}

class _PlanSearchPanelState extends State<PlanSearchPanel> {
  late final _input = widget.input ?? SearchInput(text: widget.preview?.query);
  TextEditingController get _keyword => _input.controller;
  FocusNode get _searchFocus => _input.focus;
  final ScrollController _scroll = ScrollController();

  /// 查找的共用状态：请求序号、结果、翻页与空态都由它保存。
  late final SearchState<PlanSearchHit> _searchState =
      SearchState<PlanSearchHit>(
        pageSize: widget.preview == null ? kSearchPageSize : searchPreviewSize,
        key: (hit) => hit.id,
      );

  /// 最近一次失败时的说明；第一页失败显示在结果区，翻页失败留在列表上方。
  String? _notice;

  /// 屏幕上这一份结果对应的条件；空态里写的就是它。
  PlanSearchQuery _applied = const PlanSearchQuery();

  /// 筛选面板要列出的目标。
  List<LearningGoal> _goals = const [];
  bool _optionsRequested = false;

  @override
  void initState() {
    super.initState();
    _searchState.addListener(_onSearchStateChanged);
    widget.filter?.addListener(_onFilterChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (widget.preview == null) {
        focusSearchAfterTransition(context, _searchFocus);
      }
      // 带着筛选进来时直接给出这一组结果，与在安排页选完一项筛选的效果一致。
      if (!_currentQuery.isEmpty) await _search();
    });
  }

  /// 共用状态每次变化（开始读、读完、翻页、失败）都重画一次。
  void _onSearchStateChanged() {
    if (!mounted) return;
    _publishPreview();
    setState(() {});
  }

  /// 把这一组的落定情况交给“全部”页：是否读完、有没有失败、条数与是否还有更多。
  void _publishPreview() {
    final preview = widget.preview;
    if (preview == null) return;
    final state = _searchState;
    preview.status.update(
      settled: state.isFailed || state.page != null || !state.active,
      failed: state.isFailed,
      count: state.total ?? state.items.length,
      hasMore: state.hasMore,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 目标选项要读应用根上的仓库，放在 initState 里会依赖尚未就绪的上下文。
    if (_optionsRequested) return;
    _optionsRequested = true;
    _loadGoals();
  }

  @override
  void didUpdateWidget(covariant PlanSearchPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) {
      oldWidget.filter?.removeListener(_onFilterChanged);
      widget.filter?.addListener(_onFilterChanged);
    }
  }

  @override
  void dispose() {
    widget.filter?.removeListener(_onFilterChanged);
    _searchState.dispose();
    if (widget.input == null) _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadGoals() async {
    try {
      final scope = AppScope.of(context);
      final goals = await scope.study.plan.goals();
      if (!mounted) return;
      setState(() => _goals = goals);
    } catch (_) {
      // 目标选项读取失败时仍可查找全部目标，不阻塞本次查找。
    }
  }

  /// 当前生效的筛选：与事项页共用的那一份。
  PlanFilter get _currentFilter => widget.filter?.value ?? PlanFilter.none;

  PlanSearchQuery get _currentQuery =>
      _currentFilter.withKeyword(_keyword.text);

  /// 关键词变化时等输入停下再查；全部条件清空时立即回到入口提示。
  void _onKeywordChanged(String _) {
    final query = _currentQuery;
    _notice = null;
    if (query.isEmpty) {
      _applied = query;
      _searchState.clear();
      return;
    }
    _searchState.onQueryChanged(
      active: true,
      fetch: (offset) => _fetchPage(query, offset),
    );
  }

  /// 一次查找：换一个请求序号，晚到的旧结果由共用状态丢弃。
  Future<void> _search() async {
    final query = _currentQuery;
    _notice = null;
    if (query.isEmpty) {
      _applied = query;
      _searchState.clear();
      return;
    }
    await _searchState.refresh(
      active: true,
      fetch: (offset) => _fetchPage(query, offset),
    );
  }

  /// 取一页结果：服务直接返回共用的分页结果。
  ///
  /// 在当前条件未改变时同步更新 [_applied] 与失败说明，兼顾防抖触发与立即提交。
  Future<PagedResult<PlanSearchHit>> _fetchPage(
    PlanSearchQuery query,
    int offset,
  ) async {
    final loadingMore = _searchState.loadingMore;
    try {
      final page = await _runSearch(query, offset: offset);
      if (mounted && query == _currentQuery) _applied = query;
      if (widget.preview != null) {
        // 预览只显示前三条，但组名要写这一组的总条数；注入的读法若一次给了多条，
        // 这里也按同一档切出前三条，并把“还有更多”补上。
        final total = page.total ?? (page.hasMore ? null : page.items.length);
        final items = page.items
            .take(searchPreviewSize)
            .toList(growable: false);
        final hasMore = page.hasMore || page.items.length > searchPreviewSize;
        if (offset == 0) {
          return PagedResult(
            items: items,
            hasMore: hasMore,
            nextOffset: items.length,
            total: total,
          );
        }
      }
      return page;
    } catch (error, stack) {
      if (mounted && query == _currentQuery) {
        _notice = describeSearchFailure(
          context,
          error,
          stack,
          action: '查找事项',
          kind: 'plan_search',
          kept: '已经保存的事项没有改动',
          loadingMore: loadingMore,
        );
      }
      rethrow;
    }
  }

  Future<PagedResult<PlanSearchHit>> _runSearch(
    PlanSearchQuery query, {
    required int offset,
  }) {
    final injected = widget.search;
    if (injected != null) return injected(query, offset: offset);
    if (widget.preview != null) {
      // 预览要多读一些才能写对列表头与“查看全部”：一次读回这一组的全部命中，
      // 再切出前三条与总数。
      return AppScope.of(
        context,
      ).study.plan.searchPage(query, offset: 0, pageSize: 1000).then((all) {
        final items = all.items.take(searchPreviewSize).toList(growable: false);
        return PagedResult(
          items: items,
          hasMore: all.items.length > searchPreviewSize || all.hasMore,
          nextOffset: items.length,
          total: all.hasMore ? null : all.items.length,
        );
      });
    }
    return AppScope.of(context).study.plan
        .searchPage(query, offset: offset, pageSize: _searchState.pageSize);
  }

  /// 筛选一改就重查；全部条件清空时回到入口提示。
  void _onFilterChanged() {
    if (!mounted) return;
    setState(() {});
    unawaited(_search());
  }

  /// 打开与事项页共用的筛选面板。
  Future<void> _openFilterSheet() {
    // 面板改的是整页的条件，打开之前先收起键盘，免得面板与输入法挤在一起。
    _searchFocus.unfocus();
    return showPlanFilterSheet(
      context,
      goals: _goals,
      filter: _currentFilter,
      onSelected: (next) {
        final filter = widget.filter;
        if (filter == null || next == filter.value) return;
        filter.value = next;
      },
    );
  }

  /// 只清掉筛选，保留关键词；条件一变就按新条件重查。
  void _clearFilter() {
    final filter = widget.filter;
    if (filter == null || !filter.value.isActive) return;
    filter.value = PlanFilter.none;
  }

  /// 清除关键词与筛选，回到入口提示；没有命中时也给这个出口。
  void _clearFilters() {
    _keyword.clear();
    final filter = widget.filter;
    if (filter != null && filter.value.isActive) {
      // 改条件会触发重查，不再另外查一次。
      filter.value = PlanFilter.none;
      return;
    }
    unawaited(_search());
  }

  /// 点开一条结果：学习步骤按继续位置规则打开，其余事项打开事项详情。
  ///
  Future<void> _openHit(PlanSearchHit hit) async {
    try {
      final item = hit.item;
      final hasTarget =
          item.questionId != null ||
          item.conversationId != null ||
          item.materialId != null;
      if (hasTarget) {
        await openPlanItem(context, item);
      } else {
        await openPlanDetail(context, item.id);
      }
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '打开查找结果',
        kind: 'plan_search_open',
        kept: '事项与学习记录没有改动',
        next: retryAgain,
      );
      showToast(context, message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final state = _searchState;
    if (widget.preview != null) return _resultsArea(theme);
    return SearchPageFrame(
      range: SearchRange.plan,
      // 筛选与事项页共用一份条件，这里放同一枚按钮，不必退回列表再改。
      actions: widget.filter == null
          ? const []
          : [
              SearchFilterButton(
                key: const ValueKey('plan-search-filter-entry'),
                icon: FLucideIcons.listFilter,
                tooltip: '筛选事项',
                active: _currentFilter.isActive,
                onPressed: _openFilterSheet,
              ),
            ],
      searchFieldKey: const ValueKey('plan-search-field'),
      input: _input,
      hint: '搜索事项标题或说明',
      onChanged: _onKeywordChanged,
      onSubmitted: (_) => _search(),
      onCleared: _search,
      scroll: _scroll,
      controls: _currentFilter.isActive
          ? FilterConditionLine(
              text: '当前筛选：${_filterText(_currentFilter)}',
              onClear: _clearFilter,
            )
          : null,
      busy: state.isLoading && state.page != null,
      results: _resultsArea(theme),
    );
  }

  /// 一份条件的说法：关键词、目标归属、状态与日期按固定次序拼起来。
  ///
  /// 条件行与空态共用这一份操作，两处的分隔符不同，其余规则只在这里写一次。
  String _conditionText({
    String? keyword,
    String? goalId,
    bool unassignedOnly = false,
    PlanItemStatus? status,
    DateTime? day,
    String separator = '，',
  }) => [
    if (keyword != null && keyword.trim().isNotEmpty) '关键词「${keyword.trim()}」',
    if (unassignedOnly)
      '无归属'
    else if (goalId != null)
      goalTagLabel(_goals, goalId),
    if (status != null) '状态：${status.label}',
    if (day != null) '日期：${dateText(day)}',
  ].join(separator);

  /// 条件行的一句话：目标归属、状态与日期按固定次序拼起来。
  String _filterText(PlanFilter filter) => _conditionText(
    goalId: filter.goalId,
    unassignedOnly: filter.unassignedOnly,
    status: filter.status,
    day: filter.day,
    separator: ' · ',
  );

  /// 当前筛选条件的说法（不含关键词）；“没有命中”时在说明里保留它。
  String get _appliedFilterSummary => _conditionText(
    goalId: _applied.goalId,
    unassignedOnly: _applied.unassignedOnly,
    status: _applied.status,
    day: _applied.day,
    separator: ' · ',
  );

  Widget _resultsArea(ZhixinTheme theme) {
    return SearchResultsView<PlanSearchHit>(
      state: _searchState,
      preview: widget.preview,
      controller: _scroll,
      notice: _notice,
      onRetry: _search,
      entry: const EmptyCard(
        icon: FLucideIcons.search,
        title: '输入要查找的文字',
        description: '按标题与说明查事项；关键词在本机匹配，断网也能用。',
      ),
      empty: (context) {
        final keyword = _applied.keyword.trim();
        final filter = _appliedFilterSummary;
        return SearchEmptyState(
          message: keyword.isNotEmpty
              ? '${SearchRange.plan.label}里没有找到‘$keyword’'
              : '事项里没有符合筛选条件的内容',
          description: filter.isEmpty
              ? '可以换几个关键词，或换一组筛选条件再试。'
              : '当前筛选：$filter。可以换关键词或清除筛选再试。',
          action: forui.FButton(
            variant: forui.FButtonVariant.outline,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: _clearFilters,
            child: const Text('清除筛选'),
          ),
        );
      },
      itemBuilder: (context, hit, index) => _hitRow(theme, hit),
    );
  }

  /// 一条事项结果：事项名、目标、预计用时与截止日期，命中的字用主色加粗。
  ///
  /// 整行与事项列表一样支持长按预览与左右滑：这一步能打开哪一层就滑向哪一层，
  /// 学习步骤打开这一步的学习内容，其余事项打开事项详情。
  Widget _hitRow(ZhixinTheme theme, PlanSearchHit hit) {
    final item = hit.item;
    final hasTarget =
        item.questionId != null ||
        item.conversationId != null ||
        item.materialId != null;
    final leading = hasTarget ? FLucideIcons.route : FLucideIcons.listChecks;
    final at = hit.at;
    final time = at == null
        ? '不设截止'
        : '截止 ${searchDayText(at, now: AppScope.of(context).timePolicy.now)}';
    final subline = [
      goalTagLabel(_goals, item.goalId),
      if (item.estimatedMinutes case final minutes?) '预计 $minutes 分钟',
      time,
      if (hit.status != PlanItemStatus.todo) hit.status.label,
    ].join(' · ');
    final query = _applied.keyword.trim().isNotEmpty
        ? _applied.keyword
        : _keyword.text;
    final openLabel = hasTarget ? '打开关联内容' : '打开事项';
    return ZhixinInteractiveRow(
      rowKey: ValueKey('plan-search-row-${hit.id}'),
      clipRadius: BorderRadius.zero,
      previewTitle: hit.title,
      previewSubtitle: subline,
      leadingSwipe: ZhixinSwipeAction(
        label: openLabel,
        icon: leading,
        onTriggered: () => _openHit(hit),
      ),
      contextActions: [
        ZhixinContextAction(
          label: openLabel,
          icon: leading,
          onSelected: () => _openHit(hit),
        ),
      ],
      child: SearchResultRow(
        title: SearchHighlightText(hit.title, query: query, maxLines: 2),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              subline,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            if (hit.note?.trim().isNotEmpty ?? false)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SearchHighlightText(
                  hit.note!.trim(),
                  query: query,
                  maxLines: 2,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
              ),
          ],
        ),
        onTap: () => _openHit(hit),
      ),
    );
  }
}
