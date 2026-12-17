import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/learning_service.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/question.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import 'discussion_activity.dart';
import '../shared/copy.dart';
import '../shared/failure_feedback.dart';
import '../design/filter_condition_line.dart';
import '../shared/format.dart';
import '../shared/goal_picker.dart';
import '../shared/live_view.dart';
import 'materials_list.dart';
import '../shared/search_page_frame.dart';
import 'navigation.dart';
import '../shared/paged_list.dart';
import 'plan_actions.dart';
import 'record_actions.dart';
import 'question_capture_button.dart';
import 'records_filter_sheet.dart';
import '../shared/tab_aware_state.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_segmented.dart';
import '../design/zhixin_toast.dart';

import '../../domain/rules/text.dart';

enum RecordsTab { all, questions, materials }

/// 从别的栏目跳到记录时的意图：切到哪个页签，以及这是第几次请求。
///
/// 三栏页面常驻、只建一次，跳转不再改构造参数，改用这个请求通知页面。
class RecordsRequest {
  const RecordsRequest(this.tab, this.sequence);

  final RecordsTab tab;

  /// 每次跳转加一；页面据此判断是不是新的一次请求。
  final int sequence;
}

/// 记录：按日期找回学习记录，也可以查看材料原文。
class RecordsPage extends StatefulWidget {
  const RecordsPage({
    super.key,
    required this.activeTab,
    this.tabIndex = 1,
    required this.request,
    required this.onOpenLearning,
    required this.onOpenDiscussion,
    this.onOpenLearningRedo,
    this.onStartQuestion,
    this.preload,
  });

  /// 底栏当前栏的下标；页面自己监听，父级切栏时不再重建这一栏。
  final ValueListenable<int> activeTab;
  final int tabIndex;

  /// 底栏放行预读时为真：首页读完之后在后台先订阅第一页，第一次切过来
  /// 直接是内容，不再在切栏动画里看一段骨架。
  final ValueListenable<bool>? preload;

  /// 从别的栏目跳到记录时带的意图：切到哪个页签，第几次请求。
  final ValueListenable<RecordsRequest> request;
  final VoidCallback? onStartQuestion;
  final Future<void> Function(String questionId) onOpenLearning;
  final Future<void> Function(String conversationId) onOpenDiscussion;

  /// 从记录直接进入“先不看上次”的独立重做。
  final Future<void> Function(String questionId)? onOpenLearningRedo;

  @override
  State<RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends State<RecordsPage>
    with TabAwareState<RecordsPage>, FailureReporting<RecordsPage> {
  final GlobalKey<MaterialListState> _materialsKey =
      GlobalKey<MaterialListState>();
  ValueListenable<int>? _dataVersion;

  /// 三个页签各用一条滚动控制器：页面里同时挂着几栏的列表，状态栏点击回顶
  /// 只应作用于当前页签，不能把其他栏也一起滚回开头。
  final ScrollController _allScroll = ScrollController();
  final ScrollController _questionsScroll = ScrollController();
  final ScrollController _materialsScroll = ScrollController();

  /// 一次读这么多条记录与对应的题目；再多由列表底部的入口继续读。
  static const _pageSize = 30;

  /// 目标归属、掌握度与知识点；筛选面板与列表读的是同一份条件。
  RecordsFilter _filter = RecordsFilter.none;
  RecordsTab _tab = RecordsTab.all;

  /// 进过的页签常驻：切回来不再重建，也不重新读取，滚动位置一并保住。
  final Set<RecordsTab> _visited = {RecordsTab.all};

  /// 已经处理到第几次跳转请求；用来忽略重复通知。
  int _seenRequest = 0;

  /// 当前筛选的第一页订阅；筛选一变就换一条流，旧订阅随页面一起退订。
  ///
  /// 第一页由数据层在写入之后重读，页面不再在别处保存之后自己重读
  /// （ADR-0014）；继续读取的页仍按屏幕上的入口逐页追加。
  Stream<RecordsView>? _stream;
  RecordsView? _view;

  /// 续读页与请求序号；第一页由订阅带回，去重、边界与在途结果的丢弃交给它。
  late final PagedList<ConversationRecord> _paged =
      PagedList<ConversationRecord>(
        key: (record) => record.id,
        pageSize: _pageSize,
        onChanged: () {
          if (mounted) setState(() {});
        },
      );

  /// 屏幕上正在显示的记录：第一页在前，继续读取的页去重之后接在后面。
  List<ConversationRecord> get _records => _paged.items;

  List<Question> get _questions => _view?.questions ?? const <Question>[];
  List<KnowledgeTag> get _tags => _view?.tags ?? const <KnowledgeTag>[];

  List<LearningGoal> get _goals => _view?.goals ?? const <LearningGoal>[];

  /// 第一页读取失败时就地说明；已经读出的内容保持不动。
  String? _notice;

  @override
  ValueListenable<int>? get tabActiveListenable => widget.activeTab;

  @override
  int get tabIndex => widget.tabIndex;

  @override
  ValueListenable<bool>? get tabPreloadListenable => widget.preload;

  @override
  void initState() {
    super.initState();
    _seenRequest = widget.request.value.sequence;
    widget.request.addListener(_onRequestChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    DiscussionActivity.generating.removeListener(repaintOnGeneratingChanged);
    DiscussionActivity.generating.addListener(repaintOnGeneratingChanged);
    // 截止小时改变与整库恢复都会推进数据版本；页面常驻，分组要跟着重画。
    final nextVersion = AppScope.of(context).dataVersion;
    if (_dataVersion != nextVersion) {
      _dataVersion?.removeListener(_onDataVersionChanged);
      _dataVersion = nextVersion..addListener(_onDataVersionChanged);
    }
    // 未显示的页面等底栏放行预读再订阅，不和首页的首读抢；切到记录时
    // 还没放行的，当场开始。材料页签同时建好，切过去直接是内容。
    if (shouldReadTab) _ensurePreloaded(notify: false);
  }

  @override
  void didUpdateWidget(covariant RecordsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request != widget.request) {
      oldWidget.request.removeListener(_onRequestChanged);
      widget.request.addListener(_onRequestChanged);
    }
  }

  @override
  void dispose() {
    widget.request.removeListener(_onRequestChanged);
    DiscussionActivity.generating.removeListener(repaintOnGeneratingChanged);
    _dataVersion?.removeListener(_onDataVersionChanged);
    _allScroll.dispose();
    _questionsScroll.dispose();
    _materialsScroll.dispose();
    super.dispose();
  }

  /// 当前筛选与分页条件对应的第一页读法。
  Stream<RecordsView> _createStream() {
    return AppScope.of(context).chat.learning
        .watchRecords(filter: _filter, limit: _pageSize);
  }

  /// 重新订阅第一页：筛选变化与读取失败后的重试都走这里。
  void _reload() {
    _paged.reset(notify: false);
    setState(() {
      _notice = null;
      _stream = _createStream();
    });
  }

  /// 第一页回来了：换掉屏幕上的一屏，上一次的失败说明随之收起。
  void _onRecords(RecordsView view) {
    _view = view;
    _notice = null;
    if (_paged.setFirst(view.records)) unawaited(_reloadOlder());
  }

  /// 按当前第一页重读已经翻过的那几页，条数与之前读到的相同。
  Future<void> _reloadOlder() {
    return _paged.reloadOlder((limit, anchor) async {
      // 续读页从第一页最后一条之后继续，按 (updated_at, id) 游标，不按行号偏移。
      final after = anchor == null ? null : _cursorAfter(anchor);
      final page = await AppScope.of(context).chat.learning
          .recordsView(filter: _filter, limit: limit, after: after);
      return page.records;
    });
  }

  void _onRecordsError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取学习记录',
    kind: 'records_read',
    kept: '当前筛选和已经读出的内容保持不变',
    next: retryInline,
    show: (message) => _notice = message,
  );

  /// 切到这一栏时接着订阅；常驻页签的内容不重读。
  @override
  void onTabBecameActive() {
    _ensurePreloaded();
    // 期间可能改过截止小时，切回来按当前口径重排一次分组。
    setState(() {});
  }

  void _onDataVersionChanged() {
    if (isTabActive && mounted) setState(() {});
  }

  /// 底栏放行预读：还没订阅的话现在在后台订阅第一页，材料页签一并建好，
  /// 两个页签第一次切过去都是内容。
  @override
  void onTabPreloadReady() {
    if (!shouldReadTab) return;
    _ensurePreloaded();
  }

  /// 现在可以读：学习记录与材料两个页签一起建起来，只建一次。
  void _ensurePreloaded({bool notify = true}) {
    final first = _stream == null;
    final materials = !_visited.contains(RecordsTab.materials);
    if (!first && !materials) return;
    void apply() {
      if (first) _stream = _createStream();
      if (materials) _visited.add(RecordsTab.materials);
    }

    if (notify) {
      setState(apply);
    } else {
      apply();
    }
  }

  /// 从首页跳到“材料”或“学习记录”：只切页签，常驻内容不重读。
  void _onRequestChanged() {
    final request = widget.request.value;
    if (!mounted || request.sequence == _seenRequest) return;
    _seenRequest = request.sequence;
    setState(() {
      _tab = request.tab;
      _visited.add(request.tab);
    });
  }

  /// 打开学习页或讨论页；返回之后记录随订阅自动更新。
  Future<void> _openLearning(String questionId) async {
    await widget.onOpenLearning(questionId);
  }

  Future<void> _openDiscussion(String conversationId) async {
    await widget.onOpenDiscussion(conversationId);
  }

  Future<void> _openLearningRedo(String questionId) async {
    final open = widget.onOpenLearningRedo;
    if (open == null) {
      await _openLearning(questionId);
      return;
    }
    await open(questionId);
  }

  /// 打开学习记录的搜索页。
  Future<void> _openSearch() {
    return openSearchPage(
      context,
      range: SearchRange.records,
      onOpenLearning: _openLearning,
      onOpenDiscussion: _openDiscussion,
      onOpenLearningRedo: _openLearningRedo,
    );
  }

  /// 这一条记录在排序键上的位置：`updated_at` 用库里的同一格式写成文本。
  ({String updatedAt, String id}) _cursorAfter(ConversationRecord record) => (
    updatedAt: formatDateTime(record.updatedAt ?? DateTime(1970)),
    id: record.id,
  );

  /// 继续读下一页；筛选条件与排序键不变，不会重复或漏掉记录。
  Future<void> _loadMore() async {
    await _paged.loadMore((limit, anchor) async {
      // 起点是已经读到的最后一条：按 (updated_at, id) 游标继续，写入与翻页并发
      // 时也不会因为行号移动而跳行。
      final after = anchor == null ? null : _cursorAfter(anchor);
      final page = await AppScope.of(context).chat.learning
          .recordsView(filter: _filter, limit: limit, after: after);
      return page.records;
    });
    if (!mounted || !_paged.loadMoreFailed) return;
    final message = describeFailure(
      context,
      _paged.loadError!,
      _paged.loadErrorStack!,
      action: '读取更多记录',
      kind: 'records_more',
      kept: '已经读出的内容保持不变',
      next: '可以再点一次继续读取',
    );
    showToast(context, message);
  }

  String _goalLabel(String? goalId) => goalNameOf(_goals, goalId);

  /// 下次复习日期按学习日口径写成“今天、明天或具体日期”。
  String _reviewDay(DateTime next) {
    final policy = AppScope.of(context).timePolicy;
    final days = policy
        .attributionDate(next)
        .difference(policy.attributionDate(policy.now))
        .inDays;
    if (days <= 0) return '今天';
    if (days == 1) return '明天';
    return dayLabel(next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final index = switch (_tab) {
      RecordsTab.all => 0,
      RecordsTab.questions => 1,
      RecordsTab.materials => 2,
    };
    return TabScaffold(
      // 只把当前页签的控制器交给外层：状态栏点击回顶因此只滚当前页签的列表。
      primaryScrollController: switch (_tab) {
        RecordsTab.all => _allScroll,
        RecordsTab.questions => _questionsScroll,
        RecordsTab.materials => _materialsScroll,
      },
      header: ZhixinHeader(
        nested: false,
        // 标题固定为“学习”：三个页签共用同一条标题栏，材料的导入入口放在材料
        // 列表的节标题上，不再随页签换标题。搜索与筛选都收进右侧的动作胶囊。
        title: const Text(tabLearning),
        actions: [
          ZhixinHeaderAction(
            key: const ValueKey('records-search-entry'),
            icon: FLucideIcons.search,
            tooltip: '搜索学习记录',
            onPressed: _openSearch,
          ),
          ZhixinHeaderAction(
            key: const ValueKey('records-filter-entry'),
            icon: FLucideIcons.listFilter,
            tooltip: '筛选学习记录',
            active: _filtered,
            onPressed: _openFilterSheet,
          ),
          if (_tab == RecordsTab.questions)
            ZhixinHeaderAction(
              key: const ValueKey('records-review-entry'),
              icon: FLucideIcons.refreshCw,
              tooltip: '开始主动复习',
              onPressed: _startActiveReview,
            ),
        ],
      ),
      child: TabbedPageFrame(
        tabBar: Builder(
          builder: (tabContext) => ZhixinSegmented<RecordsTab>(
            segments: const [
              ZhixinSegment(
                value: RecordsTab.all,
                label: recordsTabAll,
                icon: FLucideIcons.history,
              ),
              ZhixinSegment(
                value: RecordsTab.questions,
                label: recordsTabQuestions,
                icon: FLucideIcons.notebookPen,
              ),
              ZhixinSegment(
                value: RecordsTab.materials,
                label: recordsTabMaterials,
                icon: FLucideIcons.bookOpen,
              ),
            ],
            selected: _tab,
            onChanged: (tab) {
              final target = switch (tab) {
                RecordsTab.all => _allScroll,
                RecordsTab.questions => _questionsScroll,
                RecordsTab.materials => _materialsScroll,
              };
              final offset = target.hasClients ? target.offset : 0.0;
              ZhixinHeaderScrollScope.sync(tabContext, offset);
              setState(() {
                _tab = tab;
                _visited.add(tab);
              });
            },
          ),
        ),
        // 三个页签常驻，切换只换显示：各栏的滚动位置与已经读到的数据都留住，
        // 切回来不再整棵重建、不再重读。首次进入某页签时才把它建出来。
        child: TabSlideStack(
          index: index,
          children: [
            _allRecords(theme),
            _visited.contains(RecordsTab.questions)
                ? _questionsTab(theme)
                : const SizedBox.shrink(),
            if (_visited.contains(RecordsTab.materials))
              MaterialList(key: _materialsKey, controller: _materialsScroll)
            else
              const SizedBox.shrink(),
          ],
        ),
      ),
    );
  }

  /// 按当前筛选里的目标与标签开始一轮主动复习；掌握度不参与，已掌握题也能进。
  Future<void> _startActiveReview() async {
    final ids = await AppScope.of(context).chat.learning
        .activeReviewIds(goalId: _filter.goalId, tagIds: [?_filter.tagId]);
    if (!mounted) return;
    if (ids.isEmpty) {
      showToast(context, '没有符合条件的题目，先放宽目标或标签再试。');
      return;
    }
    await openReviewRound(context, ids);
  }

  bool get _filtered => _filter.isActive;

  /// 当前筛选的一句话：掌握度、知识点标签与目标归属按固定次序拼起来。
  String get _filterSummary => [
    if (_filter.mastery case final mastery?) '掌握度：${mastery.label}',
    if (_filter.tagId case final tagId?)
      '标签：${_tags.where((tag) => tag.id == tagId).map((tag) => tag.name).firstOrNull ?? tagId}',
    if (_filter.unassignedOnly)
      goalUnassigned
    else if (_filter.goalId != null)
      goalTagLabel(_goals, _filter.goalId),
  ].join(' · ');

  /// 应用一份新的筛选；条件没变时不动，变了按新条件换一次订阅。
  void _applyFilter(RecordsFilter next) {
    if (next == _filter) return;
    _filter = next;
    // 掌握度与知识点只筛题库；选了这两项就切到“题目与掌握度”，不再让
    // 全部记录页显示一份被过滤掉的会话流。
    if (next.mastery != null || next.tagId != null) {
      _tab = RecordsTab.questions;
      _visited.add(RecordsTab.questions);
    }
    _reload();
  }

  /// 打开记录筛选面板：掌握度、标签与目标归属都在这一张面板里改。
  Future<void> _openFilterSheet() {
    return showRecordsFilterSheet(
      context,
      goals: _goals,
      tags: _tags,
      masteryFilter: _filter.mastery,
      tagIdFilter: _filter.tagId,
      goalId: _filter.goalId,
      unassignedOnly: _filter.unassignedOnly,
      onMasterySelected: (mastery) =>
          _applyFilter(_filter.withMastery(mastery)),
      onTagSelected: (tagId) => _applyFilter(_filter.withTag(tagId)),
      onGoalSelected: (choice) => _applyFilter(
        _filter.withGoal(goalId: choice.goalId, unassigned: choice.unassigned),
      ),
      onCleared: () => _applyFilter(RecordsFilter.none),
    );
  }

  /// 筛选条件行：筛过之后把条件写成一行，标题栏那一枚按钮只表示“有没有筛”。
  ///
  /// 位置与查找页、安排页一致：都在内容区最上面，标题与列表排在它下面；条件行
  /// 随筛选出现与消失，按高度展开，下面的标题不整块下移。
  Widget _filterLine(ZhixinTheme theme) => ExpandReveal(
    visible: _filtered,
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
        onClear: () => _applyFilter(RecordsFilter.none),
      ),
    ),
  );

  /// 首读失败时的说明条：可重试，已经读出的内容不动。
  Widget _noticeLine(ZhixinTheme theme) {
    final notice = _notice;
    if (notice == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(left: theme.space.page, right: theme.space.page),
      child: InlineNotice(message: notice, onRetry: _reload),
    );
  }

  /// 首读占位：与记录卡片同高的静态骨架，读完原位替换并淡入。
  Widget _skeleton(ZhixinTheme theme) => SingleChildScrollView(
    child: ListSkeleton(
      rows: 3,
      padding: theme.space.pageInsets(
        top: theme.space.xs,
        bottom: theme.space.xl + MediaQuery.paddingOf(context).bottom,
      ),
    ),
  );

  /// 全部记录页签：只列学习主题流，题目在“题目与掌握度”里单独成页。
  Widget _allRecords(ZhixinTheme theme) {
    return Column(
      children: [
        _filterLine(theme),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: theme.space.page),
          child: const SectionHeading(first: true, title: recordsTabAll),
        ),
        Expanded(
          child: LiveView<RecordsView>(
            stream: _stream,
            onData: _onRecords,
            onError: _onRecordsError,
            builder: (context, view, loading) {
              final records = _records;
              // 提示条与列表都不依赖筛选条的位置，首读时只换下面的内容。
              return Column(
                children: [
                  _noticeLine(theme),
                  Expanded(
                    child: FadeIn(
                      trigger: (loading, _filter),
                      playOnInit: false,
                      child: loading
                          ? _skeleton(theme)
                          : records.isEmpty
                          ? SingleChildScrollView(
                              padding: theme.space.pageInsets(
                                top: theme.space.xs,
                                bottom:
                                    theme.space.xl +
                                    MediaQuery.paddingOf(context).bottom,
                              ),
                              child: _filtered
                                  ? EmptyCard.filtered(
                                      title: '没有符合筛选的记录',
                                      description: '可以调整筛选条件，查看其他记录。',
                                      onClear: () =>
                                          _applyFilter(RecordsFilter.none),
                                    )
                                  : EmptyCard(
                                      icon: FLucideIcons.messageCircle,
                                      title: emptyRecords,
                                      description: '讨论都会保存在这里，题目在“题目与掌握度”里。',
                                      action: forui.FButton(
                                        variant: forui.FButtonVariant.secondary,
                                        mainAxisSize: MainAxisSize.min,
                                        onPress: widget.onStartQuestion,
                                        child: const Text('提出问题'),
                                      ),
                                    ),
                            )
                          : _recordList(theme, records),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  /// 题目与掌握度页签：题干摘要、最近作答结论与下次复习日期。
  Widget _questionsTab(ZhixinTheme theme) {
    return Column(
      children: [
        _filterLine(theme),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: theme.space.page),
          child: SectionHeading(
            first: true,
            title: recordsTabQuestions,
            action: SectionLink(
              label: '贴一道题',
              icon: FLucideIcons.imagePlus,
              onPressed: () =>
                  captureQuestion(context, onOpenLearning: _openLearning),
            ),
          ),
        ),
        Expanded(
          child: LiveView<RecordsView>(
            stream: _stream,
            onData: _onRecords,
            onError: _onRecordsError,
            builder: (context, view, loading) {
              final questions = _questions;
              return Column(
                children: [
                  _noticeLine(theme),
                  Expanded(
                    child: FadeIn(
                      trigger: (loading, _filter),
                      playOnInit: false,
                      child: loading
                          ? _skeleton(theme)
                          : questions.isEmpty
                          ? SingleChildScrollView(
                              padding: theme.space.pageInsets(
                                top: theme.space.xs,
                                bottom:
                                    theme.space.xl +
                                    MediaQuery.paddingOf(context).bottom,
                              ),
                              child: _filtered
                                  ? EmptyCard.filtered(
                                      title: '没有符合筛选的题目',
                                      description: '可以调整掌握度、知识点或目标归属。',
                                      onClear: () =>
                                          _applyFilter(RecordsFilter.none),
                                    )
                                  : EmptyCard(
                                      icon: FLucideIcons.notebookPen,
                                      title: '还没有题目',
                                      description: '提问、拍题与贴一道题都会把题目和掌握度记在这里。',
                                      action: forui.FButton(
                                        variant: forui.FButtonVariant.secondary,
                                        mainAxisSize: MainAxisSize.min,
                                        onPress: () => captureQuestion(
                                          context,
                                          onOpenLearning: _openLearning,
                                        ),
                                        child: const Text('贴一道题'),
                                      ),
                                    ),
                            )
                          : _questionOnlyList(theme, questions),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _recordList(ZhixinTheme theme, Iterable<ConversationRecord> records) {
    final questionByConversation = <String, Question>{};
    for (final question in _questions) {
      final conversationId = question.conversationId;
      if (conversationId == null) continue;
      questionByConversation.putIfAbsent(conversationId, () => question);
    }
    final items = <({DateTime date, ConversationRecord record})>[
      for (final record in records)
        (
          date:
              record.lastMessageAt ??
              record.updatedAt ??
              record.createdAt ??
              DateTime(1970),
          record: record,
        ),
    ]..sort((a, b) => b.date.compareTo(a.date));

    final groups = <String, List<ConversationRecord>>{};
    final policy = AppScope.of(context).timePolicy;
    final today = policy.attributionDate(policy.now);
    for (final entry in items) {
      final key = entry.date.year <= 1970
          ? '更早'
          : relativeDayHeading(policy.attributionDate(entry.date), now: today);
      groups.putIfAbsent(key, () => []).add(entry.record);
    }

    const sliceThreshold = 6;
    final dividerIndent = LeadingIcon.indentOf(context);
    final rows =
        <
          ({
            String? heading,
            List<ConversationRecord>? group,
            ConversationRecord? record,
            int index,
            int count,
          })
        >[
          for (final entry in groups.entries) ...[
            (heading: entry.key, group: null, record: null, index: 0, count: 0),
            if (entry.value.length <= sliceThreshold)
              (
                heading: null,
                group: entry.value,
                record: null,
                index: 0,
                count: entry.value.length,
              )
            else
              for (var i = 0; i < entry.value.length; i++)
                (
                  heading: null,
                  group: null,
                  record: entry.value[i],
                  index: i,
                  count: entry.value.length,
                ),
          ],
        ];
    Widget buildEntry(ConversationRecord record) =>
        _recordTile(theme, record, questionByConversation[record.id]);

    return AutoLoadMore(
      enabled: _paged.hasMore && !_paged.loadingMore,
      onLoadMore: _loadMore,
      child: ListView.builder(
        controller: _allScroll,
        padding: EdgeInsets.fromLTRB(
          theme.space.page,
          theme.space.xs,
          theme.space.page,
          theme.space.xl + MediaQuery.paddingOf(context).bottom,
        ),
        itemCount: rows.length + (_paged.hasMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == rows.length) {
            return LoadMoreFooter(
              label: '读取更早的记录',
              loading: _paged.loadingMore,
              onPressed: _loadMore,
            );
          }
          final item = rows[index];
          if (item.heading != null) {
            return Padding(
              padding: EdgeInsets.only(
                top: theme.space.md,
                bottom: theme.space.xs,
                left: 2,
              ),
              child: Text(
                item.heading!,
                style: theme.text.labelLarge.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            );
          }
          if (item.group != null) {
            return GroupCard(
              dividerIndent: dividerIndent,
              children: [for (final entry in item.group!) buildEntry(entry)],
            );
          }
          return GroupCardSlice(
            index: item.index,
            count: item.count,
            dividerIndent: dividerIndent,
            child: buildEntry(item.record!),
          );
        },
      ),
    );
  }

  Widget _questionOnlyList(ZhixinTheme theme, List<Question> questions) {
    final groups = <String, List<Question>>{};
    final policy = AppScope.of(context).timePolicy;
    final today = policy.attributionDate(policy.now);
    for (final question in questions) {
      final date =
          question.lastAttemptedAt ?? question.updatedAt ?? question.createdAt;
      final key = date == null
          ? '更早'
          : relativeDayHeading(policy.attributionDate(date), now: today);
      groups.putIfAbsent(key, () => []).add(question);
    }
    final entries = groups.entries.toList(growable: false);
    return ListView.builder(
      controller: _questionsScroll,
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        theme.space.xs,
        theme.space.page,
        theme.space.xl + MediaQuery.paddingOf(context).bottom,
      ),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final group = entries[index];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.only(
                top: theme.space.md,
                bottom: theme.space.xs,
                left: 2,
              ),
              child: Text(
                group.key,
                style: theme.text.labelLarge.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
            GroupCard(
              dividerIndent: LeadingIcon.indentOf(context),
              children: [
                for (final question in group.value)
                  _standaloneQuestionTile(theme, question),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _standaloneQuestionTile(ZhixinTheme theme, Question question) {
    final attempt = question.lastAttempt;
    final openDraft = question.openDraft;
    final hasDraft = openDraft != null;
    final answer = attempt?.answerText.trim() ?? '';
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final submittedAt = attempt?.submittedAt;
    final footer = [
      _goalLabel(question.goalId),
      if (submittedAt != null) '作答于 ${shortTime(submittedAt)}',
      if (question.nextReviewAt case final next?) '下次复习 ${_reviewDay(next)}',
    ].join('，');
    return ZhixinInteractiveRow(
      rowKey: ValueKey('question-row-${question.id}'),
      previewTitle: question.displayStem,
      previewSubtitle: footer,
      clipRadius: BorderRadius.zero,
      leadingSwipe: ZhixinSwipeAction(
        label: hasDraft ? '继续作答' : '去作答',
        icon: FLucideIcons.notebookPen,
        onTriggered: () => _openLearning(question.id),
      ),
      contextActions: [
        ZhixinContextAction(
          label: hasDraft ? '继续作答' : '去作答',
          icon: FLucideIcons.notebookPen,
          onSelected: () => _openLearning(question.id),
        ),
        if (!hasDraft && attempt?.submitted == true)
          ZhixinContextAction(
            label: '复查（先不看上次）',
            icon: FLucideIcons.rotateCcw,
            onSelected: () => _openLearningRedo(question.id),
          ),
        if (question.conversationId case final convId?)
          ZhixinContextAction(
            label: '打开讨论',
            icon: FLucideIcons.messageCircle,
            onSelected: () => _openDiscussion(convId),
          ),
        ZhixinContextAction(
          label: '删除题目',
          icon: FLucideIcons.trash2,
          destructive: true,
          onSelected: () => _deleteQuestion(question),
        ),
      ],
      child: GroupRow(
        leading: LeadingIcon(
          FLucideIcons.notebookPen,
          tone: hasDraft ? TagTone.attention : TagTone.accent,
        ),
        title: question.displayStem,
        titleWidget: Text(
          question.displayStem,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitleWidget: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TagRow(
              children: [
                StatusTag(
                  question.mastery.label,
                  tone: question.mastery == QuestionMastery.mastered
                      ? TagTone.muted
                      : TagTone.accent,
                ),
                if (hasDraft) const StatusTag('未提交草稿', tone: TagTone.attention),
                for (final tag in question.tags.take(3)) StatusTag(tag.name),
              ],
            ),
            if (answer.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: theme.space.xs),
                child: Text(
                  '作答：${plainSummary(answer)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurface,
                  ),
                ),
              ),
            Padding(
              padding: EdgeInsets.only(top: theme.space.xs),
              child: Text(footer, maxLines: 1, style: muted),
            ),
          ],
        ),
        suffix: moreMenu(
          itemsBuilder: () => [
            ZhixinMenuItem(
              label: hasDraft ? '继续作答' : '去作答',
              onSelected: () => _openLearning(question.id),
            ),
            if (!hasDraft && attempt?.submitted == true)
              ZhixinMenuItem(
                label: '复查（先不看上次）',
                onSelected: () => _openLearningRedo(question.id),
              ),
            if (question.conversationId case final convId?)
              ZhixinMenuItem(
                label: '打开讨论',
                onSelected: () => _openDiscussion(convId),
              ),
            ZhixinMenuItem(
              label: '删除题目',
              onSelected: () => _deleteQuestion(question),
            ),
            ZhixinMenuItem(
              label: '关联已有事项',
              onSelected: () => PlanActions.linkRecord(
                context,
                question.conversationId,
                questionId: question.id,
              ),
            ),
          ],
        ),
        onPress: () => _openLearning(question.id),
      ),
    );
  }

  Future<void> _changeGoal(ConversationRecord record) async {
    await RecordActions(context: context, goals: _goals).changeGoal(record.id);
  }

  String _recordTitle(ConversationRecord record, [Question? question]) =>
      record.title.trim().isNotEmpty
      ? record.title.trim()
      : (question?.displayStem ?? record.displayTitle);

  /// 清空一条学习记录；消息与作答一起删除。
  Future<void> _clear(ConversationRecord record) async {
    await RecordActions(
      context: context,
      goals: _goals,
    ).clear(conversationId: record.id, title: _recordTitle(record));
  }

  /// 删除题目：题目移入回收站，历史作答与标签关联保留在库里。
  Future<void> _deleteQuestion(Question question) async {
    final stem = question.stem.trim();
    final title = stem.isEmpty
        ? '这道题'
        : (stem.length > 20 ? '${stem.substring(0, 20)}…' : stem);
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除「$title」',
      content: const Text('题目会移入回收站并保留 30 天，可以在“我的 → 回收站”还原。'),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      final result = await AppScope.of(context).chat.learning
          .deleteQuestion(question.id);
      if (!mounted) return;
      final receiptId = result.receiptId;
      if (receiptId != null) {
        showActionToast(
          context,
          '已把题目移入回收站',
          label: '撤销',
          onPressed: () => undoCommitWithFeedback(context, receiptId),
        );
      } else {
        showToast(context, result.skippedReason ?? '这道题已经删除');
      }
    } catch (error, stack) {
      if (!mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '删除这道题',
        kind: 'question_delete',
        kept: '这道题还在题库里',
      );
    }
  }

  /// 一条学习记录：标题下先列类型与状态标签，再给最近一次提问或作答，最后一行写消息数、归属与时间。
  Widget _recordTile(
    ZhixinTheme theme,
    ConversationRecord record,
    Question? question,
  ) {
    final title = _recordTitle(record, question);
    final preview = (record.preview ?? '').trim();
    final hasDraft = question?.hasOpenDraft ?? false;
    final attempt = question?.lastAttempt;
    final answer = attempt?.answerText.trim();
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final submittedAt = question == null || hasDraft
        ? null
        : attempt?.submittedAt;
    final footer = [
      '${record.messageCount} 条消息',
      _goalLabel(record.goalId),
      if (submittedAt != null) '作答于 ${shortTime(submittedAt)}',
    ].join('，');
    final active = hasDraft || record.open;
    return ZhixinInteractiveRow(
      rowKey: ValueKey('record-row-${record.id}'),
      previewTitle: title,
      previewSubtitle: footer,
      clipRadius: BorderRadius.zero,
      leadingSwipe: ZhixinSwipeAction(
        label: question != null ? (hasDraft ? '继续作答' : '去作答') : '打开讨论',
        icon: question != null
            ? FLucideIcons.notebookPen
            : FLucideIcons.messageCircle,
        onTriggered: () => question != null
            ? _openLearning(question.id)
            : _openDiscussion(record.id),
      ),
      trailingSwipe: ZhixinSwipeAction(
        label: '清空',
        icon: FLucideIcons.trash2,
        destructive: true,
        onTriggered: () => _clear(record),
      ),
      contextActions: [
        if (question != null)
          ZhixinContextAction(
            label: hasDraft ? '继续作答' : '去作答',
            icon: FLucideIcons.notebookPen,
            onSelected: () => _openLearning(question.id),
          ),
        if (question != null && !hasDraft && attempt?.submitted == true)
          ZhixinContextAction(
            label: '复查（先不看上次）',
            icon: FLucideIcons.rotateCcw,
            onSelected: () => _openLearningRedo(question.id),
          ),
        ZhixinContextAction(
          label: '打开讨论',
          icon: FLucideIcons.messageCircle,
          onSelected: () => _openDiscussion(record.id),
        ),
        ZhixinContextAction(
          label: '关联已有事项',
          icon: FLucideIcons.calendarPlus,
          onSelected: () => PlanActions.linkRecord(
            context,
            record.id,
            questionId: question?.id,
          ),
        ),
        ZhixinContextAction(
          label: '改归属',
          icon: FLucideIcons.folderInput,
          onSelected: () => _changeGoal(record),
        ),
        if (question != null)
          ZhixinContextAction(
            label: '删除题目',
            icon: FLucideIcons.trash2,
            destructive: true,
            onSelected: () => _deleteQuestion(question),
          ),
        ZhixinContextAction(
          label: '清空记录',
          icon: FLucideIcons.trash2,
          destructive: true,
          onSelected: () => _clear(record),
        ),
      ],
      child: GroupRow(
        leading: LeadingIcon(
          question != null
              ? FLucideIcons.notebookPen
              : FLucideIcons.messageCircle,
          tone: hasDraft
              ? TagTone.attention
              : active
              ? TagTone.accent
              : TagTone.muted,
        ),
        title: title,
        titleWidget: ZhixinHero(
          tag: ZhixinHeroTags.continueEntry(record.id),
          child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        subtitleWidget: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TagRow(
              children: [
                if (question != null) ...[
                  const StatusTag('题目'),
                  hasDraft
                      ? const StatusTag('未提交草稿', tone: TagTone.attention)
                      : StatusTag(
                          question.mastery.label,
                          tone: question.mastery == QuestionMastery.mastered
                              ? TagTone.muted
                              : TagTone.accent,
                        ),
                ] else ...[
                  const StatusTag('讨论'),
                  StatusTag(
                    record.open ? '进行中' : '已结束',
                    tone: record.open ? TagTone.accent : TagTone.muted,
                  ),
                ],
                if (DiscussionActivity.isGenerating(record.id))
                  const StatusTag('正在生成回答', tone: TagTone.accent),
                if (record.hasMaterial)
                  StatusTag(record.materialLabel, icon: FLucideIcons.bookOpen),
              ],
            ),
            if (preview.isNotEmpty && preview != title)
              Padding(
                padding: EdgeInsets.only(top: theme.space.xs),
                child: Text(
                  preview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ),
            if (answer != null && answer.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: theme.space.xs),
                child: Text(
                  '作答：${plainSummary(answer)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurface,
                  ),
                ),
              ),
            if (attempt != null &&
                attempt.submitted &&
                attempt.modelResult != null &&
                attempt.modelResult != AttemptModelResult.unknown)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '批改：${attempt.modelResult!.label}'
                  '${attempt.judgmentLabel.isEmpty ? '' : '（${attempt.judgmentLabel}）'}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              ),
            Padding(
              padding: EdgeInsets.only(top: theme.space.xs),
              child: Text(
                footer,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: muted,
              ),
            ),
            if (hasDraft)
              Padding(
                padding: EdgeInsets.only(top: theme.space.sm),
                child: forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => _openLearning(question!.id),
                  prefix: const Icon(FLucideIcons.notebookPen),
                  child: const Text('继续作答'),
                ),
              ),
          ],
        ),
        suffix: moreMenu(
          itemsBuilder: () => [
            if (question != null && !hasDraft)
              ZhixinMenuItem(
                label: '去作答',
                onSelected: () => _openLearning(question.id),
              ),
            if (question != null && !hasDraft && attempt?.submitted == true)
              ZhixinMenuItem(
                label: '复查（先不看上次）',
                onSelected: () => _openLearningRedo(question.id),
              ),
            if (hasDraft)
              ZhixinMenuItem(
                label: '打开讨论',
                onSelected: () => _openDiscussion(record.id),
              ),
            ZhixinMenuItem(
              label: '关联已有事项',
              onSelected: () => PlanActions.linkRecord(
                context,
                record.id,
                questionId: question?.id,
              ),
            ),
            ZhixinMenuItem(label: '改归属', onSelected: () => _changeGoal(record)),
            ZhixinMenuItem(label: '清空记录', onSelected: () => _clear(record)),
          ],
        ),
        onPress: () => question != null
            ? _openLearning(question.id)
            : _openDiscussion(record.id),
      ),
    );
  }
}
