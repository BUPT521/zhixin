import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../app_scope.dart';
import '../application/learning_service.dart';
import '../application/paged_result.dart';
import '../domain/models/assessment.dart';
import '../domain/models/conversation.dart';
import '../domain/models/question.dart';
import '../domain/models/study.dart';
import '../domain/rules/time_format.dart';
import 'discussion_activity.dart';
import 'copy.dart';
import 'data_version_watcher.dart';
import 'failure_feedback.dart';
import 'format.dart';
import 'goal_picker.dart';
import 'live_view.dart';
import 'materials_list.dart';
import 'navigation.dart';
import 'question_capture_button.dart';
import 'tab_aware_state.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_filter.dart';
import 'zhixin_header.dart';
import 'zhixin_list_actions.dart';
import 'zhixin_menu.dart';
import 'zhixin_segmented.dart';
import 'zhixin_toast.dart';

import '../domain/rules/text.dart';

enum RecordsTab { learning, materials }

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
    with DataVersionWatcher<RecordsPage>, TabAwareState<RecordsPage> {
  final GlobalKey<MaterialListState> _materialsKey =
      GlobalKey<MaterialListState>();
  final TextEditingController _searchHint = TextEditingController();

  /// 两个页签各用一条滚动控制器：页面里同时挂着两栏的列表，状态栏点击回顶
  /// 只应作用于当前页签，不能把另一栏也一起滚回开头。
  final ScrollController _learningScroll = ScrollController();
  final ScrollController _materialsScroll = ScrollController();

  static const _answerFilters = ['wrong', 'unjudged', 'correct', 'open'];

  /// 一次读这么多条记录与对应的题目；再多由列表底部的入口继续读。
  static const _pageSize = 30;

  String? _answerFilter;
  String? _goalFilter;
  bool _unassignedOnly = false;
  RecordsTab _tab = RecordsTab.learning;

  /// 进过的页签常驻：切回来不再重建，也不重新读取，滚动位置一并保住。
  final Set<RecordsTab> _visited = {RecordsTab.learning};

  /// 已经处理到第几次跳转请求；用来忽略重复通知。
  int _seenRequest = 0;

  /// 当前筛选的第一页订阅；筛选一变就换一条流，旧订阅随页面一起退订。
  ///
  /// 第一页由数据层在写入之后重读，页面不再在别处保存之后自己重读
  /// （ADR-0014）；继续读取的页仍按屏幕上的入口逐页追加。
  Stream<RecordsView>? _stream;
  RecordsView? _view;

  /// 继续读取的页；第一页由订阅带回，这里只保存接着往后读到的记录。
  ///
  /// 追加与按键去重交给 [PagedResult]，屏幕上的一列由第一页接上它得到。
  PagedResult<ConversationRecord> _older =
      const PagedResult<ConversationRecord>();
  Map<String, QuestionRow> _olderQuestions = const {};
  Map<String, List<Assessment>> _olderAssessments = const {};
  bool _hasMore = false;
  bool _loadingMore = false;

  /// 第一页之外的续读请求序号：重读与继续读取共用，晚到的结果按它丢弃。
  int _olderRequest = 0;

  /// 第一页读取失败时就地说明；已经读出的内容保持不动。
  String? _notice;

  @override
  ValueListenable<int>? get tabActiveListenable => widget.activeTab;

  @override
  int get tabIndex => widget.tabIndex;

  @override
  ValueListenable<bool>? get tabPreloadListenable => widget.preload;

  /// 屏幕上正在显示的记录：第一页在前，继续读取的页去重之后接在后面。
  List<ConversationRecord> get _records {
    final first = _view?.records ?? const <ConversationRecord>[];
    if (_older.isEmpty) return first;
    return PagedResult<ConversationRecord>(items: first)
        .append(_older, key: (record) => record.id)
        .items;
  }

  Map<String, QuestionRow> get _questions => {
    ...?_view?.questions,
    ..._olderQuestions,
  };

  Map<String, List<Assessment>> get _assessments => {
    ...?_view?.assessments,
    ..._olderAssessments,
  };

  List<LearningGoal> get _goals => _view?.goals ?? const <LearningGoal>[];

  @override
  void initState() {
    super.initState();
    _seenRequest = widget.request.value.sequence;
    widget.request.addListener(_onRequestChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    DiscussionActivity.generating.removeListener(_onGeneratingChanged);
    DiscussionActivity.generating.addListener(_onGeneratingChanged);
    // 截止小时改变与整库恢复都会推进数据版本；页面常驻，分组要跟着重画。
    watchDataVersion(AppScope.of(context).dataVersion);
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
    DiscussionActivity.generating.removeListener(_onGeneratingChanged);
    _searchHint.dispose();
    _learningScroll.dispose();
    _materialsScroll.dispose();
    super.dispose();
  }

  /// 当前筛选与分页条件对应的第一页读法。
  Stream<RecordsView> _createStream() {
    return AppScope.of(context).chat.learning.watchRecords(
      goalId: _goalFilter,
      unassignedOnly: _unassignedOnly,
      answerStatus: _answerFilter,
      limit: _pageSize,
    );
  }

  /// 重新订阅第一页：筛选变了与右上角的刷新按钮都走这里。
  void _reload() {
    setState(() {
      _notice = null;
      _older = const PagedResult<ConversationRecord>();
      _olderQuestions = const {};
      _olderAssessments = const {};
      _hasMore = false;
      _loadingMore = false;
      _stream = _createStream();
    });
  }

  /// 第一页回来了：换掉屏幕上的一屏，上一次的失败说明随之收起。
  ///
  /// 已经翻过页时，续读页也要跟着重读：第一页之外的边界随新数据移动，旧页里
  /// 的行还可能被修改或删除，只换第一页会让已经不在库里的记录留在屏幕上，下一次
  /// 继续读取的起点也会错开。
  void _onRecords(RecordsView view) {
    _view = view;
    _notice = null;
    if (_older.isEmpty) {
      _hasMore = view.records.length == _pageSize;
      return;
    }
    unawaited(_reloadOlder());
  }

  /// 按当前第一页重读已经翻过的那几页，条数与之前读到的相同。
  Future<void> _reloadOlder() async {
    final count = _older.items.length;
    if (count == 0) return;
    final firstPage = _view?.records ?? const <ConversationRecord>[];
    if (firstPage.isEmpty) return;
    final request = ++_olderRequest;
    // 续读页从第一页最后一条之后继续，按 (updated_at, id) 游标，不按行号偏移。
    final after = _cursorAfter(firstPage.last);
    try {
      final page = await AppScope.of(context).chat.learning.recordsView(
        goalId: _goalFilter,
        unassignedOnly: _unassignedOnly,
        answerStatus: _answerFilter,
        limit: count,
        after: after,
      );
      if (!mounted || request != _olderRequest) return;
      setState(() {
        _older = PagedResult<ConversationRecord>(
          items: page.records,
          hasMore: page.records.length == count,
          nextOffset: count,
        );
        _olderQuestions = page.questions;
        _olderAssessments = page.assessments;
        _hasMore = page.records.length == count;
        _loadingMore = false;
      });
    } catch (_) {
      // 续读页的重读失败不打扰已经显示的第一页；下一次写入或用户点“读取更多”
      // 时再试。
    }
  }

  void _onRecordsError(Object error, StackTrace stack) {
    if (!mounted) return;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '读取学习记录',
      kind: 'records_read',
      kept: '当前筛选和已经读出的内容保持不变',
      next: '可以点重试再读一次',
    );
    setState(() => _notice = message);
  }

  /// 切到这一栏时接着订阅；常驻页签的内容不重读。
  @override
  void onTabBecameActive() {
    _ensurePreloaded();
    // 期间可能改过截止小时，切回来按当前口径重排一次分组。
    setState(() {});
    if (_tab == RecordsTab.materials) _materialsKey.currentState?.reload();
  }

  @override
  bool get dataVersionActive => isTabActive;

  /// 截止小时变化与撤销之后换掉分组口径；列表数据由订阅重读，这里只重画分组。
  @override
  void onDataVersionChanged() => setState(() {});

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

  /// 生成开始或结束时重画记录；消息数与摘要等下次读取列表时更新。
  void _onGeneratingChanged() {
    if (!mounted || !isTabActive) return;
    setState(() {});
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
    return openRecordsSearch(
      context,
      onOpenLearning: _openLearning,
      onOpenDiscussion: _openDiscussion,
    );
  }

  /// 这一条记录在排序键上的位置：`updated_at` 用库里的同一格式写成文本。
  ({String updatedAt, String id}) _cursorAfter(ConversationRecord record) => (
    updatedAt: formatDateTime(record.updatedAt ?? DateTime(1970)),
    id: record.id,
  );

  /// 继续读下一页；筛选条件与排序键不变，不会重复或漏掉记录。
  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    final request = ++_olderRequest;
    // 起点是已经读到的最后一条：按 (updated_at, id) 游标继续，写入与翻页并发
    // 时也不会因为行号移动而跳行。
    final loaded = [...?_view?.records, ..._older.items];
    if (loaded.isEmpty) return;
    final after = _cursorAfter(loaded.last);
    setState(() => _loadingMore = true);
    try {
      final page = await AppScope.of(context).chat.learning.recordsView(
        goalId: _goalFilter,
        unassignedOnly: _unassignedOnly,
        answerStatus: _answerFilter,
        limit: _pageSize,
        after: after,
      );
      if (!mounted) return;
      if (request != _olderRequest) {
        // 期间第一页被写入触发了续读页重读，这一页的结果已经过时。
        setState(() => _loadingMore = false);
        return;
      }
      setState(() {
        _older = _older.append(
          PagedResult<ConversationRecord>(
            items: page.records,
            hasMore: page.records.length == _pageSize,
            nextOffset: loaded.length + page.records.length,
          ),
          key: (record) => record.id,
        );
        _hasMore = _older.hasMore;
        _olderQuestions = {..._olderQuestions, ...page.questions};
        _olderAssessments = {..._olderAssessments, ...page.assessments};
        _loadingMore = false;
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      final message = describeFailure(
        context,
        error,
        stack,
        action: '读取更多记录',
        kind: 'records_more',
        kept: '已经读出的内容保持不变',
        next: '可以再点一次继续读取',
      );
      showToast(context, message);
    }
  }

  String _goalLabel(String? goalId) {
    if (goalId == null) return '无归属';
    return _goals.where((goal) => goal.id == goalId).firstOrNull?.title ??
        '目标已删除';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final learning = _tab == RecordsTab.learning;
    return TabScaffold(
      // 只把当前页签的控制器交给外层：状态栏点击回顶因此只滚当前页签的列表。
      primaryScrollController: learning ? _learningScroll : _materialsScroll,
      header: ZhixinHeader(
        nested: false,
        // 标题固定为“记录”：两个页签共用同一条标题栏，材料的导入入口放在材料
        // 列表的节标题上，不再随页签换标题。
        title: const Text(tabRecords),
        actions: [
          ZhixinHeaderAction(
            icon: FLucideIcons.network,
            tooltip: '语义索引',
            onPressed: () => openEmbeddingSettings(context),
          ),
          ZhixinHeaderAction(
            icon: FLucideIcons.refreshCw,
            tooltip: '刷新记录',
            onPressed: () {
              if (_tab == RecordsTab.materials) {
                _materialsKey.currentState?.reload();
              } else {
                _reload();
              }
            },
          ),
        ],
      ),
      child: TabbedPageFrame(
        // 两个页签共用一条搜索入口，点开都进同一个查找页：材料不在列表里
        // 就地筛选，查找范围在查找页里选。
        searchField: ZhixinSearchField(
          key: const ValueKey('records-search-entry'),
          controller: _searchHint,
          readOnly: true,
          onTap: _openSearch,
          hint: '搜索讨论、题目或材料原文',
        ),
        tabBar: Builder(
          builder: (tabContext) => ZhixinSegmented<RecordsTab>(
            segments: const [
              ZhixinSegment(
                value: RecordsTab.learning,
                label: recordsTabLearning,
                icon: FLucideIcons.history,
              ),
              ZhixinSegment(
                value: RecordsTab.materials,
                label: recordsTabMaterials,
                icon: FLucideIcons.bookOpen,
              ),
            ],
            selected: _tab,
            onChanged: (tab) {
              final target = tab == RecordsTab.learning
                  ? _learningScroll
                  : _materialsScroll;
              final offset = target.hasClients ? target.offset : 0.0;
              ZhixinHeaderScrollScope.sync(tabContext, offset);
              setState(() {
                _tab = tab;
                _visited.add(tab);
              });
            },
          ),
        ),
        // 两个页签常驻，切换只换显示：材料列表的滚动位置与已经读到的
        // 数据都留住，切回来不再整棵重建、不再重读。首次进入某页签时
        // 才把它建出来。换页签时新页签从切换方向滑入。
        child: TabSlideStack(
          index: learning ? 0 : 1,
          children: [
            _learningRecords(theme),
            if (_visited.contains(RecordsTab.materials))
              MaterialList(key: _materialsKey, controller: _materialsScroll)
            else
              const SizedBox.shrink(),
          ],
        ),
      ),
    );
  }

  bool get _filtered =>
      _goalFilter != null || _unassignedOnly || _answerFilter != null;

  void _setGoalFilter({String? goalId, bool unassigned = false}) {
    setState(() {
      _goalFilter = unassigned ? null : goalId;
      _unassignedOnly = unassigned;
    });
    _reload();
  }

  void _setAnswerFilter(String? status) {
    setState(() => _answerFilter = status);
    _reload();
  }

  /// 筛选只占一行：作答状态与目标归属两枚筛选按钮，放不下时换行。
  ///
  /// 两枚按钮统一用 [ZhixinFilterMenu]：图标 + “标签：当前值” + 下箭头，不是
  /// 默认值时改用次色底。原来作答状态用下拉、归属用一排横向滚动的芯片，两种
  /// 控件混在一行里，滚动之后还看不出哪几项在生效。
  Widget _filterBar(ZhixinTheme theme) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        theme.space.xs,
        theme.space.page,
        0,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Wrap(
          spacing: theme.space.xs,
          runSpacing: theme.space.xs,
          children: [_answerFilterMenu(), _goalFilterMenu()],
        ),
      ),
    );
  }

  /// 作答状态筛选：全部记录与四种状态，按最近一次作答的判定筛。
  Widget _answerFilterMenu() {
    return ZhixinFilterMenu<String?>(
      key: const ValueKey('records-answer-filter'),
      semanticsLabel: '筛选作答状态',
      label: '作答状态',
      valueLabel: _answerFilter == null ? '全部' : statusLabel(_answerFilter!),
      icon: FLucideIcons.listChecks,
      active: _answerFilter != null,
      sections: [
        ZhixinFilterSection(
          title: '筛选作答状态',
          description: '按最近一次作答的判定筛选学习记录；讨论没有作答状态。',
          options: [
            const ZhixinFilterOption<String?>(value: null, label: '全部记录'),
            for (final status in _answerFilters)
              ZhixinFilterOption<String?>(
                value: status,
                label: statusLabel(status),
              ),
          ],
        ),
      ],
      isSelected: (status) => _answerFilter == status,
      onSelected: (status) {
        if (_answerFilter == status) return;
        _setAnswerFilter(status);
      },
    );
  }

  /// 目标归属筛选：全部、无归属与每个目标；空串表示“无归属”。
  Widget _goalFilterMenu() {
    final value = _unassignedOnly ? '' : _goalFilter;
    final valueLabel = _unassignedOnly
        ? '无归属'
        : _goalFilter == null
        ? '全部'
        : _goalLabel(_goalFilter);
    return ZhixinFilterMenu<String?>(
      key: const ValueKey('records-goal-filter'),
      semanticsLabel: '筛选目标归属',
      label: '目标归属',
      valueLabel: valueLabel,
      icon: FLucideIcons.flag,
      active: _goalFilter != null || _unassignedOnly,
      sections: [
        ZhixinFilterSection(
          title: '目标归属',
          description: '按学习记录所属的目标筛选；没有归属的记录归在“无归属”。',
          options: [
            const ZhixinFilterOption<String?>(value: null, label: '全部'),
            const ZhixinFilterOption<String?>(value: '', label: '无归属'),
            for (final goal in _goals)
              ZhixinFilterOption<String?>(value: goal.id, label: goal.title),
          ],
        ),
      ],
      isSelected: (option) => option == value,
      onSelected: (option) {
        if (option == value) return;
        if (option == null) {
          _setGoalFilter();
        } else if (option.isEmpty) {
          _setGoalFilter(unassigned: true);
        } else {
          _setGoalFilter(goalId: option);
        }
      },
    );
  }

  /// 学习记录页签：节标题右侧是录入入口，下面是筛选条与按日期分组的记录。
  Widget _learningRecords(ZhixinTheme theme) {
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: theme.space.page),
          child: SectionHeading(
            first: true,
            title: recordsTabLearning,
            action: SectionLink(
              label: '贴一道题',
              icon: FLucideIcons.imagePlus,
              onPressed: () => captureQuestion(
                context,
                onOpenLearning: _openLearning,
                onOpenDiscussion: _openDiscussion,
              ),
            ),
          ),
        ),
        Expanded(
          child: LiveView<RecordsView>(
            stream: _stream,
            onData: _onRecords,
            onError: _onRecordsError,
            builder: (context, view, loading) {
              final records = _records;
              // 筛选条不依赖读取结果，首读时就位，读完只在下面换内容，页面不往下跳。
              return Column(
                children: [
                  if (_notice != null)
                    Padding(
                      padding: EdgeInsets.only(
                        left: theme.space.page,
                        right: theme.space.page,
                      ),
                      child: InlineNotice(message: _notice!, onRetry: _reload),
                    ),
                  _filterBar(theme),
                  Expanded(
                    child: FadeIn(
                      trigger: (
                        loading,
                        _goalFilter,
                        _unassignedOnly,
                        _answerFilter,
                      ),
                      playOnInit: false,
                      child: loading
                          // 首读用与记录卡片同高的静态骨架，读完原位替换并淡入。
                          ? SingleChildScrollView(
                              child: ListSkeleton(
                                rows: 3,
                                padding: theme.space.pageInsets(
                                  top: theme.space.xs,
                                  bottom:
                                      theme.space.xl +
                                      MediaQuery.paddingOf(context).bottom,
                                ),
                              ),
                            )
                          : records.isEmpty
                          ? SingleChildScrollView(
                              padding: theme.space.pageInsets(
                                top: theme.space.xs,
                                bottom:
                                    theme.space.xl +
                                    MediaQuery.paddingOf(context).bottom,
                              ),
                              child: EmptyCard(
                                icon: _filtered
                                    ? FLucideIcons.filterX
                                    : FLucideIcons.messageCircle,
                                title: _filtered ? '没有符合筛选的记录' : emptyRecords,
                                description: _filtered
                                    ? '可以调整筛选条件，查看其他记录。'
                                    : '讨论和题目的作答都会保存在这里。',
                                action: _filtered
                                    ? forui.FButton(
                                        variant: forui.FButtonVariant.outline,
                                        mainAxisSize: MainAxisSize.min,
                                        onPress: () {
                                          setState(() {
                                            _goalFilter = null;
                                            _unassignedOnly = false;
                                            _answerFilter = null;
                                          });
                                          _reload();
                                        },
                                        child: const Text('清除筛选'),
                                      )
                                    : forui.FButton(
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

  Widget _recordList(ZhixinTheme theme, Iterable<ConversationRecord> records) {
    final groups = <String, List<ConversationRecord>>{};
    final policy = AppScope.of(context).timePolicy;
    // 分组按学习记录的归属日算，凌晨的记录按每日截止小时归到前一天。
    final today = policy.attributionDate(policy.now);
    for (final record in records) {
      final date = record.updatedAt ?? record.createdAt;
      final key = date == null
          ? '更早'
          : relativeDayHeading(policy.attributionDate(date), now: today);
      groups.putIfAbsent(key, () => []).add(record);
    }
    // 小分组（<= 6 条）整组走一张 GroupCard 只付一次投影，大分组按视口切片懒加载。
    const sliceThreshold = 6;
    final dividerIndent = theme.space.lg + 36 + theme.space.md;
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
    return AutoLoadMore(
      enabled: _hasMore && !_loadingMore,
      onLoadMore: _loadMore,
      child: ListView.builder(
        controller: _learningScroll,
        padding: EdgeInsets.fromLTRB(
          theme.space.page,
          theme.space.xs,
          theme.space.page,
          theme.space.xl + MediaQuery.paddingOf(context).bottom,
        ),
        itemCount: rows.length + (_hasMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == rows.length) {
            // 自动读下一页由 AutoLoadMore 负责，这里保留按钮作为失败后的兜底。
            return LoadMoreFooter(
              label: '读取更早的记录',
              loading: _loadingMore,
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
              children: [
                for (final record in item.group!) _recordTile(theme, record),
              ],
            );
          }
          return GroupCardSlice(
            index: item.index,
            count: item.count,
            dividerIndent: dividerIndent,
            child: _recordTile(theme, item.record!),
          );
        },
      ),
    );
  }

  Future<void> _changeGoal(ConversationRecord record) async {
    final choice = await showGoalChoice(
      context,
      goals: _goals,
      initialGoalId: record.goalId,
      title: '这条记录属于哪个目标',
      note: '目标用于筛选和后续建议，已有记录保持原样。',
    );
    if (choice == null || !mounted) return;
    try {
      await AppScope.of(context).chat.discussion
          .setGoal(record.id, choice.goalId);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '更改记录的目标',
        kind: 'records_goal',
        kept: '原来的归属没有改动',
        next: '可以重新选择一次',
      );
      showToast(context, message);
    }
  }

  String _recordTitle(ConversationRecord record) =>
      record.title ??
      _questions[record.id]?.question.displayStem ??
      record.displayTitle;

  /// 清空一条学习记录；消息与作答一起删除。
  Future<void> _clear(ConversationRecord record) async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '清空这条记录',
      content: Text(
        '清空“${_recordTitle(record)}”后，这条记录的消息与作答将被删除且无法恢复。'
        '确定清空这条记录？',
      ),
      confirmLabel: '清空',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await AppScope.of(context).chat.discussion.clear(record.id);
      if (!mounted) return;
      showToast(context, '已清空这条记录');
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '清空这条记录',
        kind: 'records_clear',
        kept: '这条记录还在',
        next: '可以再试一次',
      );
      showToast(context, message);
    }
  }

  String _clip(String text) {
    final plain = text
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
        .replaceAll(RegExp(r'`([^`]*)`'), r'$1')
        .replaceAll(RegExp(r'(\*\*|__)(.*?)\1'), r'$2')
        .replaceAll(RegExp(r'(\*|_)(.*?)\1'), r'$2')
        .replaceAll(RegExp(r'^\s{0,3}(?:#{1,6}\s+|>\s+)', multiLine: true), '');
    final flat = plain.replaceAll(RegExp(r'\s+'), ' ').trim();
    return truncateCodePoints(flat, 60);
  }

  /// 一条学习记录：标题下先列类型与状态标签，再给最近一次提问或作答，最后
  /// 一行写消息数、归属与时间。原来这些用间隔号连成两行灰字，状态和时间
  /// 常被截断；拆开之后，有草稿的记录在列表里一眼能认出来。
  Widget _recordTile(ZhixinTheme theme, ConversationRecord record) {
    final question = _questions[record.id];
    final title = _recordTitle(record);
    final preview = (record.preview ?? '').trim();
    final hasDraft = record.hasDraft;
    final attempt = question?.lastAttempt;
    final answer = attempt?.userAnswer?.trim();
    Assessment? modelAssessment;
    for (final assessment
        in _assessments[attempt?.id] ?? const <Assessment>[]) {
      if (assessment.kind == AssessmentKind.model) modelAssessment = assessment;
    }
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final submittedAt = question == null || hasDraft
        ? null
        : question.lastAttempt?.submittedAt;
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
            ? _openLearning(record.id)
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
            onSelected: () => _openLearning(record.id),
          ),
        if (question != null && !hasDraft && attempt?.submitted == true)
          ZhixinContextAction(
            label: '复查（先不看上次）',
            icon: FLucideIcons.rotateCcw,
            onSelected: () => _openLearningRedo(record.id),
          ),
        ZhixinContextAction(
          label: '打开讨论',
          icon: FLucideIcons.messageCircle,
          onSelected: () => _openDiscussion(record.id),
        ),
        ZhixinContextAction(
          label: '改归属',
          icon: FLucideIcons.folderInput,
          onSelected: () => _changeGoal(record),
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
                      ? const StatusTag('有未提交草稿', tone: TagTone.attention)
                      : StatusTag(
                          statusLabel(question.status),
                          tone: question.status == 'correct'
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
                if (question?.question.sourceRef case final source?)
                  StatusTag(source, icon: FLucideIcons.bookmark),
                if (question == null && record.hasMaterial)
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
                  '作答：${_clip(answer)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurface,
                  ),
                ),
              ),
            if (attempt != null && attempt.submitted)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '自评：${attempt.selfResult}'
                  '${modelAssessment == null ? '' : '，判断：${_clip(modelAssessment.result)}'}',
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
                  onPress: () => _openLearning(record.id),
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
                onSelected: () => _openLearning(record.id),
              ),
            if (question != null && !hasDraft && attempt?.submitted == true)
              ZhixinMenuItem(
                label: '复查（先不看上次）',
                onSelected: () => _openLearningRedo(record.id),
              ),
            if (hasDraft)
              ZhixinMenuItem(
                label: '打开讨论',
                onSelected: () => _openDiscussion(record.id),
              ),
            ZhixinMenuItem(label: '改归属', onSelected: () => _changeGoal(record)),
            ZhixinMenuItem(label: '清空记录', onSelected: () => _clear(record)),
          ],
        ),
        onPress: () => question != null
            ? _openLearning(record.id)
            : _openDiscussion(record.id),
      ),
    );
  }
}
