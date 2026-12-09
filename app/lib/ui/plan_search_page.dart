import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../app_scope.dart';
import '../application/paged_result.dart';
import '../application/plan_search.dart';
import '../application/prefetch_service.dart';
import '../domain/models/study.dart';
import 'failure_feedback.dart';
import 'format.dart';
import 'navigation.dart';
import 'plan_filter_sheet.dart';
import 'search_state.dart';
import 'workspace_widgets.dart';
import 'zhixin_header.dart';
import 'zhixin_list_actions.dart';
import 'zhixin_toast.dart';

/// 安排里的查找：在安排页当前的目标、状态与截止日期之内，按标题与说明查事项。
///
/// 关键词匹配事项标题与说明；目标、状态与日期三档筛选不在这一页另摆一行，
/// 而是与安排页共用同一份条件与同一张筛选面板，标题栏右侧的筛选按钮改的就是
/// 安排页那一份，因此回到列表看到的也是同一组结果。
/// 结果按时间从晚到早排，分页继续加载，超过四十条时也能翻到最早一条；查询
/// 全部在本机完成，断网或没有配置模型时同样可用。第一页、翻页与请求序号由共用的
/// [SearchState] 负责，查询条件留在页面上，换条件时发起一次新的查找。
class PlanSearchPage extends StatefulWidget {
  const PlanSearchPage({super.key, this.search, this.filter});

  /// 查找读法；为空时走应用根里的安排服务，测试可以换一份。
  final PlanSearchRunner? search;

  /// 与安排页共用的筛选；为空时按不筛选处理，测试可以不传。
  final ValueNotifier<PlanFilter>? filter;

  @override
  State<PlanSearchPage> createState() => _PlanSearchPageState();
}

class _PlanSearchPageState extends State<PlanSearchPage> {
  final TextEditingController _keyword = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scroll = ScrollController();

  /// 查找的共用状态：请求序号、结果、翻页与空态都由它保存。
  late final SearchState<PlanSearchHit> _searchState =
      SearchState<PlanSearchHit>(
        pageSize: kSearchPageSize,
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
      focusSearchAfterTransition(context, _searchFocus);
      // 带着筛选进来时直接给出这一组结果，与在安排页选完一项筛选的效果一致。
      if (mounted && _currentFilter.isActive) await _search();
    });
  }

  /// 共用状态每次变化（开始读、读完、翻页、失败）都重画一次。
  void _onSearchStateChanged() {
    if (mounted) setState(() {});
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
  void didUpdateWidget(covariant PlanSearchPage oldWidget) {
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
    _keyword.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadGoals() async {
    try {
      final scope = AppScope.of(context);
      // 进入“安排”时已经在后台读过目标选项，直接用这一份。
      final goals =
          scope.prefetch.peek<List<LearningGoal>>(
            PrefetchKey.planSearchGoals,
          ) ??
          await scope.study.plan.goals();
      if (!mounted) return;
      setState(() => _goals = goals);
    } catch (_) {
      // 目标选项读取失败时仍可查找全部目标，不阻塞本次查找。
    }
  }

  /// 当前生效的筛选：安排页那一份。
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
      return page;
    } catch (error, stack) {
      if (mounted && query == _currentQuery) {
        _notice = describeFailure(
          context,
          error,
          stack,
          action: loadingMore ? '继续读取查找结果' : '查找安排',
          kind: loadingMore ? 'plan_search_page' : 'plan_search_read',
          kept: loadingMore ? '已经显示的结果没有改动' : '已经保存的安排没有改动',
          next: loadingMore ? '可以再点一次“加载更多结果”' : '可以再查一次',
        );
      }
      rethrow;
    }
  }

  /// 接着向后取一页；已经显示的结果在失败时保持不变。
  Future<void> _loadMore() async {
    await _searchState.loadMore();
  }

  Future<PagedResult<PlanSearchHit>> _runSearch(
    PlanSearchQuery query, {
    required int offset,
  }) {
    final injected = widget.search;
    if (injected != null) return injected(query, offset: offset);
    return AppScope.of(context).study.plan
        .searchPage(query, offset: offset, pageSize: _searchState.pageSize);
  }

  /// 筛选一改就重查；全部条件清空时回到入口提示。
  void _onFilterChanged() {
    if (!mounted) return;
    setState(() {});
    unawaited(_search());
  }

  /// 打开与安排页共用的筛选面板。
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
      if (item.isStudyStep) {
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
        next: '可以再点一次',
      );
      showToast(context, message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final state = _searchState;
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(
        title: const Text('查找安排'),
        showBack: true,
        // 筛选与安排页共用一份条件，这里放同一枚按钮，不必退回列表再改。
        actions: widget.filter == null
            ? const []
            : [
                ZhixinHeaderAction(
                  key: const ValueKey('plan-search-filter-entry'),
                  icon: FLucideIcons.listFilter,
                  tooltip: '筛选安排',
                  active: _currentFilter.isActive,
                  onPressed: _openFilterSheet,
                ),
              ],
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: theme.space.pageInsets(
                top: theme.space.sm,
                bottom: theme.space.xs,
              ),
              child: ZhixinSearchField(
                key: const ValueKey('plan-search-field'),
                controller: _keyword,
                focusNode: _searchFocus,
                hint: '搜索事项标题或说明',
                onChanged: _onKeywordChanged,
                onSubmitted: (_) => _search(),
                onCleared: _search,
              ),
            ),
            if (_currentFilter.isActive) _filterLine(theme),
            if (state.isLoading && state.page != null) const BusyLine(),
            // 翻页失败时结果仍在屏幕上，说明放在列表上方；第一页失败的说明进
            // 结果区。
            if (_notice != null && !state.isFailed)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  theme.space.page,
                  theme.space.sm,
                  theme.space.page,
                  0,
                ),
                child: InlineNotice(message: _notice!),
              ),
            Expanded(
              child: FadeIn(
                trigger: (
                  _searchState.isLoading && _searchState.page == null,
                  _searchState.isFailed,
                  _searchState.page == null,
                  _searchState.items.isEmpty,
                ),
                playOnInit: false,
                child: _resultsArea(theme),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 当前筛选的一句话：条件是标题栏筛选面板改的，这里只说清现在筛的是什么，
  /// 并给一个清除入口，免得看到的结果比预期少却不知道原因。
  Widget _filterLine(ZhixinTheme theme) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        0,
        theme.space.page,
        theme.space.xs,
      ),
      child: Row(
        children: [
          Icon(FLucideIcons.listFilter, size: 16, color: theme.colors.primary),
          SizedBox(width: theme.space.xs),
          Expanded(
            child: Text(
              '当前筛选：${_filterText(_currentFilter)}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.text.bodySmall,
            ),
          ),
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: _clearFilter,
            child: const Text('清除'),
          ),
        ],
      ),
    );
  }

  /// 一份筛选的说法：目标归属、状态与日期按固定次序拼起来。
  String _filterText(PlanFilter filter) => [
    if (filter.unassignedOnly)
      '无归属'
    else if (filter.goalId != null)
      '目标：${_goalLabel(filter.goalId!)}',
    if (filter.status != null) '状态：${filter.status!.label}',
    if (filter.day != null) '日期：${dateText(filter.day)}',
  ].join(' · ');

  String _goalLabel(String goalId) =>
      _goals
          .where((goal) => goal.id == goalId)
          .map((goal) => goal.title)
          .firstOrNull ??
      '已删除的目标';

  /// 当前条件的说法；“没有命中”时保留它并给出清除入口。
  String get _filterSummary => [
    if (_applied.keyword.trim().isNotEmpty) '关键词「${_applied.keyword.trim()}」',
    if (_applied.unassignedOnly) '无归属',
    if (_applied.goalId != null) '目标：${_goalLabel(_applied.goalId!)}',
    if (_applied.status != null) '状态：${_applied.status!.label}',
    if (_applied.day != null) '日期：${dateText(_applied.day)}',
  ].join('，');

  Widget _resultsArea(ZhixinTheme theme) {
    final state = _searchState;
    // 第一页读取失败：说明占结果区。
    if (state.isFailed) {
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.sm),
        child: InlineNotice(message: _notice ?? '查找没有完成，可以再查一次。'),
      );
    }
    if (state.page == null) {
      if (state.isLoading) {
        return ListSkeleton(
          rows: 3,
          padding: theme.space.pageInsets(top: theme.space.xs),
        );
      }
      return SingleChildScrollView(
        child: EmptyState(
          icon: FLucideIcons.search,
          title: '查找安排',
          description:
              '按标题与说明查学习事项与计划步骤，只在安排页当前的目标、状态与'
              '截止日期之内查找；关键词在本机匹配，断网也能用。',
        ),
      );
    }
    if (state.items.isEmpty) {
      // 新的条件还在读时保留上一份结果，空态等这次读完再判断。
      if (state.isLoading) return const SizedBox.shrink();
      return SingleChildScrollView(
        child: EmptyState(
          icon: FLucideIcons.searchX,
          title: '没有找到符合条件的内容',
          description: _filterSummary.isEmpty
              ? '可以换几个关键词，或换一组筛选条件再试。'
              : '当前筛选：$_filterSummary。可以换关键词或清除筛选再试。',
          action: forui.FButton(
            variant: forui.FButtonVariant.outline,
            mainAxisSize: MainAxisSize.min,
            onPress: _clearFilters,
            child: const Text('清除筛选'),
          ),
        ),
      );
    }
    // 结果不足一页时不写“已经到最后一条”，免得刚查完就多一行结束语。
    final showEnd = !state.hasMore && state.items.length >= kSearchPageSize;
    final hasFooter = state.hasMore || showEnd;
    final dividerIndent = theme.space.lg + 36 + theme.space.md;
    return AutoLoadMore(
      enabled: state.canLoadMore,
      onLoadMore: _loadMore,
      child: ListView.builder(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: theme.space.pageInsets(top: theme.space.xs),
        itemCount: state.items.length + (hasFooter ? 1 : 0),
        itemBuilder: (context, index) {
          if (index < state.items.length) {
            return GroupCardSlice(
              index: index,
              count: state.items.length,
              dividerIndent: dividerIndent,
              child: _hitRow(theme, state.items[index]),
            );
          }
          // 滚到底部自动读下一页；这一行留在卡外，作为读取失败或不想等时的兜底。
          return state.hasMore
              ? LoadMoreFooter(
                  label: '加载更多结果',
                  loading: state.loadingMore,
                  onPressed: _loadMore,
                )
              : Padding(
                  padding: EdgeInsets.only(top: theme.space.md),
                  child: Center(
                    child: Text('已经到最后一条', style: theme.text.bodySmall),
                  ),
                );
        },
      ),
    );
  }

  /// 一条结果：类型、状态与时间先写清，再给标题与说明摘要。
  ///
  /// 整行与安排列表一样支持长按预览与左右滑：这一步能打开哪一层就滑向哪一层，
  /// 学习步骤打开这一步的学习内容，其余事项打开事项详情。
  Widget _hitRow(ZhixinTheme theme, PlanSearchHit hit) {
    final isStep = hit.item.isStudyStep;
    final leading = isStep ? FLucideIcons.route : FLucideIcons.listChecks;
    final tags = <Widget>[
      StatusTag(isStep ? '计划步骤' : '学习事项', icon: leading),
      StatusTag(
        hit.status.label,
        tone: hit.status.open ? TagTone.accent : TagTone.muted,
      ),
    ];
    final at = hit.at;
    final time = at == null ? '无截止日期' : '截止 ${dateText(at)}';
    final openLabel = isStep ? '打开学习内容' : '打开事项';
    return ZhixinInteractiveRow(
      rowKey: ValueKey('plan-search-row-${hit.id}'),
      clipRadius: BorderRadius.zero,
      previewTitle: hit.title,
      previewSubtitle: time,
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
      child: GroupRow(
        leading: LeadingIcon(leading, tone: TagTone.muted),
        title: hit.title,
        titleWidget: Text(
          hit.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitleWidget: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TagRow(children: tags),
            SizedBox(height: theme.space.xs),
            Text(time, style: theme.text.bodySmall),
            if (hit.note != null)
              Padding(
                padding: EdgeInsets.only(top: theme.space.xs),
                child: Text(
                  hit.note!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
        onPress: () => _openHit(hit),
      ),
    );
  }
}
