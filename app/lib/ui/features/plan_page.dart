import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/plan_search.dart';
import '../../application/plan_service.dart';
import '../../domain/models/study.dart';
import '../shared/copy.dart';
import '../shared/failure_feedback.dart';
import '../design/filter_condition_line.dart';
import '../shared/format.dart';
import '../shared/goal_picker.dart';
import '../shared/live_view.dart';
import '../shared/search_page_frame.dart';
import 'navigation.dart';
import 'plan_actions.dart';
import 'plan_filter_sheet.dart';
import 'plan_goals_tab.dart';
import 'plan_items_tab.dart';
import 'question_capture_button.dart';
import '../shared/tab_aware_state.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_segmented.dart';
import '../design/zhixin_toast.dart';

/// 安排页的学习事项与目标。
class PlanPage extends StatefulWidget {
  const PlanPage({
    super.key,
    this.activeTab,
    this.tabIndex = 2,
    this.request,
    this.watchOverview,
    this.itemById,
    this.preload,
  }) : initialItemId = null;

  /// 事项详情入口：推入一条事项并展开它的操作面板，不参与底栏切栏。
  const PlanPage.detail({
    super.key,
    required String itemId,
    this.watchOverview,
    this.itemById,
  }) : initialItemId = itemId,
       activeTab = null,
       tabIndex = 2,
       request = null,
       preload = null;

  /// 详情页要展开的事项；为空时按底栏页处理。
  final String? initialItemId;

  /// 底栏当前栏的下标；为空时按常驻当前页处理，二级入口直接打开安排。
  final ValueListenable<int>? activeTab;
  final int tabIndex;

  /// 底栏放行预读时为真：首页读完之后在后台先订阅事项与目标，第一次切过来直接
  /// 是内容，不再在切栏动画里看一段骨架。
  final ValueListenable<bool>? preload;

  /// 从别的栏目跳到安排时带的请求；每次变化都把页签复位到事项。
  final ValueListenable<int>? request;

  final Stream<PlanOverview> Function(PlanFilter filter)? watchOverview;

  /// 按编号补读一条事项；为空时走应用根里的安排服务，测试可以换一份。
  final Future<PlanItem?> Function(String id)? itemById;

  @override
  State<PlanPage> createState() => _PlanPageState();
}

class _PlanPageState extends State<PlanPage>
    with TabAwareState<PlanPage>, FailureReporting<PlanPage> {
  Stream<PlanOverview>? _stream;
  String? _error;

  /// 目标归属、状态与截止日期：安排页的列表与查找页共用这一份条件，改动只从
  /// 筛选面板来；查找页拿的是同一个通知对象，两边看到的是同一份筛选。
  final ValueNotifier<PlanFilter> _filter = ValueNotifier(PlanFilter.none);

  /// 筛选面板要列出的目标；随每次读回的一屏更新。
  List<LearningGoal> _goals = const [];

  /// 两个页签各用一个滚动控制器：状态栏点击回顶只作用于当前页签，另一个页签的
  /// 位置留在原处。
  final ScrollController _itemsScroll = ScrollController();
  final ScrollController _goalsScroll = ScrollController();

  /// 详情入口补读事项失败时的说明；为空表示没有失败。
  String? _openFailure;
  bool _openedInitial = false;
  int _tab = 0;

  @override
  ValueListenable<int>? get tabActiveListenable => widget.activeTab;

  @override
  int get tabIndex => widget.tabIndex;

  @override
  ValueListenable<bool>? get tabPreloadListenable => widget.preload;

  @override
  void initState() {
    super.initState();
    _filter.addListener(_onFilterChanged);
    widget.request?.addListener(_onRequestChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (shouldReadTab) _stream ??= _watchOverview();
  }

  @override
  void didUpdateWidget(covariant PlanPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request != widget.request) {
      oldWidget.request?.removeListener(_onRequestChanged);
      widget.request?.addListener(_onRequestChanged);
    }
    if (shouldReadTab) _stream ??= _watchOverview();
  }

  @override
  void dispose() {
    _filter.removeListener(_onFilterChanged);
    _filter.dispose();
    widget.request?.removeListener(_onRequestChanged);
    _itemsScroll.dispose();
    _goalsScroll.dispose();
    super.dispose();
  }

  Stream<PlanOverview> _watchOverview() {
    final filter = _filter.value;
    final watch = widget.watchOverview;
    if (watch != null) return watch(filter);
    return AppScope.of(context).study.plan.watchOverview(filter: filter);
  }

  /// 换一条订阅：筛选变化、首读失败后的重试都走这里。
  void _reload() {
    if (!mounted) return;
    setState(() {
      _stream = _watchOverview();
      _error = null;
    });
  }

  /// 一屏结果到达：清掉失败说明，再处理详情入口。界面由 `LiveView` 的 builder
  /// 用传入的 `data` 重建，这里不再另外 setState，一次结果只重建一次。
  ///
  /// 这一屏的目标顺手留给筛选面板与归属说法用；它们只在打开面板时读，不参与
  /// 列表的绘制。
  void _onOverview(PlanOverview overview) {
    _error = null;
    _goals = overview.goals;
    unawaited(_openInitial(overview));
  }

  /// 筛选变了：按新条件换一条订阅。条件来自筛选面板，安排页与查找页共用。
  void _onFilterChanged() => _reload();

  void _onReadError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取安排',
    kind: 'plan_read',
    next: '可以在页面内重试',
    show: (message) => _error = message,
  );

  /// 详情入口：先在这一份数据里找，找不到再补读一条。
  ///
  /// 查不到与读失败分开处理：查不到（例如已完成列表里的旧编号）保持现状、不打开
  /// 任何页面；读失败时记下说明，在详情页里就地显示，不再静默。
  Future<void> _openInitial(PlanOverview overview) async {
    final itemId = widget.initialItemId;
    if (itemId == null || _openedInitial) return;
    _openedInitial = true;
    final PlanItem? item;
    try {
      item = await _itemById(overview, itemId);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '读取事项详情',
        kind: 'plan_item_detail_read',
        kept: '安排与学习记录没有改动',
        next: retryNext,
      );
      setState(() => _openFailure = message);
      return;
    }
    if (!mounted || item == null) return;
    await _actions(overview).openItem(item);
  }

  /// 补读失败之后重试：重新走一遍详情入口，已经读到的说明先收起。
  void _retryOpenInitial(PlanOverview overview) {
    setState(() {
      _openedInitial = false;
      _openFailure = null;
    });
    unawaited(_openInitial(overview));
  }

  @override
  void onTabBecameActive() => _ensureOverviewStream();

  @override
  void onTabPreloadReady() => _ensureOverviewStream();

  void _ensureOverviewStream() {
    if (!mounted || !shouldReadTab) return;
    setState(() => _stream ??= _watchOverview());
  }

  void _onRequestChanged() {
    setState(() => _tab = 0);
    _ensureOverviewStream();
  }

  /// 已完成列表里可能读到的事项目前不在这一份数据里：先查已读到的，再补读。
  ///
  /// 补读的失败向上抛给 [openInitial]，由它转成说明；这里不把失败吞成“查不到”。
  Future<PlanItem?> _itemById(PlanOverview overview, String id) async {
    for (final item in overview.items) {
      if (item.id == id) return item;
    }
    return (widget.itemById ?? AppScope.of(context).study.plan.itemById)(id);
  }

  /// 页面的写入动作；每次重建换一份，页签按需调用。
  PlanActions _actions(PlanOverview? week) => PlanActions(
    context: context,
    week: week,
    goalName: (goalId) => _goalName(week, goalId),
    openStudy: openPlanItem,
    redo: (context, item) {
      final questionId = item.questionId;
      if (questionId == null) return Future.value();
      return openLearning(
        context,
        questionId,
        planItemId: item.id,
        reviewMode: true,
        startRedo: true,
      );
    },
    captureForItem: (context, item) => captureQuestion(
      context,
      planItemId: item.id,
      onOpenLearning: (id) => openLearning(context, id, planItemId: item.id),
    ),
    openDiscussion: openDiscussion,
    startReview: (goal) async {
      final ids = await AppScope.of(context).chat.learning
          .activeReviewIds(goalId: goal.id);
      if (!mounted) return;
      if (ids.isEmpty) {
        showToast(context, '这个目标下还没有可复习的题目。');
        return;
      }
      await openReviewRound(context, ids);
    },
  );

  String _goalName(PlanOverview? week, String? id) =>
      goalNameOf(week?.goals ?? const <LearningGoal>[], id);

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return TabScaffold(
      header: ZhixinHeader(
        nested: widget.initialItemId != null,
        showBack: widget.initialItemId != null,
        title: const Text(tabPlan),
        // 搜索与筛选收进标题栏右侧的动作胶囊，与记录页放在同一处；从一条具体
        // 事项推进来的详情页不摆这两个入口。
        actions: widget.initialItemId == null
            ? [
                ZhixinHeaderAction(
                  key: const ValueKey('plan-search-entry'),
                  icon: FLucideIcons.search,
                  tooltip: '搜索安排',
                  onPressed: () => openSearchPage(
                    context,
                    range: SearchRange.plan,
                    planFilter: _filter,
                  ),
                ),
                ZhixinHeaderAction(
                  key: const ValueKey('plan-filter-entry'),
                  icon: FLucideIcons.listFilter,
                  tooltip: '筛选安排',
                  active: _filter.value.isActive,
                  onPressed: _openFilterSheet,
                ),
              ]
            : const [],
      ),
      primaryScrollController: _tab == 0 ? _itemsScroll : _goalsScroll,
      child: TabbedPageFrame(
        tabBar: _tabBar(),
        child: _stream == null
            ? _loadingOverview(theme)
            : LiveView<PlanOverview>(
                stream: _stream,
                onData: _onOverview,
                onError: _onReadError,
                builder: (context, overview, loading) {
                  // 只用订阅传进来的这一份数据，不再读页面上的影子字段。首读的
                  // 骨架换成正文、换筛选或整库恢复后整屏换数据时淡入，与记录页、
                  // 材料页同一种写法，灰条不会在同一帧里变成标题与按钮。
                  return FadeIn(
                    trigger: (loading, overview != null, _filter.value),
                    playOnInit: false,
                    rise: false,
                    child: overview != null
                        ? _loadedOverview(theme, overview)
                        : _error == null && loading
                        ? _loadingOverview(theme)
                        : _errorNotice(theme),
                  );
                },
              ),
      ),
    );
  }

  /// 首读中的页面：页签先就位，读完只在下面换内容，页面不往下跳。骨架的左右
  /// 边距与读完之后一样。
  Widget _loadingOverview(ZhixinTheme theme) => SingleChildScrollView(
    child: ListSkeleton(
      rows: 3,
      padding: theme.space.pageInsets(
        top: theme.space.xs,
        bottom: theme.space.section + MediaQuery.paddingOf(context).bottom,
      ),
    ),
  );

  /// 首读失败时的一个出口：说明与重试留在同一处。
  Widget _errorNotice(ZhixinTheme theme) => ListView(
    padding: theme.space.pageInsets(
      top: theme.space.sm,
      bottom: theme.space.section + MediaQuery.paddingOf(context).bottom,
    ),
    children: [
      InlineNotice(message: _error ?? '安排读取失败，请刷新本机数据后重试。', onRetry: _reload),
    ],
  );

  /// 打开筛选面板：目标归属、状态与截止日期都在这一张面板里改。
  Future<void> _openFilterSheet() => showPlanFilterSheet(
    context,
    goals: _goals,
    filter: _filter.value,
    onSelected: (next) {
      if (next == _filter.value) return;
      _filter.value = next;
    },
  );

  /// 当前筛选的一句话：目标归属、状态与截止日期按固定次序拼起来。
  String get _filterSummary => [
    if (_filter.value.unassignedOnly)
      goalUnassigned
    else if (_filter.value.goalId != null)
      goalTagLabel(_goals, _filter.value.goalId),
    if (_filter.value.status case final status?) '状态：${status.label}',
    if (_filter.value.day case final day?) '日期：${dateText(day)}',
  ].join(' · ');

  Widget _loadedOverview(ZhixinTheme theme, PlanOverview overview) {
    final actions = _actions(overview);
    return Column(
      children: [
        if (_openFailure case final message?)
          Padding(
            padding: EdgeInsets.fromLTRB(
              theme.space.page,
              theme.space.xs,
              theme.space.page,
              0,
            ),
            child: InlineNotice(
              message: message,
              onRetry: () => _retryOpenInitial(overview),
            ),
          ),
        if (_error != null)
          Padding(
            padding: EdgeInsets.fromLTRB(
              theme.space.page,
              theme.space.xs,
              theme.space.page,
              0,
            ),
            child: InlineNotice(message: _error!, onRetry: _reload),
          ),
        // 筛过之后把条件写成一行，标题栏那一枚按钮只表示“有没有筛”。条件只
        // 作用于事项页签，切到目标时不显示；出现与收起按高度展开，列表不跳。
        ExpandReveal(
          visible: _tab == 0 && _filter.value.isActive,
          animateOnInit: true,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              theme.space.page,
              0,
              theme.space.page,
              theme.space.xs,
            ),
            child: FilterConditionLine(
              text: '当前筛选：$_filterSummary',
              onClear: () => _filter.value = PlanFilter.none,
            ),
          ),
        ),
        Expanded(
          child: TabSlideStack(
            index: _tab,
            children: [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: theme.space.page),
                key: const ValueKey('plan-tab-layer-0'),
                child: PlanItemsTab(
                  week: overview,
                  actions: actions,
                  visible: isTabActive && _tab == 0,
                  controller: _itemsScroll,
                  filter: _filter.value,
                  onClearFilter: () => _filter.value = PlanFilter.none,
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: theme.space.page),
                key: const ValueKey('plan-tab-layer-1'),
                child: PlanGoalsTab(
                  week: overview,
                  actions: actions,
                  controller: _goalsScroll,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _tabBar() => Builder(
    builder: (tabContext) => ZhixinSegmented<int>(
      segments: const [
        ZhixinSegment(
          value: 0,
          label: planTabItems,
          icon: FLucideIcons.listChecks,
        ),
        ZhixinSegment(value: 1, label: planTabGoals, icon: FLucideIcons.flag),
      ],
      selected: _tab,
      onChanged: (tab) {
        final target = tab == 0 ? _itemsScroll : _goalsScroll;
        final offset = target.hasClients ? target.offset : 0.0;
        ZhixinHeaderScrollScope.sync(tabContext, offset);
        setState(() => _tab = tab);
      },
    ),
  );
}
