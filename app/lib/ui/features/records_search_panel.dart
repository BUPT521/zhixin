import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material;

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/learning_service.dart';
import '../../application/paged_result.dart';
import '../../application/search_models.dart';
import '../../application/search_service.dart';
import '../../application/search_index_service.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/evidence.dart';
import '../../domain/models/material.dart';
import '../../domain/models/question.dart';
import '../../domain/models/search.dart';
import '../../domain/models/study.dart';
import '../shared/failure_feedback.dart';
import '../design/filter_condition_line.dart';
import '../shared/goal_picker.dart';
import 'navigation.dart';
import 'record_actions.dart';
import 'records_search_filter_sheet.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_result_widgets.dart';
import '../shared/search_state.dart';
import '../shared/search_results_view.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_ticks.dart';
import '../design/zhixin_toast.dart';

/// 记录类查找的读法：页面默认走应用根里的检索服务，测试可以换一份来控制完成
/// 顺序；与安排查找的入口保持同一种注入方式。
typedef RecordsSearchRunner = Future<PagedResult<SearchEntry>> Function(
  String query, {
  required EvidenceScope scope,
  required int offset,
  required int pageSize,
  required List<EvidenceHit> semanticHits,
});

/// 记录类来源的查找：题目、材料与讨论共用一套“原样 + 关键词 + 语义”的检索，
/// 按当前范围拆开后各自成行。
///
/// 查找范围是用户主动选择的，默认本机全部记录；回答时使用的范围由当前讨论
/// 决定，两者不共用。原文与关键词查找不调用网络，断网或没有配置模型时同样
/// 可用；用户按下“按意思找”之后才请求嵌入服务，语义命中与本地结果按名次
/// 融合成同一份记录列表，再按范围拆开。
///
/// 第一页、翻页、请求序号与空态都由共用的 [SearchState] 负责，页面只给取页函数
/// 与行渲染；条件留在页面上，换条件或换范围时发起一次新的查找。
class RecordsSearchPanel extends StatefulWidget {
  const RecordsSearchPanel({
    super.key,
    this.range = SearchRange.questions,
    this.input,
    this.preview,
    required this.onOpenLearning,
    required this.onOpenDiscussion,
    this.onOpenLearningRedo,
    this.search,
    this.scope,
  });

  /// 当前范围：题目、材料或讨论；“全部”里每组各用一个面板做预览。
  final SearchRange range;

  final Future<void> Function(String questionId) onOpenLearning;
  final Future<void> Function(String conversationId) onOpenDiscussion;

  /// 从一条记录直接进入“先不看上次”的复查；为空时结果行不提供这项动作。
  final Future<void> Function(String questionId)? onOpenLearningRedo;

  /// 查找读法；为空时走应用根里的检索服务，测试可以换一份。
  final RecordsSearchRunner? search;

  /// 记录类三个范围共用的查找范围；为空时只在本面板内保持（单独挂载时）。
  ///
  /// 上提到 [SearchPage] 之后，切到“全部”或别的范围再回来，筛选条件仍在，
  /// 并作用于“全部”里的题目、材料与讨论三组。
  final ValueNotifier<EvidenceScope>? scope;

  final SearchInput? input;
  final SearchPreview? preview;

  @override
  State<RecordsSearchPanel> createState() => _RecordsSearchPanelState();
}

class _RecordsSearchPanelState extends State<RecordsSearchPanel> {
  /// 一次“按意思找”最多取多少条语义候选；融合后仍按页面大小切片。
  static const int _semanticLimit = 40;

  late final _input = widget.input ?? SearchInput(text: widget.preview?.query);
  TextEditingController get _query => _input.controller;
  FocusNode get _searchFocus => _input.focus;
  final ScrollController _scroll = ScrollController();

  /// 查找的共用状态：请求序号、结果、翻页与空态都由它保存。
  late final SearchState<SearchEntry> _searchState = SearchState<SearchEntry>(
    pageSize: widget.preview == null ? kSearchPageSize : searchPreviewSize,
    key: (entry) => entry.key,
  );

  /// 最近一次失败时的说明；第一页失败显示在结果区，翻页失败留在列表上方。
  String? _notice;

  /// 这一份结果对应的条件；空态标题与翻页都用它，查询条件留在页面上。
  String _appliedQuery = '';

  late final ValueNotifier<EvidenceScope> _scopeFilter =
      widget.scope ?? ValueNotifier(const EvidenceScope.userAll());
  EvidenceScope get _scope => _scopeFilter.value;

  /// 筛选面板是否打开；页面推入的过渡里用户先点了筛选时，不再抢输入焦点。
  bool _filterSheetOpen = false;

  /// 本次融合使用的语义命中；查询或范围变化时清空，需要重新按。
  List<EvidenceHit> _semanticHits = const [];
  IndexCancelToken? _semanticToken;
  bool _semanticLoading = false;
  bool _semanticFailed = false;

  /// 这一次只按关键词找到了结果：查询向量没有取到，或者向量集合这一路失败，
  /// 界面据此说明原因。
  bool _semanticKeywordOnly = false;

  /// 只按关键词时向量集合这一路的失败原因；为空表示问题出在查询向量。
  IndexFailure _semanticVectorFailure = IndexFailure.none;

  /// 全文这一路失败时仍保留向量结果，页面据此说明本次只按语义查找。
  IndexFailure _semanticTextFailure = IndexFailure.none;
  bool _semanticEmptyIndex = false;
  bool _semanticAttempted = false;

  List<LearningGoal> _goals = const [];
  List<Material> _materials = const [];

  /// 题目行要带掌握度与下次复习日期，只读一次题目与目标，再按编号取用。
  List<Question> _questions = const [];

  /// 讨论行要带关联题数与最后消息摘要；按会话编号缓存这次读到的记录。
  final Map<String, ConversationRecord?> _conversations = {};

  bool _scopeOptionsRequested = false;

  /// 语义检索入口只对打开开发者模式的设备显示；普通用户只看到原文与关键词查找。
  bool _developerMode = false;

  @override
  void initState() {
    super.initState();
    _searchState.addListener(_onSearchStateChanged);
    _scopeFilter.addListener(_onScopeChanged);
    if (widget.preview != null) return;
    // 输入框在页面推入的过渡结束后再取焦点。过渡期间用户先点了标题栏的筛选，
    // 面板已经打开，这时再弹键盘会盖住面板，所以跳过这一次聚焦。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => focusSearchAfterTransition(
        context,
        _searchFocus,
        skip: () => _filterSheetOpen,
      ),
    );
  }

  /// 共用状态每次变化（开始读、读完、翻页、失败）都重画一次，并更新“全部”的组状态。
  void _onSearchStateChanged() {
    if (!mounted) return;
    _publishPreview();
    setState(() {});
  }

  /// 共享的查找范围变了：换条件重取第一页；没有关键词时只更新筛选入口与说明。
  void _onScopeChanged() {
    if (!mounted) return;
    setState(() {});
    final query = _query.text.trim();
    if (query.isNotEmpty) unawaited(_search(query));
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
    if (_scopeOptionsRequested) return;
    _scopeOptionsRequested = true;
    if (_query.text.trim().isNotEmpty) unawaited(_search(_query.text));
    unawaited(_loadOptions());
    if (widget.preview != null) return;
    unawaited(_readDeveloperMode());
  }

  /// 同一页里从题目切到材料或讨论：沿用关键词与筛选范围，按新范围重查。
  ///
  /// 三个范围共用同一个 `SearchPage`，面板状态会被复用；若只换 `range` 而不
  /// 重查，旧的题目结果会按材料行渲染成空行，页面看起来一直没有结果。
  @override
  void didUpdateWidget(covariant RecordsSearchPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.range == widget.range) return;
    _cancelSemantic();
    _notice = null;
    final query = _query.text.trim();
    _searchState.clear();
    if (query.isNotEmpty) unawaited(_search(query));
  }

  /// 读开发者模式；读不到按没有开启处理，语义检索入口不显示。
  Future<void> _readDeveloperMode() async {
    try {
      final mode = await AppScope.of(context).accountServices.account
          .developerMode();
      if (mounted && mode) setState(() => _developerMode = true);
    } catch (_) {
      // 保持不显示。
    }
  }

  @override
  void dispose() {
    _searchState.dispose();
    _scopeFilter.removeListener(_onScopeChanged);
    if (widget.scope == null) _scopeFilter.dispose();
    _semanticToken?.cancel();
    if (widget.input == null) _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 读筛选面板要列的目标、材料，以及题目行要用的题目与目标名称。
  ///
  /// 预览里只读题目范围与讨论需要的部分，选项读不到时仍可查找，不阻塞本次查找。
  Future<void> _loadOptions() async {
    try {
      final scope = AppScope.of(context);
      final full = widget.preview == null;
      final needsQuestions = full || widget.range == SearchRange.questions;
      final (goals, materials, questions) = await (
        // 结果行与筛选范围要能认出已暂停或已结束目标的名称；不能把仍持有
        // 题目的目标误写成“目标已删除”。
        scope.study.plan.goals(),
        full ? scope.library.material.list() : Future.value(const <Material>[]),
        needsQuestions
            ? scope.chat.learning.listQuestions()
            : Future.value(const <Question>[]),
      ).wait;
      if (!mounted) return;
      // 单范围里结果回来时若还在推入动画里，等动画结束再填，免得滑入途中整页重建。
      if (widget.preview == null) await context.afterTransition();
      if (!mounted) return;
      setState(() {
        _goals = goals;
        _materials = materials;
        _questions = questions;
      });
    } catch (_) {
      // 范围选项读取失败时仍可查找，不阻塞本次查找。
    }
  }

  /// 取消耗时中的语义请求并回到纯本地结果。
  void _cancelSemantic() {
    _semanticToken?.cancel();
    _semanticToken = null;
    _semanticHits = const [];
    _semanticLoading = false;
    _semanticFailed = false;
    _semanticKeywordOnly = false;
    _semanticVectorFailure = IndexFailure.none;
    _semanticEmptyIndex = false;
    _semanticAttempted = false;
  }

  /// 输入停下之后再查一次；删空时立即回到入口提示并取消未完成的语义状态。
  void _onQueryChanged(String text) {
    final query = text.trim();
    _cancelSemantic();
    _notice = null;
    _appliedQuery = query;
    _searchState.onQueryChanged(
      active: query.isNotEmpty,
      fetch: (offset) => _fetchPage(query, offset),
    );
  }

  /// 清空输入框并回到初始引导。
  void _clearSearch() {
    _query.clear();
    unawaited(_search(''));
  }

  /// 一次查找：换一个请求序号，晚到的旧结果由共用状态丢弃。
  Future<void> _search(String text) async {
    final query = text.trim();
    _cancelSemantic();
    _notice = null;
    _appliedQuery = query;
    if (query.isEmpty) {
      _searchState.clear();
      return;
    }
    await _searchState.refresh(
      active: true,
      fetch: (offset) => _fetchPage(query, offset),
    );
  }

  /// 失败说明里的“重试”：清掉语义状态后按当前关键词与筛选范围立即重查。
  void _retrySearch() {
    _cancelSemantic();
    final query = _query.text.trim();
    if (query.isEmpty) {
      _searchState.clear();
      return;
    }
    unawaited(_search(query));
  }

  /// 取一页结果：服务直接返回共用的分页结果。
  ///
  /// 失败时在当前查询仍然有效的前提下生成页面说明，兼顾防抖触发与立即提交。
  Future<PagedResult<SearchEntry>> _fetchPage(
    String query,
    int offset, {
    String? action,
    String? kind,
    String? next,
  }) async {
    final loadingMore = _searchState.loadingMore;
    try {
      final page = await _fetchEntries(query, offset);
      if (page.items.isNotEmpty) {
        if (widget.range == SearchRange.questions) {
          unawaited(_ensureQuestionMeta(page.items));
        } else if (widget.range == SearchRange.discussions) {
          unawaited(_ensureConversationMeta(page.items));
        }
      }
      return page;
    } catch (error, stack) {
      if (mounted && query == _appliedQuery) {
        _notice = describeSearchFailure(
          context,
          error,
          stack,
          action: action ?? '查找记录',
          kind: kind ?? 'search',
          kept: '已经保存的记录没有改动',
          next: next,
          loadingMore: loadingMore,
        );
      }
      rethrow;
    }
  }

  /// 取一页记录类结果：按当前范围拆开；注入的读法仍返回混合结果，这里按范围使用。
  Future<PagedResult<SearchEntry>> _fetchEntries(
    String query,
    int offset,
  ) async {
    final injected = widget.search;
    if (injected != null) {
      return injected(
        query,
        scope: _scope,
        offset: offset,
        pageSize: _searchState.pageSize,
        semanticHits: _semanticHits,
      );
    }
    return AppScope.of(context).library.search.searchGroupPage(
      query,
      kind: switch (widget.range) {
        SearchRange.materials => RecordSearchKind.material,
        SearchRange.discussions => RecordSearchKind.discussion,
        _ => RecordSearchKind.question,
      },
      scope: _scope,
      offset: offset,
      pageSize: _searchState.pageSize,
      semanticHits: _semanticHits,
      countAll: widget.preview != null,
    );
  }

  /// 题目行要的掌握度、下次复习日期与目标归属：缺哪道题就补读一次题目列表。
  Future<void> _ensureQuestionMeta(List<SearchEntry> entries) async {
    final known = {for (final question in _questions) question.id};
    final missing = <String>{};
    for (final entry in entries) {
      for (final hit in entry.hits) {
        if (hit.kind != EvidenceKind.question &&
            hit.kind != EvidenceKind.answer) {
          continue;
        }
        final id = hit.location.questionId;
        if (id != null && !known.contains(id)) missing.add(id);
      }
    }
    if (missing.isEmpty) return;
    try {
      final scope = AppScope.of(context);
      final questions = await scope.chat.learning.listQuestions();
      final goals = await scope.study.plan.activeGoals();
      if (!mounted) return;
      _questions = questions;
      _goals = goals;
      setState(() {});
    } catch (_) {
      // 题目标识仍在，标题与去向照常可用；元数据缺的只是掌握度与日期。
    }
  }

  /// 讨论行要的关联题数与最后消息摘要：缺哪条会话就补读一次会话记录。
  Future<void> _ensureConversationMeta(List<SearchEntry> entries) async {
    final ids = <String>{};
    for (final entry in entries) {
      for (final hit in entry.hits) {
        final id = hit.location.conversationId;
        if (id != null && !_conversations.containsKey(id)) ids.add(id);
      }
    }
    if (ids.isEmpty) return;
    try {
      // 记录列表带最后一条消息与关联题数；先按一页会话元数据补齐。
      final records = await AppScope.of(context).chat.discussion
          .records(limit: 500);
      for (final record in records) {
        if (ids.contains(record.id)) _conversations[record.id] = record;
      }
    } catch (_) {
      // 列表读不到时逐条退回，仍能拿到题数。
    }
    if (!mounted) return;
    final discussion = AppScope.of(context).chat.discussion;
    for (final id in ids.where((id) => !_conversations.containsKey(id))) {
      try {
        _conversations[id] = await discussion.byId(id);
      } catch (_) {
        _conversations[id] = null;
      }
    }
    if (mounted) setState(() {});
  }

  /// 先取语义命中，再以同一份命中重查第一页；本地结果在等待期间保持不动。
  ///
  /// 查询向量取不到时索引照常给出关键词候选，状态行说明这次只按关键词。
  Future<void> _searchByMeaning() async {
    final query = _query.text.trim();
    if (query.isEmpty || _semanticLoading) return;
    final scope = AppScope.of(context);
    final index = scope.library.searchIndex;
    _semanticToken?.cancel();
    final token = IndexCancelToken();
    _semanticToken = token;
    setState(() {
      _semanticLoading = true;
      _semanticFailed = false;
      _semanticKeywordOnly = false;
      _semanticVectorFailure = IndexFailure.none;
      _semanticTextFailure = IndexFailure.none;
      _semanticEmptyIndex = false;
      _semanticAttempted = false;
      _notice = null;
    });
    IndexResult result;
    try {
      result = await index.search(
        query,
        scope: _scope,
        limit: _semanticLimit,
        cancelToken: token,
      );
    } catch (_) {
      result = const IndexResult(failure: IndexFailure.error);
    }
    if (!mounted || !identical(_semanticToken, token)) return;
    _semanticToken = null;
    if (result.failure == IndexFailure.cancelled) {
      setState(() => _semanticLoading = false);
      return;
    }
    if (!result.usable) {
      setState(() {
        _semanticLoading = false;
        _semanticFailed = true;
        _semanticHits = const [];
        _semanticAttempted = true;
      });
      return;
    }
    setState(() {
      _semanticLoading = false;
      _semanticHits = result.hits;
      _semanticEmptyIndex =
          result.entries == 0 && result.textFailure == IndexFailure.none;
      _semanticKeywordOnly = result.keywordOnly;
      _semanticVectorFailure = result.vectorFailure;
      _semanticTextFailure = result.textFailure;
      _semanticAttempted = true;
    });
    if (result.hits.isNotEmpty) await _reloadFused(query);
  }

  /// 用已经取回的语义命中重查第一页，整表按融合顺序刷新。
  Future<void> _reloadFused(String query) async {
    _appliedQuery = query;
    _notice = null;
    await _searchState.refresh(
      active: true,
      fetch: (offset) => _fetchPage(
        query,
        offset,
        action: _semanticKeywordOnly ? '合并关键词找到的结果' : '合并按意思找到的结果',
        kind: 'search_fusion',
        next: '可以再按一次“按意思找”',
      ),
    );
  }

  /// 把这一条来源加入下一次回答；只保存在应用根上，不写进记录。
  void _bring(EvidenceHit hit) {
    AppScope.of(context).broughtSources.add(hit.identity);
    setState(() {});
  }

  Future<void> _openMaterial(EvidenceHit hit) async {
    final materialId = hit.location.materialId;
    if (materialId == null) return;
    await openMaterial(
      context,
      materialId,
      pageFrom: hit.location.pageNo,
      pageTo: hit.location.pageNo,
      stepTitle: '搜索命中的原文',
    );
  }

  /// 复查（先不看上次）：先读这条记录有没有未提交草稿。
  ///
  /// 查找结果只带命中，没有记录本身的状态；草稿里的作答与已提交的作答会同时
  /// 出现在命中里，直接进复查会让人以为上次已经完成。因此点按之后读一次记录，
  /// 有草稿就接着作答，与记录列表“有草稿时不出现复查”的规则一致。
  Future<void> _openRedo(SearchEntry entry) async {
    final questionId = _questionIdOf(entry);
    final redo = widget.onOpenLearningRedo;
    if (questionId == null || redo == null) return;
    final QuestionView view;
    try {
      view = await AppScope.of(context).chat.learning.loadQuestion(questionId);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '读取这条记录',
          kind: 'records_search_record_read',
          kept: '这条记录没有改动',
          next: retryAgain,
        ),
      );
      return;
    }
    if (!mounted) return;
    if (view.openAttempt != null) {
      await widget.onOpenLearning(questionId);
      return;
    }
    await redo(questionId);
  }

  String get _scopeLabel {
    return switch (_scope.kind) {
      EvidenceScopeKind.all => '本机全部记录',
      EvidenceScopeKind.goal => goalTagLabel(_goals, _scope.goalId),
      EvidenceScopeKind.material =>
        '材料：${_materials.where((material) => material.id == _scope.materialId).map((material) => material.title).firstOrNull ?? '已删除的材料'}',
    };
  }

  /// 一条状态行，说明语义这一步正在做什么、为什么没有补充结果。
  String? get _semanticStatus {
    if (_semanticLoading) return '正在检索…';
    if (_semanticFailed) return '检索索引没有完成，下面是原文与关键词结果';
    if (_semanticTextFailure != IndexFailure.none) {
      return '只按语义查找：全文这一路这次没有完成，可以再按一次“按意思找”';
    }
    if (_semanticEmptyIndex) return '检索索引还没有内容，暂时按原文与关键词查找';
    if (_semanticKeywordOnly) {
      // 查询向量没算出来与向量集合这一份没读出来是两回事：前者看网络与凭据，
      // 后者看索引本身，状态行分开说，不把两种原因混成一句。
      if (_semanticVectorFailure != IndexFailure.none) {
        return '只按关键词查找：向量索引这一份这次没有读完，可以再按一次“按意思找”';
      }
      return '只按关键词查找：这次没有取到查询向量，可以再按一次“按意思找”';
    }
    if (_semanticAttempted && _semanticHits.isEmpty) return '索引里没有其他相关的记录';
    return null;
  }

  /// 打开筛选面板：范围按全部记录、目标与材料三组列，选中一项就生效。
  Future<void> _openFilterSheet() async {
    // 面板改的是整页的条件，打开之前先收起键盘，免得面板与输入法挤在一起。
    _searchFocus.unfocus();
    _filterSheetOpen = true;
    try {
      await showRecordsSearchFilterSheet(
        context,
        goals: _goals,
        materials: _materials,
        scope: _scope,
        onSelected: _selectScope,
      );
    } finally {
      _filterSheetOpen = false;
    }
  }

  /// 换一个查找范围并按新范围重查；同一个范围不重复查。
  void _selectScope(EvidenceScope scope) {
    if (_sameScope(scope, _scope)) return;
    _scopeFilter.value = scope;
  }

  /// 两个查找范围是否指向同一组记录；[EvidenceScope] 没有值相等的定义。
  static bool _sameScope(EvidenceScope left, EvidenceScope right) =>
      left.kind == right.kind &&
      left.goalId == right.goalId &&
      left.materialId == right.materialId;

  /// 从“没有命中”的空态回到全部记录再查一次；查询与查看位置保留。
  void _resetScope() {
    _scopeFilter.value = const EvidenceScope.userAll();
  }

  /// 当前范围对应的搜索框键：用例按它定位输入框，各范围各自保留自己的键。
  Key get _searchFieldKey => switch (widget.range) {
    SearchRange.materials => const ValueKey('materials-search-field'),
    SearchRange.discussions => const ValueKey('discussions-search-field'),
    _ => const ValueKey('questions-search-field'),
  };

  /// 当前范围的输入提示。
  String get _hint => switch (widget.range) {
    SearchRange.materials => '搜索材料标题、页码或正文',
    SearchRange.discussions => '搜索讨论里的消息',
    _ => '搜索题目题干或参考解法',
  };

  /// 当前范围的入口说明。
  Widget _entry() => switch (widget.range) {
    SearchRange.materials => const EmptyCard(
      icon: FLucideIcons.search,
      title: '输入要查找的文字',
      description: '输入材料标题、页码或正文里的词，查找材料页。',
    ),
    SearchRange.discussions => const EmptyCard(
      icon: FLucideIcons.search,
      title: '输入要查找的文字',
      description: '输入讨论里的原句或关键词，查找相关讨论。',
    ),
    _ => const EmptyCard(
      icon: FLucideIcons.search,
      title: '输入要查找的文字',
      description: '输入题干、公式或关键词，查找题目与作答。',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final state = _searchState;
    if (widget.preview != null) return _resultsArea(theme);
    return SearchPageFrame(
      range: widget.range,
      // 每页各有一枚筛选入口，放范围条右侧：三个记录类范围共用同一份查找范围。
      actions: [
        SearchFilterButton(
          key: const ValueKey('records-search-filter-entry'),
          icon: FLucideIcons.listFilter,
          tooltip: '筛选查找范围',
          active: _scope.kind != EvidenceScopeKind.all,
          onPressed: _openFilterSheet,
        ),
      ],
      searchFieldKey: _searchFieldKey,
      input: _input,
      hint: _hint,
      onChanged: _onQueryChanged,
      onSubmitted: _search,
      onCleared: () => _search(''),
      scroll: _scroll,
      controls: _controls(theme),
      busy: state.isLoading && state.page != null,
      banner: _broughtBanner(theme),
      results: _resultsArea(theme),
    );
  }

  /// 已经加入下一次回答的来源与清除入口；没有来源时不占位置。
  Widget? _broughtBanner(ZhixinTheme theme) {
    if (AppScope.of(context).broughtSources.length == 0) return null;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        theme.space.xs,
        theme.space.page,
        0,
      ),
      child: Row(
        children: [
          Icon(FLucideIcons.listChecks, size: 16, color: theme.colors.primary),
          SizedBox(width: theme.space.xs),
          Expanded(
            child: Text(
              '已加入 ${AppScope.of(context).broughtSources.length} 条来源，'
              '只对下一次回答有效。',
              style: theme.text.bodySmall,
            ),
          ),
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: () {
              setState(() => AppScope.of(context).broughtSources.clear());
            },
            child: const Text('清除'),
          ),
        ],
      ),
    );
  }

  /// 当前筛选的说明与“按意思找”；没有打开开发者模式时只剩条件行。
  Widget? _controls(ZhixinTheme theme) {
    final scoped = _scope.kind != EvidenceScopeKind.all;
    final condition = scoped
        ? FilterConditionLine(text: '当前筛选：$_scopeLabel', onClear: _resetScope)
        : null;
    if (!_developerMode) return condition;
    final configured = AppScope.of(context).library.searchIndex.configured;
    final status = _semanticStatus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (condition != null) ...[condition, SizedBox(height: theme.space.xs)],
        forui.FButton(
          variant: forui.FButtonVariant.outline,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          onPress: configured && !_semanticLoading ? _searchByMeaning : null,
          prefix: const Icon(FLucideIcons.brain),
          child: const Text('按意思找'),
        ),
        if (!configured)
          Padding(
            padding: EdgeInsets.only(top: theme.space.xs),
            child: Text('配置语义索引后可以按意思找', style: theme.text.bodySmall),
          ),
        if (status != null)
          Padding(
            padding: EdgeInsets.only(top: theme.space.xs),
            // 请求失败才用 InlineNotice；“正在按意思找”与“索引为空”仍是状态行。
            child: _semanticFailed
                ? InlineNotice(message: status, onRetry: _searchByMeaning)
                : Text(status, style: theme.text.bodySmall),
          ),
      ],
    );
  }

  Widget _resultsArea(ZhixinTheme theme) {
    return SearchResultsView<SearchEntry>(
      state: _searchState,
      preview: widget.preview,
      controller: _scroll,
      notice: _notice,
      onRetry: _retrySearch,
      // “按意思找”还在进行时本地可能暂时为空，空态等这一步结束再判断。
      holdEmpty: _semanticLoading,
      entry: _entry(),
      empty: (context) {
        final scoped = _scope.kind != EvidenceScopeKind.all;
        final hasQuery = _appliedQuery.isNotEmpty;
        return SearchEmptyState(
          message: hasQuery
              ? '${widget.range.label}里没有找到‘$_appliedQuery’'
              : '${widget.range.label}里没有找到符合条件的内容',
          description: scoped
              ? '当前只在$_scopeLabel里查找；可以清除筛选，回到本机全部记录再试。'
              : (hasQuery ? '可以换一段原句，或换几个关键词再试。' : null),
          action: scoped
              ? forui.FButton(
                  variant: forui.FButtonVariant.outline,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: _resetScope,
                  child: const Text('清除筛选'),
                )
              : (hasQuery
                    ? forui.FButton(
                        variant: forui.FButtonVariant.outline,
                        size: forui.FButtonSizeVariant.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPress: _clearSearch,
                        child: const Text('清除查询'),
                      )
                    : null),
        );
      },
      itemBuilder: (context, entry, index) => switch (widget.range) {
        SearchRange.materials => _materialTile(context, entry),
        SearchRange.discussions => _discussionTile(context, entry),
        _ => _questionTile(context, entry),
      },
      trailing: _semanticHits.isEmpty
          ? null
          : Padding(
              padding: EdgeInsets.only(top: theme.space.xs),
              child: Center(
                child: Text(
                  '按意思查找最多读取前 ${SearchService.fusionWindow} 条本地候选。',
                  style: theme.text.bodySmall,
                ),
              ),
            ),
    );
  }

  /// 命中词的主色加粗提示，用来标出只由语义找到的那条。
  Widget _semanticTag(ZhixinTheme theme) => Text(
    '按意思',
    style: theme.text.bodySmall.copyWith(
      color: theme.colors.primary,
      fontWeight: FontWeight.w600,
    ),
  );

  String _dayText(DateTime time) =>
      searchDayText(time, now: AppScope.of(context).timePolicy.now);

  Question? _questionById(String id) {
    for (final question in _questions) {
      if (question.id == id) return question;
    }
    return null;
  }

  /// 一条材料命中：标题与页码、两行摘录，点按定位材料页。
  ///
  /// 摘录里命中的词用主色加粗，不加底色；整行仍支持长按菜单与右滑打开。
  Widget _materialTile(BuildContext context, SearchEntry entry) {
    final theme = context.zhixin;
    final hit = entry.hits
        .where((hit) => hit.kind == EvidenceKind.materialPage)
        .firstOrNull;
    if (hit == null) return const SizedBox.shrink();
    final title = (hit.materialTitle?.trim().isNotEmpty ?? false)
        ? hit.materialTitle!.trim()
        : hit.title;
    final pageNo = hit.location.pageNo;
    final titleText = pageNo == null ? title : '$title · 第 $pageNo 页';
    final snippet = hit.snippet.trim().isNotEmpty ? hit.snippet : hit.text;
    void open() => _openMaterial(hit);
    return ZhixinInteractiveRow(
      rowKey: ValueKey('records-search-row-${entry.key}'),
      previewTitle: titleText,
      previewSubtitle: snippet,
      clipRadius: BorderRadius.zero,
      leadingSwipe: ZhixinSwipeAction(
        label: '打开材料',
        icon: FLucideIcons.bookOpen,
        onTriggered: open,
      ),
      contextActions: [
        ZhixinContextAction(
          label: '打开材料',
          icon: FLucideIcons.bookOpen,
          onSelected: open,
        ),
        ZhixinContextAction(
          label: '加入本次回答',
          icon: FLucideIcons.listPlus,
          onSelected: () => _bring(hit),
        ),
      ],
      child: SearchResultRow(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (entry.semanticOnly)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: _semanticTag(theme),
              ),
            SearchHighlightText(titleText, query: _appliedQuery, maxLines: 2),
          ],
        ),
        subtitle: SearchHighlightText(
          snippet,
          query: _appliedQuery,
          maxLines: 2,
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
            height: 1.5,
          ),
        ),
        trailing: pageNo == null
            ? null
            : Text(
                'p.$pageNo',
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
        onTap: open,
      ),
    );
  }

  /// 一条讨论命中：标题、日期与关联题数、最后消息摘要，点按进入讨论。
  Widget _discussionTile(BuildContext context, SearchEntry entry) {
    final theme = context.zhixin;
    final message = entry.hits
        .where((hit) => hit.kind == EvidenceKind.message)
        .firstOrNull;
    final conversationId = _conversationIdOf(entry);
    final record = conversationId == null
        ? null
        : _conversations[conversationId];
    final title = record?.displayTitle ?? message?.title ?? '一次讨论';
    final at = record?.lastMessageAt ?? record?.updatedAt ?? message?.createdAt;
    final lastMessage = (record?.preview?.trim().isNotEmpty ?? false)
        ? record!.preview!.trim()
        : (message?.snippet ?? '');
    final meta = [
      if (at != null) _dayText(at),
      if (record != null) '${record.questionCount} 道题',
    ].join(' · ');
    void open() {
      if (conversationId != null) {
        widget.onOpenDiscussion(conversationId);
      }
    }

    return ZhixinInteractiveRow(
      rowKey: ValueKey('records-search-row-${entry.key}'),
      previewTitle: title,
      previewSubtitle: meta,
      clipRadius: BorderRadius.zero,
      leadingSwipe: conversationId == null
          ? null
          : ZhixinSwipeAction(
              label: '打开讨论',
              icon: FLucideIcons.messageCircle,
              onTriggered: open,
            ),
      trailingSwipe: conversationId == null
          ? null
          : ZhixinSwipeAction(
              label: '清空',
              icon: FLucideIcons.trash2,
              destructive: true,
              onTriggered: () => _clearEntry(entry),
            ),
      contextActions: [
        if (conversationId != null)
          ZhixinContextAction(
            label: '打开讨论',
            icon: FLucideIcons.messageCircle,
            onSelected: open,
          ),
        if (conversationId != null)
          ZhixinContextAction(
            label: '改归属',
            icon: FLucideIcons.folderInput,
            onSelected: () => _changeGoal(entry),
          ),
        if (conversationId != null)
          ZhixinContextAction(
            label: '清空记录',
            icon: FLucideIcons.trash2,
            destructive: true,
            onSelected: () => _clearEntry(entry),
          ),
        if (entry.hits.isNotEmpty)
          ZhixinContextAction(
            label: '加入本次回答',
            icon: FLucideIcons.listPlus,
            onSelected: () => _bring(entry.hits.first),
          ),
      ],
      child: SearchResultRow(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (entry.semanticOnly)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: _semanticTag(theme),
              ),
            SearchHighlightText(title, query: _appliedQuery, maxLines: 2),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (meta.isNotEmpty)
              Text(
                meta,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            if (lastMessage.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SearchHighlightText(
                  lastMessage,
                  query: _appliedQuery,
                  maxLines: 2,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
              ),
          ],
        ),
        trailing: Text(
          '讨论',
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        onTap: conversationId == null ? null : open,
      ),
    );
  }

  /// 一条题目命中：题干、目标与下次复习日期，右侧掌握度四格与文字。
  ///
  /// 点按进入题目页；长按与左右滑保留继续作答、复查、改归属与清空等现有动作。
  Widget _questionTile(BuildContext context, SearchEntry entry) {
    final theme = context.zhixin;
    final questionHit = entry.hits
        .where((hit) => hit.kind == EvidenceKind.question)
        .firstOrNull;
    final questionId = _questionIdOf(entry);
    final meta = questionId == null ? null : _questionById(questionId);
    // 命中里的题干就是这次匹配到的那一行；题目元数据只补掌握度与日期，
    // 题干缺失（例如只由作答命中这道题）时才用库里的展示题干。
    final title = (questionHit?.title.trim().isNotEmpty ?? false)
        ? questionHit!.title.trim()
        : ((meta?.displayStem.trim().isNotEmpty ?? false)
              ? meta!.displayStem.trim()
              : '未命名题目');
    final goal = meta == null ? null : goalNameOf(_goals, meta.goalId);
    final due = meta?.nextReviewAt;
    final subline = [
      if (goal != null && goal.isNotEmpty) goal,
      if (due != null) '下次复习 ${_dayText(due)}',
    ].join(' · ');
    final answers = entry.hits
        .where((hit) => hit.kind == EvidenceKind.answer)
        .toList(growable: false);
    final conversationId = _conversationIdOf(entry);
    final open = questionId == null
        ? null
        : () => widget.onOpenLearning(questionId);
    final mastery = meta?.mastery;
    final trailing = mastery == null
        ? null
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              ZhixinMasteryTicks(mastery: mastery, compact: true),
              const SizedBox(height: 4),
              Text(
                mastery == QuestionMastery.unknown ? '未掌握' : mastery.label,
                style: theme.text.bodySmall.copyWith(
                  fontSize: 12,
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ],
          );
    return ZhixinInteractiveRow(
      rowKey: ValueKey('records-search-row-${entry.key}'),
      previewTitle: title,
      previewSubtitle: subline.isEmpty ? null : subline,
      clipRadius: BorderRadius.zero,
      leadingSwipe: open == null
          ? null
          : ZhixinSwipeAction(
              label: '去作答',
              icon: FLucideIcons.notebookPen,
              onTriggered: open,
            ),
      trailingSwipe: conversationId == null
          ? null
          : ZhixinSwipeAction(
              label: '清空',
              icon: FLucideIcons.trash2,
              destructive: true,
              onTriggered: () => _clearEntry(entry),
            ),
      contextActions: [
        if (questionId != null)
          ZhixinContextAction(
            label: '继续作答',
            icon: FLucideIcons.notebookPen,
            onSelected: open!,
          ),
        if (questionId != null &&
            answers.isNotEmpty &&
            widget.onOpenLearningRedo != null)
          ZhixinContextAction(
            label: '复查（先不看上次）',
            icon: FLucideIcons.rotateCcw,
            onSelected: () => _openRedo(entry),
          ),
        if (conversationId != null)
          ZhixinContextAction(
            label: '打开讨论',
            icon: FLucideIcons.messageCircle,
            onSelected: () => widget.onOpenDiscussion(conversationId),
          ),
        if (conversationId != null)
          ZhixinContextAction(
            label: '改归属',
            icon: FLucideIcons.folderInput,
            onSelected: () => _changeGoal(entry),
          ),
        if (conversationId != null)
          ZhixinContextAction(
            label: '清空记录',
            icon: FLucideIcons.trash2,
            destructive: true,
            onSelected: () => _clearEntry(entry),
          ),
        if (entry.hits.isNotEmpty)
          ZhixinContextAction(
            label: '加入本次回答',
            icon: FLucideIcons.listPlus,
            onSelected: () => _bring(entry.hits.first),
          ),
      ],
      child: SearchResultRow(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (entry.semanticOnly)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: _semanticTag(theme),
              ),
            SearchHighlightText(title, query: _appliedQuery, maxLines: 2),
            if (subline.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  subline,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
        trailing: trailing,
        onTap: open,
      ),
    );
  }

  /// 这条记录在查找结果里用哪一行文字作标题。
  String _entryTitle(SearchEntry entry) {
    final question = entry.hits
        .where((hit) => hit.kind == EvidenceKind.question)
        .firstOrNull;
    final message = entry.hits
        .where((hit) => hit.kind == EvidenceKind.message)
        .firstOrNull;
    final answers = entry.hits
        .where((hit) => hit.kind == EvidenceKind.answer)
        .toList(growable: false);
    return question?.title ??
        message?.title ??
        answers.firstOrNull?.title ??
        '一次讨论';
  }

  static String? _conversationIdOf(SearchEntry entry) => entry.hits
      .map((hit) => hit.location.conversationId)
      .whereType<String>()
      .firstOrNull;

  static String? _questionIdOf(SearchEntry entry) => entry.hits
      .map((hit) => hit.location.questionId)
      .whereType<String>()
      .firstOrNull;

  /// 改归属：先读这条记录当前的归属，再复用记录页的目标选择器。
  Future<void> _changeGoal(SearchEntry entry) async {
    final conversationId = _conversationIdOf(entry);
    if (conversationId == null) return;
    await RecordActions(
      context: context,
      goals: _goals,
      onChanged: () => unawaited(_refreshResults()),
    ).changeGoal(conversationId);
  }

  /// 清空一条记录；消息与作答一起删除，成功后按当前条件重查一次。
  Future<void> _clearEntry(SearchEntry entry) async {
    final conversationId = _conversationIdOf(entry);
    if (conversationId == null) return;
    await RecordActions(
      context: context,
      goals: _goals,
      onChanged: () => unawaited(_refreshResults()),
    ).clear(conversationId: conversationId, title: _entryTitle(entry));
  }

  /// 写入之后按屏幕上这份结果的条件重查第一页。
  Future<void> _refreshResults() async {
    if (!mounted) return;
    final query = _appliedQuery.trim();
    if (query.isEmpty) return;
    await _search(query);
  }
}
