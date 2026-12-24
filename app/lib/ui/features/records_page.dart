import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material;

import '../design/theme.dart';
import '../design/zhixin_form.dart';

import '../../app_scope.dart';
import '../../application/docx_import.dart';
import '../../application/pdf_import.dart';
import '../../application/text_import.dart';
import '../../application/pptx_import.dart';
import '../../application/learning_service.dart';
import '../../application/user_failure.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/material.dart';
import '../../domain/models/question.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/text.dart';
import '../../domain/rules/time_format.dart';
import 'discussion_activity.dart';
import '../shared/copy.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../shared/goal_picker.dart';
import '../shared/live_view.dart';
import 'materials_list.dart' show addMaterialPage, changeMaterialGoal;
import '../shared/search_page_frame.dart';
import 'navigation.dart';
import '../shared/paged_list.dart';
import 'plan_rows.dart';
import 'record_actions.dart';
import 'question_capture_button.dart';
import 'records_filter_sheet.dart';
import 'docx_review_dialog.dart';
import '../shared/goal_dialog.dart';
import 'library_detail_pane.dart';
import '../shared/tab_aware_state.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_segmented.dart';
import '../design/zhixin_select.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_side_rail.dart';
import '../design/zhixin_ticks.dart';
import '../design/zhixin_toast.dart';
import '../design/haptics.dart';

/// 学习库左列表右详情的最小窗口宽度：平板横屏（1100 上下）分栏，
/// 平板竖屏（800 上下）与手机横屏整页打开。
const double librarySplitWidth = 960;

/// 学习库的三个页签：讨论、材料、题目（界面重设计方案 4.2 节）。
///
/// 讨论排第一：对话是学习知新的主线，进入学习库先看到最近的讨论；材料包含
/// 导入文档与笔记，题目承担掌握度与间隔复习。
enum RecordsTab { discussions, materials, questions }

/// 从别的栏目跳到学习库时的意图：切到哪个页签，以及这是第几次请求。
///
/// 三栏页面常驻、只建一次，跳转不再改构造参数，改用这个请求通知页面。
class RecordsRequest {
  const RecordsRequest(this.tab, this.sequence, {this.openCreate = false});

  final RecordsTab tab;

  /// 每次跳转加一；页面据此判断是不是新的一次请求。
  final int sequence;

  /// 到材料页签后直接打开导入菜单：底栏右侧加号的“新建材料”走这一条。
  final bool openCreate;
}

/// 学习库：讨论、材料与题目都在这一页，顶部标签筛选条在三个页签间共享。
///
/// 标签筛选只按 [Tag] 归属收窄内容：题目、材料与讨论都按 goal_id 筛，
/// 掌握度、标签与到期只作用于题目。题目与讨论各自订阅一份数据：掌握度筛选
/// 变化只换题目那条流，讨论不跟着重读。材料另订阅一份材料列表，导入、进度与
/// 解析状态都在这里呈现。
class RecordsPage extends StatefulWidget {
  const RecordsPage({
    super.key,
    required this.activeTab,
    this.tabIndex = 1,
    required this.request,
    required this.onOpenLearning,
    required this.onOpenDiscussion,
    this.onOpenFreshAttempt,
    this.onStartQuestion,
    this.preload,
  });

  /// 底栏当前栏的下标；页面自己监听，父级切栏时不再重建这一栏。
  final ValueListenable<int> activeTab;
  final int tabIndex;

  /// 底栏放行预读时为真：首页读完之后在后台先订阅第一页，第一次切过来
  /// 直接是内容，不再在切栏动画里看一段骨架。
  final ValueListenable<bool>? preload;

  /// 从别的栏目跳到学习库时带的意图：切到哪个页签，第几次请求。
  final ValueListenable<RecordsRequest> request;

  /// 没有讨论时去今天的输入条提问；为空时只在空态里给“新建讨论”。
  final VoidCallback? onStartQuestion;

  final Future<void> Function(String questionId) onOpenLearning;
  final Future<void> Function(String conversationId) onOpenDiscussion;

  /// 从学习库直接清掉旧草稿，开始一次新作答。
  final Future<void> Function(String questionId)? onOpenFreshAttempt;

  @override
  State<RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends State<RecordsPage>
    with TabAwareState<RecordsPage>, FailureReporting<RecordsPage> {
  /// 三个页签各用一条滚动控制器：页面里同时挂着几栏的列表，状态栏点击回顶
  /// 只应作用于当前页签，不能把其他栏也一起滚回开头。
  final ScrollController _questionsScroll = ScrollController();
  final ScrollController _materialsScroll = ScrollController();
  final ScrollController _discussionsScroll = ScrollController();

  /// 一次读这么多条讨论与对应的题目；再多由列表底部的入口继续读。
  static const _pageSize = 30;

  int _questionLimit = _pageSize;

  RecordsTab _tab = RecordsTab.discussions;

  /// 进过的页签常驻：切回来不再重建，也不重新读取，滚动位置一并保住。
  ///
  /// 讨论与题目两栏总是建出来：讨论是默认页，题目栏还托着共享的标签筛选条；
  /// 材料栏等到第一次预读时再建。
  final Set<RecordsTab> _visited = {};

  /// 讨论与材料页签各自的显隐：不显示的页签隐藏期间停读，切回来补读一次。
  ///
  /// 题目栏的订阅还托着三个页签共用的标签筛选条，按整页显隐停读即可，不随
  /// 页内页签的切换停读。
  late final TabVisibility _discussionsVisible = TabVisibility(
    shown: _tab == RecordsTab.discussions,
  );
  late final TabVisibility _materialsVisible = TabVisibility(
    shown: _tab == RecordsTab.materials,
  );

  /// 标签筛选条在三个页签间共享；其余三项只作用于题目。
  String? _goalId;
  QuestionMastery? _mastery;
  String? _tagId;
  RecordsDueFilter? _due;

  /// 已经处理到第几次跳转请求；用来忽略重复通知。
  int _seenRequest = 0;

  /// 宽屏右栏（界面重设计方案第 6 节）：列表点按在右栏打开，窄屏仍整页打开。
  final LibraryPaneController _pane = LibraryPaneController();

  /// 列表一栏的身份：宽窄切换时整栏换父节点，页签、筛选与滚动位置都留住。
  final GlobalKey _listKey = GlobalKey(debugLabel: 'records-list');

  /// 本次构建是否按宽屏分栏；打开详情的入口据此决定去右栏还是整页。
  bool _wide = false;

  /// 题目订阅与材料、讨论订阅；筛选变化时各自换一条流，旧订阅随 LiveView 退订。
  Stream<RecordsView>? _stream;
  Stream<RecordsView>? _discussionStream;
  Stream<List<Material>>? _materialsStream;

  /// 题目一屏的数据：标签筛选条、标签选项与题目列表都取自这里。
  RecordsView? _view;

  /// 第一页读取失败时就地说明；已经读出的内容保持不动。
  String? _notice;
  String? _discussionNotice;
  String? _materialsNotice;

  /// 导入进行中的状态：忙碌时禁用导入入口并在材料页签上方画一条进度线。
  bool _importingDocument = false;
  bool _importingPaste = false;
  bool _importingPdf = false;

  /// 新建笔记的写入状态：与导入共用材料页签上方的进度线与入口禁用。
  bool _savingNote = false;

  /// 新建标签之后要选中的标签名称；下一次读到标签列表时按名称找到新标签。
  String? _pendingGoalTitle;

  /// 讨论的续读页与请求序号；第一页由订阅带回，去重、边界与在途结果交给它。
  late final PagedList<ConversationRecord> _paged =
      PagedList<ConversationRecord>(
        key: (record) => record.id,
        pageSize: _pageSize,
        onChanged: () {
          if (mounted) setState(() {});
        },
      );

  /// 屏幕上正在显示的讨论：第一页在前，继续读取的页去重之后接在后面。
  List<ConversationRecord> get _records => _paged.items;

  List<Tag> get _goals => _view?.goals ?? const <Tag>[];

  /// 筛选条只列进行中且标为常用的标签（清单 B5）；细标签留在选择器里。
  List<Tag> get _activeGoals => [
    for (final goal in _goals)
      if (goal.active && goal.isPinned) goal,
  ];

  List<String> get _tags =>
      _goals.map((tag) => tag.title).toSet().toList()..sort();

  List<Question> get _questions =>
      _view?.questions.take(_questionLimit).toList() ?? const [];
  bool get _moreQuestions => (_view?.questions.length ?? 0) > _questionLimit;

  RecordsFilter get _questionFilter =>
      RecordsFilter(goalId: _goalId, mastery: _mastery, tagName: _tagId);

  /// 讨论只按标签归属筛；掌握度、标签与到期不作用于讨论。
  RecordsFilter get _discussionFilter => RecordsFilter(goalId: _goalId);

  bool get _questionFiltered =>
      _goalId != null || _mastery != null || _tagId != null || _due != null;

  bool get _hasInlineFilter =>
      _mastery != null || _tagId != null || _due != null;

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
    _pane.addListener(_onPaneChanged);
  }

  /// 右栏换项或关闭时重画列表，选中行的底色跟着走。
  void _onPaneChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    DiscussionActivity.generating.removeListener(repaintOnGeneratingChanged);
    DiscussionActivity.generating.addListener(repaintOnGeneratingChanged);
    // 整库恢复、清空与导入都会推进数据版本；页面常驻，日期分组要跟着重画。
    final nextVersion = AppScope.of(context).dataVersion;
    if (_dataVersion != nextVersion) {
      _dataVersion?.removeListener(_onDataVersionChanged);
      _dataVersion = nextVersion..addListener(_onDataVersionChanged);
    }
    // 未显示的页面等底栏放行预读再订阅，不和首页的首读抢；切到学习库时
    // 还没放行的，当场开始。材料与讨论同时建好，切过去直接是内容。
    _syncTabVisibility();
    if (shouldReadTab) _ensurePreloaded(notify: false);
    if (isTabActive && !_recordedActiveTab) {
      _recordedActiveTab = true;
      AppScope.of(context).recordTelemetryFeature('library');
    } else if (!isTabActive) {
      _recordedActiveTab = false;
    }
  }

  ValueListenable<int>? _dataVersion;
  bool _recordedActiveTab = false;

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
    _discussionsVisible.dispose();
    _materialsVisible.dispose();
    _questionsScroll.dispose();
    _materialsScroll.dispose();
    _discussionsScroll.dispose();
    _pane
      ..removeListener(_onPaneChanged)
      ..dispose();
    super.dispose();
  }

  /// 当前题目条件对应的订阅。
  Stream<RecordsView> _createQuestionsStream() =>
      AppScope.of(context).chat.learning.watchRecords(
        filter: _questionFilter,
        limit: _questionLimit + 1,
        dueFilter: _due,
        visible: tabVisibilityOf(context),
      );

  /// 当前标签条件对应的讨论订阅。
  Stream<RecordsView> _createDiscussionsStream() => AppScope.of(context)
      .chat
      .learning
      .watchRecords(
        filter: _discussionFilter,
        limit: _pageSize,
        visible: _discussionsVisible,
      );

  /// 当前标签条件对应的材料订阅。
  Stream<List<Material>> _createMaterialsStream() =>
      AppScope.of(context).library.material
          .watchList(goalId: _goalId, visible: _materialsVisible);

  /// 把页签的当前选择与外层显隐同步给讨论、材料两份订阅。
  void _syncTabVisibility() {
    final outer = tabVisibilityOf(context);
    _discussionsVisible
      ..parent = outer
      ..shown = _tab == RecordsTab.discussions;
    _materialsVisible
      ..parent = outer
      ..shown = _tab == RecordsTab.materials;
  }

  /// 标签、筛选与整库恢复之后重置全部页签：重新订阅第一页并清掉错误说明。
  void _reload() {
    _questionLimit = _pageSize;
    _paged.reset(notify: false);
    setState(() {
      _notice = null;
      _discussionNotice = null;
      _materialsNotice = null;
      _stream = _createQuestionsStream();
      if (_discussionStream != null) {
        _discussionStream = _createDiscussionsStream();
      }
      if (_materialsStream != null) {
        _materialsStream = _createMaterialsStream();
      }
    });
  }

  /// 掌握度、标签与到期变化只重读题目，讨论与材料保持原来的订阅。
  void _reloadQuestions({bool more = false}) {
    _questionLimit = more ? _questionLimit + _pageSize : _pageSize;
    setState(() {
      _notice = null;
      _stream = _createQuestionsStream();
    });
  }

  /// 题目一屏到达：更新标签与标签选项，处理新建标签后的选中，再校对当前标签。
  void _onQuestions(RecordsView view) {
    _view = view;
    _notice = null;
    final pendingTitle = _pendingGoalTitle;
    if (pendingTitle != null) {
      Tag? match;
      for (final goal in view.goals) {
        if (goal.active && goal.title == pendingTitle) match = goal;
      }
      if (match != null) {
        _pendingGoalTitle = null;
        _goalId = match.id;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _goalId == match!.id) _reload();
        });
        return;
      }
    }
    // 选中的标签被暂停或结束之后，筛选条里不再有它；筛选随之回到“全部标签”，
    // 学习库照常可用。标签本身仍保留在标签面板里，不删除。
    if (_goalId != null &&
        !view.goals.any(
          (goal) => goal.id == _goalId && goal.active && goal.isPinned,
        )) {
      _goalId = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reload();
      });
    }
  }

  void _onQuestionsError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取学习库题目',
    kind: 'records_read',
    kept: '当前筛选和已经读出的内容保持不变',
    next: retryInline,
    show: (message) => _notice = message,
  );

  /// 讨论第一页到达：换掉屏幕上的一屏，上一次的失败说明随之收起。
  void _onDiscussions(RecordsView view) {
    _discussionNotice = null;
    if (_paged.setFirst(view.records)) unawaited(_reloadOlder());
  }

  void _onDiscussionsError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取学习库讨论',
    kind: 'records_discussions_read',
    kept: '当前筛选和已经读出的内容保持不变',
    next: retryInline,
    show: (message) => _discussionNotice = message,
  );

  void _onMaterialsError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取材料列表',
    kind: 'materials_read',
    kept: '已有的材料没有改动',
    next: retryInline,
    show: (message) => _materialsNotice = message,
  );

  /// 按当前第一页重读已经翻过的讨论页，条数与之前读到的相同。
  Future<void> _reloadOlder() {
    return _paged.reloadOlder((limit, anchor) async {
      // 续读页从第一页最后一条之后继续，按 (updated_at, id) 游标，不按行号偏移。
      final after = anchor == null ? null : _cursorAfter(anchor);
      final page = await AppScope.of(context).chat.learning
          .recordsView(filter: _discussionFilter, limit: limit, after: after);
      return page.records;
    });
  }

  /// 这一条讨论在排序键上的位置：`updated_at` 用库里的同一格式写成文本。
  ({String updatedAt, String id}) _cursorAfter(ConversationRecord record) => (
    updatedAt: formatDateTime(record.updatedAt ?? DateTime(1970)),
    id: record.id,
  );

  /// 继续读下一页讨论；筛选条件与排序键不变，不会重复或漏掉记录。
  Future<void> _loadMore() async {
    await _paged.loadMore((limit, anchor) async {
      // 起点是已经读到的最后一条：按 (updated_at, id) 游标继续，写入与翻页并发
      // 时也不会因为行号移动而跳行。
      final after = anchor == null ? null : _cursorAfter(anchor);
      final page = await AppScope.of(context).chat.learning
          .recordsView(filter: _discussionFilter, limit: limit, after: after);
      return page.records;
    });
    if (!mounted || !_paged.loadMoreFailed) return;
    final message = describeFailure(
      context,
      _paged.loadError!,
      _paged.loadErrorStack!,
      action: '读取更多讨论',
      kind: 'records_discussions_more',
      kept: '已经读出的内容保持不变',
      next: '可以再点一次继续读取',
    );
    showToast(context, message);
  }

  /// 切到这一栏时接着订阅；常驻页签的内容不重读。
  @override
  void onTabBecameActive() {
    _recordedActiveTab = true;
    AppScope.of(context).recordTelemetryFeature('library');
    _ensurePreloaded();
    // 期间可能恢复或清空过数据，切回来按当前数据重排一次日期分组。
    setState(() {});
  }

  void _onDataVersionChanged() {
    if (isTabActive && mounted) setState(() {});
  }

  @override
  void onTabPreloadReady() {
    if (!shouldReadTab) return;
    _ensurePreloaded();
  }

  /// 现在可以读：题目、材料与讨论三个页签一起建起来，只建一次。
  void _ensurePreloaded({bool notify = true}) {
    final first = _stream == null;
    final materials = !_visited.contains(RecordsTab.materials);
    final discussions = !_visited.contains(RecordsTab.discussions);
    if (!first && !materials && !discussions) return;
    void apply() {
      if (first) _stream = _createQuestionsStream();
      if (materials) {
        _materialsStream = _createMaterialsStream();
        _visited.add(RecordsTab.materials);
      }
      if (discussions) {
        _discussionStream = _createDiscussionsStream();
        _visited.add(RecordsTab.discussions);
      }
    }

    if (notify) {
      setState(apply);
    } else {
      apply();
    }
  }

  /// 从对话页跳到“讨论”“材料”或“题目”：只切页签，常驻内容不重读。
  void _onRequestChanged() {
    final request = widget.request.value;
    if (!mounted || request.sequence == _seenRequest) return;
    _seenRequest = request.sequence;
    if (_stream == null) _ensurePreloaded(notify: false);
    setState(() {
      _tab = request.tab;
      _visited.add(request.tab);
      _syncTabVisibility();
    });
    if (request.openCreate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tab == RecordsTab.materials) {
          unawaited(_showImportMenu());
        }
      });
    }
  }

  /// 打开学习页或讨论页；返回之后内容随订阅自动更新。宽屏时在右栏打开。
  bool _hasSource(String id) =>
      _questions.any((q) => q.id == id && q.materialId != null);

  Future<void> _openLearning(String questionId) async {
    if (_wide && _hasSource(questionId)) {
      return widget.onOpenLearning(questionId);
    }
    if (_wide) return _pane.show(LibraryDetail.question(questionId));
    await widget.onOpenLearning(questionId);
  }

  Future<void> _openDiscussion(String conversationId) async {
    if (_wide &&
        _records.any((r) => r.id == conversationId && r.materialId != null)) {
      return widget.onOpenDiscussion(conversationId);
    }
    if (_wide) return _pane.show(LibraryDetail.discussion(conversationId));
    await widget.onOpenDiscussion(conversationId);
  }

  Future<void> _openMaterial(String materialId) async {
    if (_wide) return _pane.show(LibraryDetail.material(materialId));
    await openMaterial(context, materialId);
  }

  Future<void> _openFreshAttempt(String questionId) async {
    if (_wide && _hasSource(questionId)) {
      return _openFullFreshAttempt(questionId);
    }
    if (_wide) {
      return _pane.show(LibraryDetail.question(questionId, freshAttempt: true));
    }
    await _openFullFreshAttempt(questionId);
  }

  Future<void> _openFullFreshAttempt(String questionId) async {
    final open = widget.onOpenFreshAttempt;
    if (open == null) {
      await widget.onOpenLearning(questionId);
      return;
    }
    await open(questionId);
  }

  Future<void> _manageTags() async {
    final tags = _goals;
    if (tags.isEmpty) {
      showToast(context, '请先新建标签');
      return;
    }
    try {
      final counts = await AppScope.of(context).chat.learning.masteryByTag();
      if (!mounted) return;
      final id = await showZhixinSheet<String>(
        context: context,
        title: '管理标签与掌握度',
        subtitle: '一道题会计入它所属的每个标签。点标签可修改名称、截止日期和常用状态。',
        detents: standardSheetDetents,
        builder: (sheet) => ZhixinSheetList(
          children: [
            for (final tag in tags)
              ZhixinSheetOption(
                title: tag.isPinned ? '${tag.title} · 常用' : tag.title,
                subtitle: [
                  if (tag.targetDate != null) '截止 ${tag.targetDate}',
                  if (counts[tag.id] == null)
                    '暂无题目'
                  else
                    for (final level in QuestionMastery.values)
                      if (level != QuestionMastery.unknown ||
                          counts[tag.id]!.containsKey(level))
                        '${level.label} ${counts[tag.id]![level] ?? 0}',
                ].join('  '),
                onPress: () => Navigator.of(sheet).pop(tag.id),
              ),
          ],
        ),
      );
      if (id != null && mounted) await _openGoal(id);
    } catch (error, stack) {
      if (mounted) {
        showFailureToast(
          context,
          error,
          stack,
          action: '读取标签统计',
          kind: 'tag_mastery',
          kept: '标签和题目没有变化',
        );
      }
    }
  }

  Future<void> _openGoal(String goalId) async {
    Tag? goal;
    for (final item in _goals) {
      if (item.id == goalId) {
        goal = item;
        break;
      }
    }
    if (goal == null) return;
    final current = goal;
    final choice = await showZhixinSheet<String>(
      context: context,
      title: current.title,
      subtitle: current.targetDate == null ? null : '截止 ${current.targetDate}',
      builder: (context) => ZhixinSheetList(
        children: [
          GroupCard(
            children: [
              ZhixinSheetOption(
                title: current.isPinned ? '取消常用' : '设为常用',
                subtitle: current.isPinned
                    ? '取消后不再出现在学习库筛选条上'
                    : '设为常用后出现在学习库筛选条上',
                onPress: () => Navigator.of(context).pop('pin'),
              ),
              ZhixinSheetOption(
                title: '修改标签',
                subtitle: '修改名称与截止日期',
                onPress: () => Navigator.of(context).pop('edit'),
              ),
              ZhixinSheetOption(
                title: '删除标签',
                subtitle: '已有讨论、事项、材料与题目都会保留',
                onPress: () => Navigator.of(context).pop('delete'),
              ),
            ],
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'edit':
        final draft = await showGoalDialog(context, initial: goal);
        if (draft == null || !mounted) return;
        try {
          final result = await AppScope.of(context).study.plan.updateGoal(
            id: goal.id,
            title: draft.title,
            targetDate: draft.dueDate == null
                ? null
                : formatDate(draft.dueDate!),
          );
          if (!mounted) return;
          final receiptId = result.receiptId;
          if (receiptId == null) return;
          showActionToast(
            context,
            '已修改标签',
            label: '撤销',
            onPressed: () => undoCommitWithFeedback(context, receiptId),
          );
        } catch (error, stack) {
          if (!mounted) return;
          showFailureToast(
            context,
            error,
            stack,
            action: '修改标签',
            kind: 'plan_goal_update',
            kept: '标签的名称与截止日期保持原样',
          );
        }
      case 'pin':
        try {
          final result = await AppScope.of(context).study.plan
              .setGoalPinned(current.id, !current.isPinned);
          if (!mounted) return;
          if (!result.changed) {
            showToast(context, result.skippedReason ?? '常用状态没有变化');
            return;
          }
          final receiptId = result.receiptId;
          if (receiptId == null) return;
          showActionToast(
            context,
            current.isPinned ? '已取消常用' : '已设为常用',
            label: '撤销',
            onPressed: () => undoCommitWithFeedback(context, receiptId),
          );
        } catch (error, stack) {
          if (!mounted) return;
          showFailureToast(
            context,
            error,
            stack,
            action: current.isPinned ? '取消常用标签' : '设为常用标签',
            kind: 'plan_goal_pin',
            kept: '标签的常用状态保持原样',
          );
        }
      case 'delete':
        final confirmed = await confirmZhixin(
          context: context,
          title: '删除标签「${goal.title}」',
          content: const Text('删除标签不清空下属讨论、题目与材料，归属变为无归属。可以在提示条里撤销。'),
          confirmLabel: '删除',
          destructive: true,
        );
        if (!confirmed || !mounted) return;
        try {
          final result = await AppScope.of(context).study.plan
              .deleteGoal(goal.id);
          if (!mounted) return;
          if (_goalId == goal.id) _selectGoal(null);
          final receiptId = result.receiptId;
          if (receiptId == null) return;
          showActionToast(
            context,
            '已删除标签',
            label: '撤销',
            onPressed: () => undoCommitWithFeedback(context, receiptId),
          );
        } catch (error, stack) {
          if (!mounted) return;
          showFailureToast(
            context,
            error,
            stack,
            action: '删除标签',
            kind: 'plan_goal_delete',
            kept: '标签与关联内容都还在',
          );
        }
    }
  }

  /// 打开统一查找页：默认范围随当前页签（题目 / 材料 / 讨论）。
  Future<void> _openSearch() {
    final range = switch (_tab) {
      RecordsTab.questions => SearchRange.questions,
      RecordsTab.materials => SearchRange.materials,
      RecordsTab.discussions => SearchRange.discussions,
    };
    return openSearchPage(
      context,
      range: range,
      // 查找页盖在整个学习库上面，命中的结果整页打开，返回时仍回到查找页。
      onOpenLearning: widget.onOpenLearning,
      onOpenDiscussion: widget.onOpenDiscussion,
      onOpenFreshAttempt: _openFullFreshAttempt,
    );
  }

  /// 标题栏右侧的新增动作随页签变化：新建讨论、导入材料或新建笔记、贴一道题。
  Future<void> _createNew() {
    return switch (_tab) {
      RecordsTab.questions => captureQuestion(
        context,
        onOpenLearning: _openLearning,
      ),
      RecordsTab.materials => _showImportMenu(),
      RecordsTab.discussions => openNewDiscussion(context),
    };
  }

  /// 切换共享的标签筛选：三个页签同时按新标签重读。
  void _selectGoal(String? goalId) {
    if (_goalId == goalId) return;
    ZhixinHaptics.selection();
    _goalId = goalId;
    // 标签随当前已读题目变化；换标签之后原来的标签不一定还存在，一并清掉。
    _tagId = null;
    _reload();
  }

  /// 清除题目侧的全部筛选（含标签），回到“全部标签”。
  void _clearAllFilters() {
    _goalId = null;
    _mastery = null;
    _tagId = null;
    _due = null;
    _reload();
  }

  /// 清除题目侧的行内筛选，保留共享的标签选择。
  void _clearInlineFilters() {
    _mastery = null;
    _tagId = null;
    _due = null;
    _reloadQuestions();
  }

  /// 新建标签：保存之后数据层重读标签条，并选中新建的那门标签。
  Future<void> _addGoal() async {
    final draft = await showGoalDialog(context);
    if (draft == null || !mounted) return;
    try {
      await AppScope.of(context).study.plan.addGoal(
        title: draft.title,
        targetDate: draft.dueDate == null ? null : formatDate(draft.dueDate!),
      );
      if (!mounted) return;
      _pendingGoalTitle = draft.title.trim();
    } catch (error, stack) {
      if (!mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '保存标签',
        kind: 'plan_goal_save',
        kept: '标签没有创建',
      );
    }
  }

  Future<void> _openTagSheet() => showRecordsTagSheet(
    context,
    tags: _tags,
    selected: _tagId,
    onSelected: (tagId) {
      if (tagId == _tagId) return;
      _tagId = tagId;
      _reloadQuestions();
    },
  );

  Future<void> _openMasterySheet() => showRecordsMasterySheet(
    context,
    selected: _mastery,
    onSelected: (mastery) {
      if (mastery == _mastery) return;
      _mastery = mastery;
      _reloadQuestions();
    },
  );

  Future<void> _openDueSheet() => showRecordsDueSheet(
    context,
    selected: _due,
    onSelected: (due) {
      if (due == _due) return;
      _due = due;
      _reloadQuestions();
    },
  );

  /// 下次复习日期与状态按自然日口径写成一句，放在题目行的辅助行里。
  String _reviewLabel(Question question) {
    final next = question.nextReviewAt;
    if (next == null) {
      return question.mastery == QuestionMastery.mastered ? '不再自动复习' : '尚未安排复习';
    }
    final policy = AppScope.of(context).timePolicy;
    final days = policy
        .naturalDate(next)
        .difference(policy.naturalDate(policy.now))
        .inDays;
    if (days < 0) return '已到期';
    if (days == 0) return '今天到期';
    if (days == 1) return '明天到期';
    return '${monthDay(next)}复习';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 分栏要两栏都够宽够高：手机横屏只有三百来点高，平板竖屏（800 宽上下）
    // 去掉侧栏后左右各分到三百多点宽，题目页的操作条放不下、筛选折成两行。
    // 这两种窗口不分栏，点开一项整页打开，题目页与材料页会按整页宽度自己
    // 分两栏；平板横屏与大屏才左列表右详情。
    final wide =
        ZhixinSideRail.isWide(context) &&
        !TabScaffold.hasShortBody(context) &&
        MediaQuery.sizeOf(context).width >= librarySplitWidth;
    _wide = wide;
    final list = KeyedSubtree(key: _listKey, child: _listColumn(theme));
    if (!wide) {
      if (_pane.current != null) _handOffToFullPage();
      return list;
    }
    // 左栏列表、右栏详情：列表宽度随窗口在 320 至 420 之间取四成，右栏占余下。
    return LayoutBuilder(
      builder: (context, constraints) {
        final listWidth = (constraints.maxWidth * 0.4).clamp(320.0, 420.0);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: listWidth, child: list),
            ColoredBox(
              color: theme.colors.outlineVariant,
              child: const SizedBox(width: 0.5),
            ),
            Expanded(
              child: LibraryDetailPane(
                key: const ValueKey('library-detail-pane'),
                controller: _pane,
              ),
            ),
          ],
        );
      },
    );
  }

  /// 分屏变窄时右栏收起：正在看的那一项改为整页打开，不让它悄悄消失。
  void _handOffToFullPage() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _wide) return;
      final detail = _pane.take();
      if (detail == null) return;
      unawaited(switch (detail.kind) {
        LibraryDetailKind.question =>
          detail.freshAttempt
              ? _openFullFreshAttempt(detail.id)
              : widget.onOpenLearning(detail.id),
        LibraryDetailKind.material => openMaterial(context, detail.id),
        LibraryDetailKind.discussion => widget.onOpenDiscussion(detail.id),
      });
    });
  }

  /// 宽屏时给右栏正打开的那一行垫一层浅底；不改行内排版，只画在行的背后。
  Widget _paneSelected(ZhixinTheme theme, LibraryDetail detail, Widget row) {
    final current = _pane.current;
    final selected =
        _wide &&
        current != null &&
        current.kind == detail.kind &&
        current.id == detail.id;
    if (!selected) return row;
    return Semantics(
      selected: true,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: -12,
            right: -12,
            top: 2,
            bottom: 2,
            child: DecoratedBox(
              key: const ValueKey('records-row-selected'),
              decoration: ShapeDecoration(
                color: theme.colors.primary.withValues(alpha: 0.08),
                shape: RoundedSuperellipseBorder(
                  borderRadius: theme.radius.control,
                ),
              ),
            ),
          ),
          row,
        ],
      ),
    );
  }

  bool get _compactViewport => TabScaffold.hasShortBody(context);

  /// 矮窗口由页框扣除底栏与安全区，末行不再重复预留。
  double _listBottomInset(BuildContext context, ZhixinTheme theme) =>
      _compactViewport
      ? 0
      : MediaQuery.paddingOf(context).bottom + theme.space.xl;

  /// 列表一栏：标题栏、页签、标签筛选条与三个页签的列表。
  Widget _listColumn(ZhixinTheme theme) {
    // 手机横屏：页签并进标题栏，省下一整行高度给列表。
    final tabsInHeader =
        _compactViewport &&
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final tabBar = Builder(
      builder: (tabContext) => ZhixinSegmented<RecordsTab>(
        segments: const [
          ZhixinSegment(
            value: RecordsTab.discussions,
            label: recordsTabDiscussions,
          ),
          ZhixinSegment(
            value: RecordsTab.materials,
            label: recordsTabMaterials,
          ),
          ZhixinSegment(
            value: RecordsTab.questions,
            label: recordsTabQuestions,
          ),
        ],
        selected: _tab,
        onChanged: (tab) {
          final target = switch (tab) {
            RecordsTab.questions => _questionsScroll,
            RecordsTab.materials => _materialsScroll,
            RecordsTab.discussions => _discussionsScroll,
          };
          final offset = target.hasClients ? target.offset : 0.0;
          ZhixinHeaderScrollScope.sync(tabContext, offset);
          setState(() {
            _tab = tab;
            _visited.add(tab);
            _syncTabVisibility();
          });
        },
      ),
    );
    return TabScaffold(
      // 只把当前页签的控制器交给外层：状态栏点击回顶因此只滚当前页签的列表。
      primaryScrollController: switch (_tab) {
        RecordsTab.questions => _questionsScroll,
        RecordsTab.materials => _materialsScroll,
        RecordsTab.discussions => _discussionsScroll,
      },
      header: ZhixinHeader(
        nested: false,
        titleStaysLeading: tabsInHeader,
        title: tabsInHeader
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(tabLearning),
                  SizedBox(width: theme.space.lg),
                  SizedBox(width: 264, child: tabBar),
                ],
              )
            : const Text(tabLearning),
        actions: [
          ZhixinHeaderAction(
            key: const ValueKey('records-search-entry'),
            icon: FLucideIcons.search,
            tooltip: '搜索学习库',
            onPressed: _openSearch,
          ),
          ZhixinHeaderAction(
            key: const ValueKey('records-add-entry'),
            icon: FLucideIcons.plus,
            tooltip: switch (_tab) {
              RecordsTab.questions => '贴一道题',
              RecordsTab.materials => '导入材料或新建笔记',
              RecordsTab.discussions => '新建讨论',
            },
            onPressed: _createNew,
          ),
        ],
      ),
      child: TabbedPageFrame(
        compact: _compactViewport,
        tabBar: tabsInHeader ? null : tabBar,
        // 三个页签常驻，切换只换显示：各栏的滚动位置与已经读到的数据都留住，
        // 切回来不再整棵重建、不再重读。首次进入某页签时才把它建出来。
        child: Column(
          children: [
            _goalBar(theme),
            Expanded(
              child: TabSlideStack(
                index: switch (_tab) {
                  RecordsTab.discussions => 0,
                  RecordsTab.materials => 1,
                  RecordsTab.questions => 2,
                },
                children: [
                  _discussionsTab(theme),
                  if (_visited.contains(RecordsTab.materials))
                    _materialsTab(theme)
                  else
                    const SizedBox.shrink(),
                  _questionsTab(theme),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 标签筛选条：全部标签、各标签与新建；横向可滑。
  ///
  /// 点未选中的标签＝筛选三个页签；点已选中的标签或长按任一标签＝打开标签操作面板。
  Widget _goalBar(ZhixinTheme theme) {
    final active = _activeGoals;
    final compact = _compactViewport;
    return SizedBox(
      height: compact ? 38 : 52,
      child: ListView(
        key: const ValueKey('records-goal-bar'),
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.page,
          vertical: compact ? 0 : 4,
        ),
        children: [
          _GoalChip(
            key: const ValueKey('records-goal-chip-all'),
            label: '全部标签',
            selected: _goalId == null,
            dense: compact,
            onTap: () => _selectGoal(null),
          ),
          for (final goal in active) ...[
            const SizedBox(width: 8),
            _GoalChip(
              key: ValueKey('records-goal-chip-${goal.id}'),
              label: goal.title,
              selected: _goalId == goal.id,
              dense: compact,
              onTap: () {
                if (_goalId == goal.id) {
                  unawaited(_openGoal(goal.id));
                } else {
                  _selectGoal(goal.id);
                }
              },
              onLongPress: () => _openGoal(goal.id),
            ),
          ],
          const SizedBox(width: 8),
          _GoalChip(
            key: const ValueKey('records-goal-chip-add'),
            label: '新建标签',
            icon: FLucideIcons.plus,
            dense: compact,
            onTap: _addGoal,
          ),
          // 高度不足时不再单独占一行放题目筛选，接在标签条后面横向滑动可达。
          if (compact && _tab == RecordsTab.questions) ...[
            const SizedBox(width: 12),
            ..._questionFilters(theme, dense: true),
          ],
          const SizedBox(width: 8),
          _GoalChip(
            key: const ValueKey('records-manage-tags'),
            label: '管理标签与掌握度',
            dense: compact,
            onTap: _manageTags,
          ),
        ],
      ),
    );
  }

  List<Widget> _questionFilters(ZhixinTheme theme, {bool dense = false}) {
    return [
      _FilterTrigger(
        key: const ValueKey('records-filter-tag'),
        label: _tagId ?? '标签',
        active: _tagId != null,
        dense: dense,
        onTap: _openTagSheet,
      ),
      SizedBox(width: theme.space.lg),
      _FilterTrigger(
        key: const ValueKey('records-filter-mastery'),
        label: _mastery?.label ?? '掌握度',
        active: _mastery != null,
        dense: dense,
        onTap: _openMasterySheet,
      ),
      SizedBox(width: theme.space.lg),
      _FilterTrigger(
        key: const ValueKey('records-filter-due'),
        label: _due?.label ?? '到期',
        active: _due != null,
        dense: dense,
        onTap: _openDueSheet,
      ),
      if (_hasInlineFilter) ...[
        SizedBox(width: theme.space.lg),
        Center(
          child: _TextAction(
            key: const ValueKey('records-filter-clear'),
            label: '清除',
            dense: dense,
            onTap: _clearInlineFilters,
          ),
        ),
      ],
    ];
  }

  /// 题目页签的行内筛选入口：标签、掌握度与到期。
  Widget _questionFilterRow(ZhixinTheme theme) {
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: theme.space.page),
        children: _questionFilters(theme),
      ),
    );
  }

  /// 题目页签：行内筛选、首读失败说明与题目列表。
  Widget _questionsTab(ZhixinTheme theme) {
    return Column(
      children: [
        if (!_compactViewport) _questionFilterRow(theme),
        _noticeLine(theme, _notice, _reloadQuestions),
        Expanded(
          child: LiveView<RecordsView>(
            stream: _stream,
            onData: _onQuestions,
            onError: _onQuestionsError,
            builder: (context, view, loading) {
              final questions = _questions;
              return FadeIn(
                trigger: (loading, _questionFilter, _due),
                playOnInit: false,
                child: loading && _notice != null
                    ? const SizedBox.shrink()
                    : loading
                    ? _skeleton(theme)
                    : questions.isEmpty
                    ? SingleChildScrollView(
                        padding: theme.space.pageInsets(
                          top: theme.space.xs,
                          bottom:
                              theme.space.xl +
                              MediaQuery.paddingOf(context).bottom,
                        ),
                        child: _questionFiltered
                            ? EmptyCard.filtered(
                                compact: _compactViewport,
                                title: '没有符合筛选的题目',
                                description: '可以调整筛选条件，或清除筛选查看全部题目。',
                                onClear: _clearAllFilters,
                              )
                            : EmptyCard(
                                compact: _compactViewport,
                                icon: FLucideIcons.notebookPen,
                                title: emptyQuestions,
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
                    : ListView.builder(
                        key: const ValueKey('records-questions-list'),
                        controller: _questionsScroll,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: EdgeInsets.fromLTRB(
                          theme.space.page,
                          theme.space.xs,
                          theme.space.page,
                          _listBottomInset(context, theme),
                        ),
                        itemCount: questions.length + (_moreQuestions ? 1 : 0),
                        itemBuilder: (context, index) =>
                            index == questions.length
                            ? LoadMoreFooter(
                                label: '读取更多题目',
                                loading: loading,
                                onPressed: () => _reloadQuestions(more: true),
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _questionRow(theme, questions[index]),
                                  const HairlineDivider(),
                                ],
                              ),
                      ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 一行题目：题干首行（最多两行），下方标签、标签与下次复习，右侧四格与文字。
  ///
  /// 列表行不再套卡片外框，用分隔线与留白分层。长按给出全部动作，右滑重做（不
  /// 可重做时去作答），左滑移到标签；点按整行进入题目页。
  Widget _questionRow(ZhixinTheme theme, Question question) {
    final attempt = question.lastAttempt;
    final hasDraft = question.openDraft != null;
    final canRedo = !hasDraft && attempt?.submitted == true;
    // 列表行最多写两个标签，其余用数量收住；完整标签在题目页的题卡上。
    final tagNames = question.tagNames;
    final meta = [
      if (hasDraft) '草稿未提交',
      if (tagNames.isNotEmpty)
        '标签：${tagNames.take(2).join('、')}'
            '${tagNames.length > 2 ? ' 等 ${tagNames.length} 个' : ''}',
      _reviewLabel(question),
    ].join(' · ');
    return _paneSelected(
      theme,
      LibraryDetail.question(question.id),
      ZhixinInteractiveRow(
        rowKey: ValueKey('question-row-${question.id}'),
        previewTitle: question.displayStem,
        previewSubtitle: meta,
        clipRadius: BorderRadius.zero,
        leadingSwipe: ZhixinSwipeAction(
          label: canRedo ? '重做' : (hasDraft ? '继续作答' : '去作答'),
          icon: canRedo ? FLucideIcons.rotateCcw : FLucideIcons.notebookPen,
          onTriggered: () => canRedo
              ? _openFreshAttempt(question.id)
              : _openLearning(question.id),
        ),
        trailingSwipe: ZhixinSwipeAction(
          label: '移到标签',
          icon: FLucideIcons.folderInput,
          backgroundColor: theme.colors.onSurfaceVariant,
          onTriggered: () => _moveQuestionGoal(question),
        ),
        contextActions: [
          ZhixinContextAction(
            label: hasDraft ? '继续作答' : '去作答',
            icon: FLucideIcons.notebookPen,
            onSelected: () => _openLearning(question.id),
          ),
          if (canRedo)
            ZhixinContextAction(
              label: '重做（先不看上次）',
              icon: FLucideIcons.rotateCcw,
              onSelected: () => _openFreshAttempt(question.id),
            ),
          ZhixinContextAction(
            label: '移到标签',
            icon: FLucideIcons.folderInput,
            onSelected: () => _moveQuestionGoal(question),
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
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openLearning(question.id),
          child: PressFeedback.dim(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ZhixinHero(
                          tag: ZhixinHeroTags.continueEntry(question.id),
                          child: Text(
                            question.displayStem,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.text.questionStem.copyWith(
                              height: 1.45,
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          meta,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: planMetaStyle(theme),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      const SizedBox(height: 8),
                      ZhixinMasteryTicks(
                        mastery: question.mastery,
                        width: 8,
                        height: 6,
                        gap: 3,
                      ),
                      const SizedBox(height: 4),
                      Text(question.mastery.label, style: planMetaStyle(theme)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 改一道题的标签：题干、作答与复习安排保留，多选写入并留撤销回执。
  Future<void> _moveQuestionGoal(Question question) async {
    final picked = await showTagPickerFor(
      context,
      selected: question.tags,
      title: '这道题的标签',
    );
    if (picked == null || !mounted) return;
    final before = {for (final tag in question.tags) tag.id};
    final after = {for (final tag in picked) tag.id};
    if (before.length == after.length && before.containsAll(after)) return;
    try {
      final result = await AppScope.of(context).chat.learning
          .setQuestionTagList(question.id, picked);
      if (!mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) {
        showToast(context, result.skippedReason ?? '已更新题目标签');
        return;
      }
      showActionToast(
        context,
        '已更新题目标签',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '修改这道题的标签',
        kind: 'question_move_goal',
        kept: '题目仍在原来的标签组合里',
      );
    }
  }

  /// 材料页签：抬头留白、导入进度与说明，下面按行列出材料与阅读进度。
  Widget _materialsTab(ZhixinTheme theme) {
    return Column(
      children: [
        BusyLine(
          visible:
              _importingDocument ||
              _importingPaste ||
              _importingPdf ||
              _savingNote,
        ),
        _noticeLine(theme, _materialsNotice, _reloadMaterials),
        Expanded(
          child: LiveView<List<Material>>(
            stream: _materialsStream,
            onError: _onMaterialsError,
            onData: (_) => _materialsNotice = null,
            builder: (context, materials, loading) {
              final list = materials ?? const <Material>[];
              return FadeIn(
                trigger: (loading, list.isEmpty),
                playOnInit: false,
                child: loading && _materialsNotice != null
                    ? const SizedBox.shrink()
                    : loading
                    ? _skeleton(theme)
                    : list.isEmpty
                    ? SingleChildScrollView(
                        padding: theme.space.pageInsets(
                          top: theme.space.xs,
                          bottom:
                              theme.space.xl +
                              MediaQuery.paddingOf(context).bottom,
                        ),
                        child: _goalId != null
                            ? EmptyCard.filtered(
                                compact: _compactViewport,
                                title: '这个标签下还没有材料',
                                description: '可以导入一份、新建一条笔记，或回到“全部标签”查看其他材料。',
                                onClear: () => _selectGoal(null),
                              )
                            : EmptyCard(
                                compact: _compactViewport,
                                icon: FLucideIcons.bookOpenText,
                                title: emptyMaterials,
                                description: '点右上角加号导入 PDF、Word、粘贴原文，或新建一条笔记；之后可以搜索、引用与建立学习。',
                                action: forui.FButton(
                                  variant: forui.FButtonVariant.secondary,
                                  mainAxisSize: MainAxisSize.min,
                                  onPress: _showImportMenu,
                                  child: const Text('导入材料'),
                                ),
                              ),
                      )
                    : ListView.builder(
                        key: const ValueKey('records-materials-list'),
                        controller: _materialsScroll,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: EdgeInsets.fromLTRB(
                          theme.space.page,
                          theme.space.xs,
                          theme.space.page,
                          _listBottomInset(context, theme),
                        ),
                        itemCount: list.length,
                        itemBuilder: (context, index) => Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _materialRow(theme, list[index]),
                            const HairlineDivider(),
                          ],
                        ),
                      ),
              );
            },
          ),
        ),
      ],
    );
  }

  void _reloadMaterials() {
    if (_materialsStream == null) return;
    setState(() {
      _materialsNotice = null;
      _materialsStream = _createMaterialsStream();
    });
  }

  /// 一行材料：标题、类型与页数、细进度线与右侧页码；点按打开材料。
  Widget _materialRow(ZhixinTheme theme, Material material) {
    final isDocx = material.sourceKind == MaterialSourceKind.docx;
    return _paneSelected(
      theme,
      LibraryDetail.material(material.id),
      ZhixinInteractiveRow(
        rowKey: ValueKey('material-row-${material.id}'),
        previewTitle: material.title,
        previewSubtitle: material.kindLabel,
        clipRadius: BorderRadius.zero,
        leadingSwipe: ZhixinSwipeAction(
          label: '打开材料',
          icon: FLucideIcons.bookOpen,
          onTriggered: () => _openMaterial(material.id),
        ),
        trailingSwipe: ZhixinSwipeAction(
          label: '改标签',
          icon: FLucideIcons.folderInput,
          backgroundColor: theme.colors.onSurfaceVariant,
          onTriggered: () => changeMaterialGoal(context, material),
        ),
        contextActions: [
          ZhixinContextAction(
            label: '打开材料',
            icon: FLucideIcons.bookOpen,
            onSelected: () => _openMaterial(material.id),
          ),
          ZhixinContextAction(
            label: '改标签',
            icon: FLucideIcons.folderInput,
            onSelected: () => changeMaterialGoal(context, material),
          ),
          if (!isDocx)
            ZhixinContextAction(
              label: '添加一页',
              icon: FLucideIcons.filePlus,
              onSelected: () => addMaterialPage(context, material),
            ),
        ],
        child: MaterialProgressRow(
          material: material,
          onTap: () => _openMaterial(material.id),
        ),
      ),
    );
  }

  /// 点击标题栏加号：新建笔记、粘贴原文，或从 Word、PDF、PPT 文件导入。
  Future<void> _showImportMenu() async {
    if (_importingDocument || _importingPaste || _importingPdf || _savingNote) {
      return;
    }
    final choice = await showZhixinSheet<_MaterialImportChoice>(
      context: context,
      title: '材料与笔记',
      subtitle: '新建一条笔记，或粘贴原文、从 Word、PDF、PPT、TXT、MD 文件导入；都能搜索、引用与建立学习。',
      detents: standardSheetDetents,
      builder: (sheet) => ZhixinSheetList(
        children: [
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('material-new-note'),
                title: '新建笔记',
                subtitle: '填写标题与正文，作为一份只有一页的材料保存',
                onPress: () =>
                    Navigator.of(sheet).pop(_MaterialImportChoice.note),
              ),
              ZhixinSheetOption(
                key: const ValueKey('material-import-paste'),
                title: '粘贴原文',
                subtitle: '直接填写材料名称与当前页原文',
                onPress: () =>
                    Navigator.of(sheet).pop(_MaterialImportChoice.paste),
              ),
              ZhixinSheetOption(
                key: const ValueKey('material-import-word'),
                title: '从 Word 导入',
                subtitle: '选择 .docx 文件，确认片段后保存',
                onPress: () =>
                    Navigator.of(sheet).pop(_MaterialImportChoice.word),
              ),
              ZhixinSheetOption(
                key: const ValueKey('material-import-pdf'),
                title: '从 PDF 导入',
                subtitle: '在本机提取文字层，不上传、不扣积分',
                onPress: () =>
                    Navigator.of(sheet).pop(_MaterialImportChoice.pdf),
              ),
              ZhixinSheetOption(
                key: const ValueKey('material-import-pptx'),
                title: '从 PPT 导入',
                subtitle: '选择 .pptx 文件，每张幻灯片算一页',
                onPress: () =>
                    Navigator.of(sheet).pop(_MaterialImportChoice.pptx),
              ),
              ZhixinSheetOption(
                key: const ValueKey('material-import-text'),
                title: '从文本或 Markdown 导入',
                subtitle: '选择 .txt 或 .md 文件',
                onPress: () =>
                    Navigator.of(sheet).pop(_MaterialImportChoice.text),
              ),
            ],
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case _MaterialImportChoice.note:
        await _newNote();
      case _MaterialImportChoice.paste:
        await _importPaste();
      case _MaterialImportChoice.word:
        await _importWord();
      case _MaterialImportChoice.pdf:
        await _importPdf();
      case _MaterialImportChoice.text:
        await _importTextFile();
      case _MaterialImportChoice.pptx:
        await _importPptx();
    }
  }

  /// 新建一条笔记：标题与正文写进 `material` 与 `material_page` 第 1 页，
  /// 来源类型是 `manual`；笔记复用材料表，不另建笔记表（ADR-0154）。
  Future<void> _newNote() async {
    final goals = await _loadGoals();
    if (goals == null || !mounted) return;
    final draft = await showZhixinDialog<_NoteDraft>(
      context: context,
      builder: (_) => _NewNoteDialog(goals: goals, initialGoalId: _goalId),
    );
    if (draft == null || !mounted) return;
    setState(() => _savingNote = true);
    try {
      final id = await AppScope.of(context).library.material.saveAsNote(
        title: draft.title,
        content: draft.content,
        goalId: draft.goalId,
      );
      if (!mounted) return;
      showToast(context, '已保存笔记');
      await _openMaterial(id);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '保存这条笔记',
        kind: 'material_note_save',
        kept: '笔记没有写入',
        next: '可以检查标题与正文后重试',
      );
      showToast(context, message);
    } finally {
      if (mounted) setState(() => _savingNote = false);
    }
  }

  /// 导入前读一次标签列表；归属选项只在打开对话框时用得到。
  Future<List<({String id, String title, bool active})>?> _loadGoals() =>
      loadMaterialGoalChoices(context);

  /// 粘贴原文导入：先填材料名称、类型、出处、标签与第一页原文。
  Future<void> _importPaste() async {
    final goals = await _loadGoals();
    if (goals == null || !mounted) return;
    final drafts = await showZhixinDialog<List<_MaterialDraft>>(
      context: context,
      builder: (_) =>
          _ImportMaterialDialog(goals: goals, initialGoalId: _goalId),
    );
    if (drafts == null || drafts.isEmpty || !mounted) return;
    // 进度只在真正写入时出现；对话框还开着时页面停在原样，不在后面转圈。
    setState(() => _importingPaste = true);
    try {
      final first = drafts.first;
      final id = await AppScope.of(context).library.material.importMaterial(
        title: first.title,
        kind: first.kind,
        sourceRef: first.sourceRef,
        goalId: first.goalId,
        pages: [
          for (final draft in drafts)
            (
              pageNo: draft.pageNo,
              content: draft.content,
              label: draft.label,
              imageHash: null,
              semanticBlocks: null,
            ),
        ],
      );
      await _openImportedMaterial(id);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '导入材料',
        kind: 'materials_import',
        kept: '材料没有写入',
        next: '可以检查内容后重试',
      );
      showToast(context, message);
    } finally {
      if (mounted) setState(() => _importingPaste = false);
    }
  }

  /// 从 Word 导入：先解析文档、确认片段与归属，再写入材料。
  Future<void> _importWord() async {
    final scope = AppScope.of(context);
    final service = scope.library.material;
    final expectedEpoch = service.dataEpoch;
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择 Word 文件',
        type: FileType.custom,
        allowedExtensions: const ['docx'],
      );
      if (file == null || !mounted) return;
      final document = await DocxImport.read(
        file.name,
        file.readAsByteStream(),
      );
      if (!mounted) return;
      final goals = await _loadGoals();
      if (goals == null || !mounted) return;
      final selection = await showDocxReview(
        context,
        document: document,
        goals: goals,
      );
      if (selection == null || !mounted) return;
      // 选完文件、确认片段之后才写入，进度只覆盖写入这一段。
      setState(() => _importingDocument = true);
      final id = await service.importDocx(
        document: document,
        title: selection.title,
        goalId: selection.goalId,
        expectedEpoch: expectedEpoch,
      );
      await _openImportedMaterial(id);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(context, describeDocxImportFailure(context, error, stack));
    } finally {
      if (mounted) setState(() => _importingDocument = false);
    }
  }

  /// 从 PDF 导入：在本机用 PDFium 按页读取文字层。
  Future<void> _importPdf() async {
    final scope = AppScope.of(context);
    final service = scope.library.material;
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: '选择 PDF 文件',
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
      );
      if (picked == null || !mounted) return;
      final size = await picked.length();
      if (!mounted) return;
      if (size != null && size > maxPdfBytes) {
        showToast(context, 'PDF 文件超过 512 MB 限制');
        return;
      }

      if (!mounted) return;
      final goals = await scope.study.plan.goals();
      if (!mounted) return;
      final choice = await showGoalChoice(
        context,
        goals: goals,
        initialGoalId: _goalId,
        title: '这份 PDF 属于哪个标签',
        note: '将在本机逐页提取文字层，不上传、不需要登录，也不消耗积分；扫描页先保留为空正文。',
      );
      if (choice == null || !mounted) return;
      final task = PdfImportTask();
      showActionToast(
        context,
        '正在本机解析 PDF…',
        label: '取消',
        onPressed: task.cancel,
      );
      setState(() => _importingPdf = true);
      final parsed = await service.importPdf(
        fileName: picked.name,
        stream: picked.readAsByteStream(),
        goalId: choice.goalId,
        expectedEpoch: service.dataEpoch,
        task: task,
      );
      if (!mounted) return;
      showToast(context, '已导入 ${parsed.pageCount} 页 PDF');
      await _openImportedMaterial(parsed.materialId);
    } on UserFailure catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } on PdfImportCancelled {
      if (!mounted) return;
      showToast(context, '已取消 PDF 导入');
    } on FormatException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '导入 PDF 材料',
          kind: 'materials_import_pdf',
          kept: '已有的材料没有改动',
          next: '请检查文件完整性后重试',
        ),
      );
    } finally {
      if (mounted) setState(() => _importingPdf = false);
    }
  }

  Future<void> _importTextFile() async {
    final scope = AppScope.of(context);
    final service = scope.library.material;
    final epoch = service.dataEpoch;
    setState(() => _importingDocument = true);
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择文本或 Markdown 文件',
        type: FileType.custom,
        allowedExtensions: const ['txt', 'md'],
      );
      if (file == null || !mounted) return;
      final document = await TextImport.read(
        file.name,
        file.readAsByteStream(),
      );
      final goals = await scope.study.plan.goals();
      if (!mounted) return;
      final choice = await showGoalChoice(
        context,
        goals: goals,
        initialGoalId: _goalId,
        title: '导入文本材料',
        note: '${file.name}，共 ${document.pages.length} 页。',
      );
      if (choice == null || !mounted) return;
      final title = file.name
          .replaceFirst(RegExp(r'\.(txt|md)$', caseSensitive: false), '')
          .trim();
      final id = await service.importMaterial(
        title: title.isEmpty ? '文本材料' : title,
        sourceRef: document.fileName,
        pages: document.pages,
        goalId: choice.goalId,
        expectedEpoch: epoch,
      );
      if (mounted) await _openImportedMaterial(id);
    } catch (error, stack) {
      if (mounted) {
        showToast(
          context,
          error is FormatException
              ? error.message
              : describeFailure(
                  context,
                  error,
                  stack,
                  action: '导入文本材料',
                  kind: 'materials_import_text',
                  kept: '已有材料没有改动',
                  next: '请检查文件后重试',
                ),
        );
      }
    } finally {
      if (mounted) setState(() => _importingDocument = false);
    }
  }

  Future<void> _importPptx() async {
    final scope = AppScope.of(context);
    final service = scope.library.material;
    final expectedEpoch = service.dataEpoch;
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择 PPT 文件',
        type: FileType.custom,
        allowedExtensions: const ['pptx'],
      );
      if (file == null || !mounted) return;
      final size = await file.length();
      if (!mounted) return;
      if (size != null && size > maxPptxBytes) {
        showToast(context, 'PPTX 文件超过 16 MB 上限');
        return;
      }
      final document = await PptxImport.read(
        file.name,
        file.readAsByteStream(),
      );
      if (!mounted) return;
      final goals = await scope.study.plan.goals();
      if (!mounted) return;
      final choice = await showGoalChoice(
        context,
        goals: goals,
        initialGoalId: _goalId,
        title: '这份 PPT 属于哪个标签',
        note: '每张幻灯片算一页，将在本机提取形状文字、表格文字与备注。',
      );
      if (choice == null || !mounted) return;
      setState(() => _importingDocument = true);
      final title = file.name
          .replaceAll(RegExp(r'\.pptx$', caseSensitive: false), '')
          .trim();
      final id = await service.importPptx(
        document: document,
        title: title.isEmpty ? 'PPT 演示文稿' : title,
        goalId: choice.goalId,
        expectedEpoch: expectedEpoch,
      );
      if (!mounted) return;
      showToast(context, '已导入 ${document.pages.length} 页 PPT');
      await _openImportedMaterial(id);
    } on UserFailure catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } on FormatException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '导入 PPT 材料',
          kind: 'materials_import_pptx',
          kept: '已有的材料没有改动',
          next: '请检查文件后重试',
        ),
      );
    } finally {
      if (mounted) setState(() => _importingDocument = false);
    }
  }

  /// 打开刚导入的材料；列表由订阅刷新，返回之后不再重读。
  Future<void> _openImportedMaterial(String id) async {
    if (!mounted) return;
    await _openMaterial(id);
  }

  /// 讨论页签：按日期分组，每行是标题、最后一条消息首行与关联题目数。
  Widget _discussionsTab(ZhixinTheme theme) {
    return Column(
      children: [
        _noticeLine(theme, _discussionNotice, () {
          setState(() {
            _discussionNotice = null;
            _discussionStream = _createDiscussionsStream();
          });
        }),
        Expanded(
          child: LiveView<RecordsView>(
            stream: _discussionStream,
            onData: _onDiscussions,
            onError: _onDiscussionsError,
            builder: (context, view, loading) {
              final records = _records;
              return FadeIn(
                trigger: (loading, _goalId),
                playOnInit: false,
                child: loading && _discussionNotice != null
                    ? const SizedBox.shrink()
                    : loading
                    ? _skeleton(theme)
                    : records.isEmpty
                    ? SingleChildScrollView(
                        padding: theme.space.pageInsets(
                          top: theme.space.xs,
                          bottom:
                              theme.space.xl +
                              MediaQuery.paddingOf(context).bottom,
                        ),
                        child: _goalId != null
                            ? EmptyCard.filtered(
                                compact: _compactViewport,
                                title: '这个标签下还没有讨论',
                                description: '可以提问或新建一条讨论，也可以回到“全部标签”查看其他讨论。',
                                onClear: () => _selectGoal(null),
                              )
                            : EmptyCard(
                                compact: _compactViewport,
                                icon: FLucideIcons.messageCircle,
                                title: emptyDiscussions,
                                description: '在对话页的输入条提问，或直接新建一条讨论；讨论按日期收在这里。',
                                action: forui.FButton(
                                  variant: forui.FButtonVariant.secondary,
                                  mainAxisSize: MainAxisSize.min,
                                  onPress:
                                      widget.onStartQuestion ??
                                      () => openNewDiscussion(context),
                                  child: Text(
                                    widget.onStartQuestion != null
                                        ? '去对话提问'
                                        : '新建讨论',
                                  ),
                                ),
                              ),
                      )
                    : _discussionList(context, theme, records),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 把讨论按最近一条消息的日期分组，再排进一列可续读的列表。
  Widget _discussionList(
    BuildContext context,
    ZhixinTheme theme,
    List<ConversationRecord> records,
  ) {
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
    final today = policy.naturalDate(policy.now);
    for (final entry in items) {
      final key = entry.date.year <= 1970
          ? '更早'
          : relativeDayHeading(policy.naturalDate(entry.date), now: today);
      groups.putIfAbsent(key, () => []).add(entry.record);
    }

    final rows = <Widget>[];
    for (final entry in groups.entries) {
      rows.add(
        Padding(
          padding: EdgeInsets.only(
            top: theme.space.md,
            bottom: theme.space.xs,
            left: 2,
          ),
          child: Text(
            entry.key,
            style: theme.text.labelLarge.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ),
      );
      for (final record in entry.value) {
        rows.add(_discussionRow(theme, record));
        rows.add(const HairlineDivider());
      }
    }

    return AutoLoadMore(
      enabled: _paged.hasMore && !_paged.loadingMore && !_paged.loadMoreFailed,
      onLoadMore: _loadMore,
      child: ListView.builder(
        key: const ValueKey('records-discussions-list'),
        controller: _discussionsScroll,
        padding: EdgeInsets.fromLTRB(
          theme.space.page,
          0,
          theme.space.page,
          _listBottomInset(context, theme),
        ),
        itemCount: rows.length + (_paged.hasMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == rows.length) {
            return LoadMoreFooter(
              label: '读取更早的讨论',
              loading: _paged.loadingMore,
              onPressed: _loadMore,
            );
          }
          return rows[index];
        },
      ),
    );
  }

  String _discussionTitle(ConversationRecord record) =>
      record.title.trim().isNotEmpty
      ? record.title.trim()
      : record.displayTitle;

  /// 一行讨论：标题、最后一条消息首行与右侧关联题目数。
  Widget _discussionRow(ZhixinTheme theme, ConversationRecord record) {
    final title = _discussionTitle(record);
    final preview = ((record.preview ?? record.lastUserMessage) ?? '').trim();
    final previewLine = preview.isEmpty
        ? ''
        : plainSummary(preview.split('\n').first.trim(), max: 120);
    final generating = DiscussionActivity.isGenerating(record.id);
    final meta = [
      if (generating) '正在生成回答',
      if (record.tagNames.isNotEmpty)
        '标签：${record.tagNames.take(2).join('、')}'
            '${record.tagNames.length > 2 ? ' 等 ${record.tagNames.length} 个' : ''}',
    ].join(' · ');
    return _paneSelected(
      theme,
      LibraryDetail.discussion(record.id),
      ZhixinInteractiveRow(
        rowKey: ValueKey('record-row-${record.id}'),
        previewTitle: title,
        previewSubtitle: previewLine,
        clipRadius: BorderRadius.zero,
        leadingSwipe: ZhixinSwipeAction(
          label: '打开讨论',
          icon: FLucideIcons.messageCircle,
          onTriggered: () => _openDiscussion(record.id),
        ),
        trailingSwipe: ZhixinSwipeAction(
          label: '清空',
          icon: FLucideIcons.trash2,
          destructive: true,
          onTriggered: () => _clear(record),
        ),
        contextActions: [
          ZhixinContextAction(
            label: '打开讨论',
            icon: FLucideIcons.messageCircle,
            onSelected: () => _openDiscussion(record.id),
          ),
          ZhixinContextAction(
            label: '改标签',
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
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openDiscussion(record.id),
          child: PressFeedback.dim(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ZhixinHero(
                          tag: ZhixinHeroTags.continueEntry(record.id),
                          child: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.text.bodyLarge.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (previewLine.isNotEmpty && previewLine != title) ...[
                          const SizedBox(height: 3),
                          Text(
                            previewLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: planMetaStyle(theme),
                          ),
                        ],
                        if (meta.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(meta, style: planMetaStyle(theme)),
                        ],
                      ],
                    ),
                  ),
                  if (record.questionCount > 0) ...[
                    const SizedBox(width: 12),
                    Text(
                      '${record.questionCount} 道题',
                      style: planMetaStyle(theme),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 首读失败时的说明条：可重试，已经读出的内容不动。
  Widget _noticeLine(ZhixinTheme theme, String? notice, VoidCallback onRetry) {
    if (notice == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        theme.space.xs,
        theme.space.page,
        theme.space.xs,
      ),
      child: InlineNotice(message: notice, onRetry: onRetry),
    );
  }

  /// 首读占位：与列表行同高的静态骨架，读完原位替换并淡入。
  Widget _skeleton(ZhixinTheme theme) => SingleChildScrollView(
    child: DelayedListSkeleton(
      rows: 4,
      padding: theme.space.pageInsets(
        top: theme.space.xs,
        bottom: theme.space.xl + MediaQuery.paddingOf(context).bottom,
      ),
    ),
  );

  Future<void> _changeGoal(ConversationRecord record) async {
    await RecordActions(context: context, goals: _goals).changeGoal(record.id);
  }

  /// 清空一条学习记录；消息与作答一起删除。
  Future<void> _clear(ConversationRecord record) async {
    await RecordActions(
      context: context,
      goals: _goals,
    ).clear(conversationId: record.id, title: _discussionTitle(record));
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
      content: const Text('题目会移入回收站并保留 14 天，可以在“我的 → 回收站”还原。'),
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
}

/// 标签胶囊：选中的一项与全应用其他选中态同用主色浅底配主色文字，其余用页面底色
/// 与描边；长按打开标签操作面板。
class _GoalChip extends StatelessWidget {
  const _GoalChip({
    super.key,
    required this.label,
    this.selected = false,
    this.icon,
    this.dense = false,
    required this.onTap,
    this.onLongPress,
  });

  final String label;
  final bool selected;
  final IconData? icon;
  final bool dense;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final foreground = selected ? theme.colors.primary : theme.colors.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      label: selected ? '$label，已选中，再点打开标签操作' : label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: PressFeedback.scale(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: dense ? 2 : 6),
            child: Container(
              constraints: BoxConstraints(minHeight: dense ? 34 : 36),
              padding: EdgeInsets.symmetric(horizontal: icon == null ? 16 : 10),
              decoration: ShapeDecoration(
                color: selected
                    ? theme.colors.primarySoft
                    : theme.colors.surface,
                shape: RoundedSuperellipseBorder(
                  borderRadius: theme.radius.pill,
                  side: selected
                      ? BorderSide.none
                      : BorderSide(color: theme.colors.outlineVariant),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 16, color: foreground),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    label,
                    style: theme.text.labelLarge.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 题目页签的行内筛选入口：文字加下拉箭头，选中之后换成主色。
class _FilterTrigger extends StatelessWidget {
  const _FilterTrigger({
    super.key,
    required this.label,
    required this.active,
    this.dense = false,
    required this.onTap,
  });

  final String label;
  final bool active;
  final bool dense;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final color = active ? theme.colors.primary : theme.colors.onSurfaceVariant;
    return Semantics(
      button: true,
      label: '$label，点开筛选',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: PressFeedback.dim(
          child: SizedBox(
            height: dense ? 38 : 44,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: theme.text.caption.copyWith(
                    height: 1.43,
                    color: color,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(FLucideIcons.chevronDown, size: 14, color: color),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 行内的文字动作，例如清除筛选。
class _TextAction extends StatelessWidget {
  const _TextAction({
    super.key,
    required this.label,
    required this.onTap,
    this.dense = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: PressFeedback.dim(
          child: SizedBox(
            height: dense ? 38 : 44,
            child: Center(
              child: Text(
                label,
                style: theme.text.caption.copyWith(
                  height: 1.43,
                  fontWeight: FontWeight.w600,
                  color: theme.colors.primary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 标题栏加号打开的新建方式：新建笔记或导入一份材料。
enum _MaterialImportChoice { note, paste, word, pdf, pptx, text }

/// 新建笔记时填的一份草稿：标题、正文与可选标签归属。
class _NoteDraft {
  const _NoteDraft({required this.title, required this.content, this.goalId});

  final String title;
  final String content;
  final String? goalId;
}

/// 粘贴原文时填的一份材料草稿。
class _MaterialDraft {
  const _MaterialDraft({
    required this.title,
    required this.kind,
    required this.pageNo,
    required this.content,
    this.sourceRef,
    this.label,
    this.goalId,
  });

  final String title;
  final MaterialSourceKind kind;
  final int pageNo;
  final String content;
  final String? sourceRef;
  final String? label;
  final String? goalId;
}

/// 导入一份材料：标题、类型、出处与第一页；也可以先只建材料。
///
/// 与材料页原来的导入对话框同一套字段与校验；归属默认选中学习库当前筛选的
/// 标签，用户仍可以在下拉框里改。
class _ImportMaterialDialog extends StatefulWidget {
  const _ImportMaterialDialog({required this.goals, this.initialGoalId});

  final List<({String id, String title, bool active})> goals;
  final String? initialGoalId;

  @override
  State<_ImportMaterialDialog> createState() => _ImportMaterialDialogState();
}

class _ImportMaterialDialogState extends State<_ImportMaterialDialog> {
  final _title = TextEditingController();
  final _source = TextEditingController();
  final _pageNo = TextEditingController(text: '1');
  final _label = TextEditingController();
  final _content = TextEditingController();
  MaterialSourceKind _kind = MaterialSourceKind.text;
  GoalChoice _goal = GoalChoice.unassigned;
  String? _titleError;
  String? _contentError;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialGoalId;
    if (initial != null &&
        widget.goals.any((goal) => goal.id == initial && goal.active)) {
      _goal = GoalChoice(initial);
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _source.dispose();
    _pageNo.dispose();
    _label.dispose();
    _content.dispose();
    super.dispose();
  }

  void _save() {
    final title = _title.text.trim();
    final content = _content.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '填一个材料名称再保存。' : null;
      _contentError = content.isEmpty ? '粘贴至少一页原文后保存。' : null;
    });
    if (_titleError != null || _contentError != null) return;
    final pageNo = int.tryParse(_pageNo.text.trim()) ?? 1;
    Navigator.of(context).pop([
      _MaterialDraft(
        title: title,
        kind: _kind,
        pageNo: pageNo <= 0 ? 1 : pageNo,
        content: content,
        sourceRef: nullableText(_source.text),
        label: nullableText(_label.text),
        goalId: _goal.goalId,
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('导入材料'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _title,
              onChange: (_) {
                if (_titleError != null) setState(() => _titleError = null);
              },
            ),
            label: ZhixinFieldLabel('材料名称', error: _titleError),
            hint: '概率论第 12 讲课件',
            error: fieldErrorMarker(_titleError),
          ),
          SizedBox(height: theme.space.gap),
          ZhixinSelect<MaterialSourceKind>(
            value: _kind,
            label: '类型',
            options: const {
              MaterialSourceKind.text: '纯文本',
              MaterialSourceKind.markdown: 'Markdown',
              MaterialSourceKind.manual: '笔记',
            },
            onChange: (value) =>
                setState(() => _kind = value ?? MaterialSourceKind.text),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(controller: _source),
            label: const Text('出处（可选）'),
            hint: '教材第 8 章，或文件与页码说明',
          ),
          SizedBox(height: theme.space.gap),
          ZhixinSelect<GoalChoice>(
            value: _goal,
            label: goalSelectLabel,
            options: goalChoiceOptionsFrom(widget.goals),
            onChange: (value) =>
                setState(() => _goal = value ?? GoalChoice.unassigned),
          ),
          SizedBox(height: theme.space.gap),
          Row(
            children: [
              SizedBox(
                width: 80,
                child: forui.FTextField(
                  control: .managed(controller: _pageNo),
                  keyboardType: TextInputType.number,
                  label: const Text('页码'),
                ),
              ),
              SizedBox(width: theme.space.sm),
              Expanded(
                child: forui.FTextField(
                  control: .managed(controller: _label),
                  label: const Text('章节或标题（可选）'),
                ),
              ),
            ],
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _content,
              onChange: (_) {
                if (_contentError != null) {
                  setState(() => _contentError = null);
                }
              },
            ),
            minLines: 4,
            maxLines: 10,
            label: ZhixinFieldLabel('页面原文', error: _contentError),
            hint: '先粘贴当前问题涉及的那一页，其他内容再逐步补充。',
            error: fieldErrorMarker(_contentError),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _save),
      ],
    );
  }
}

/// 新建一条笔记：只填标题、正文与可选标签；保存时写一份 `manual` 材料与第 1 页。
///
/// 笔记复用材料表，不另建笔记表（ADR-0154）；保存之后按材料打开详情，正文可以
/// 继续编辑。
class _NewNoteDialog extends StatefulWidget {
  const _NewNoteDialog({required this.goals, this.initialGoalId});

  final List<({String id, String title, bool active})> goals;
  final String? initialGoalId;

  @override
  State<_NewNoteDialog> createState() => _NewNoteDialogState();
}

class _NewNoteDialogState extends State<_NewNoteDialog> {
  final _title = TextEditingController();
  final _content = TextEditingController();
  GoalChoice _goal = GoalChoice.unassigned;
  String? _titleError;
  String? _contentError;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialGoalId;
    if (initial != null &&
        widget.goals.any((goal) => goal.id == initial && goal.active)) {
      _goal = GoalChoice(initial);
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _content.dispose();
    super.dispose();
  }

  void _save() {
    final title = _title.text.trim();
    final content = _content.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '写一个笔记标题再保存。' : null;
      _contentError = content.isEmpty ? '写下笔记正文再保存。' : null;
    });
    if (_titleError != null || _contentError != null) return;
    Navigator.of(context)
        .pop(_NoteDraft(title: title, content: content, goalId: _goal.goalId));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('新建笔记'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            key: const ValueKey('note-title-field'),
            control: .managed(
              controller: _title,
              onChange: (_) {
                if (_titleError != null) setState(() => _titleError = null);
              },
            ),
            label: ZhixinFieldLabel('笔记标题', error: _titleError),
            hint: '极值的判别步骤',
            error: fieldErrorMarker(_titleError),
          ),
          SizedBox(height: theme.space.gap),
          ZhixinSelect<GoalChoice>(
            value: _goal,
            label: goalSelectLabel,
            options: goalChoiceOptionsFrom(widget.goals),
            onChange: (value) =>
                setState(() => _goal = value ?? GoalChoice.unassigned),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            key: const ValueKey('note-content-field'),
            control: .managed(
              controller: _content,
              onChange: (_) {
                if (_contentError != null) {
                  setState(() => _contentError = null);
                }
              },
            ),
            minLines: 6,
            maxLines: 12,
            label: ZhixinFieldLabel('笔记正文', error: _contentError),
            hint: '先写结论，再补步骤或例子。',
            error: fieldErrorMarker(_contentError),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _save),
      ],
    );
  }
}
