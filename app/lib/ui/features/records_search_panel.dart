import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material;

import '../../application/context_service.dart' show maxContextEvidenceHits;
import '../../domain/models/source_excerpt.dart';
import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/learning_service.dart';
import '../../application/paged_result.dart';
import '../../application/search_service.dart';
import '../../application/search_index_service.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/evidence.dart';
import '../../domain/models/material.dart';
import '../../domain/models/question.dart';
import '../../domain/models/search.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/query_shape.dart';
import '../../domain/rules/question_search.dart';
import '../../domain/rules/search_terms.dart';
import '../../domain/rules/time_format.dart';
import '../shared/failure_feedback.dart';
import '../shared/goal_picker.dart';
import 'materials_list.dart' show changeMaterialGoal;
import 'navigation.dart';
import 'plan_rows.dart' show libraryTags, planMetaStyle;
import 'question_source_sheet.dart';
import 'record_actions.dart';
import 'records_search_filter_sheet.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_panel_shell.dart';
import '../shared/search_result_widgets.dart';
import '../shared/search_state.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_ticks.dart';
import '../design/zhixin_toast.dart';
import 'selected_sources.dart';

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
    this.onOpenMessage,
    this.onOpenFreshAttempt,
    this.search,
    this.scope,
    this.initialGoal,
    this.onScopeLabelChanged,
  });

  /// 当前范围：题目、材料或讨论；“全部”里每组各用一个面板做预览。
  final SearchRange range;

  final Future<void> Function(String questionId) onOpenLearning;
  final Future<void> Function(String conversationId) onOpenDiscussion;
  final Future<void> Function(
    String conversationId,
    String messageId,
    String? query,
  )?
  onOpenMessage;

  /// 已提交且没有草稿时开始一次新作答，未提供回调时不显示重做。
  final Future<void> Function(String questionId)? onOpenFreshAttempt;

  /// 查找读法；为空时走应用根里的检索服务，测试可以换一份。
  final RecordsSearchRunner? search;

  /// 记录类三个范围共用的查找范围；为空时只在本面板内保持（单独挂载时）。
  ///
  /// 上提到 [SearchPage] 之后，切到“全部”或别的范围再回来，筛选条件仍在，
  /// 并作用于“全部”里的题目、材料与讨论三组。
  final ValueNotifier<EvidenceScope>? scope;

  /// 读取筛选选项前就能显示学习库已选标签的名称。
  final Tag? initialGoal;

  /// 把已选标签或材料的名称交给“全部”页，避免为显示筛选条件再读一遍列表。
  final ValueChanged<String>? onScopeLabelChanged;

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

  /// 最近一次失败时的说明；第一页失败显示在结果区，翻页失败留在列表末尾。
  String? _notice;

  // 相同关键词也可能先后提交多次，只有当前取页任务可以更新提示和补读行信息。
  Future<PagedResult<SearchEntry>>? _pendingPage;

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

  late List<Tag> _goals = [?widget.initialGoal];
  List<Material> _materials = const [];

  /// 题目行要带掌握度与下次复习日期，只读一次题目与标签，再按编号取用。
  List<Question> _questions = const [];
  final Set<String> _redoIds = {};

  /// 讨论标题与关联题数按本页编号补读，摘录始终取自命中的那条消息。
  final Map<String, ConversationRecord> _conversations = {};

  bool _scopeOptionsRequested = false;

  /// 语义检索入口只对打开开发者模式的设备显示；普通用户只看到原文与关键词查找。
  bool _developerMode = false;

  @override
  void initState() {
    super.initState();
    _searchState.addListener(_onSearchStateChanged);
    _scopeFilter.addListener(_onScopeChanged);
    if (widget.preview != null) return;
    // 输入框在页面推入的过渡结束后再取焦点。过渡期间用户先点了筛选胶囊，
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
    // 条件变化时立即失效，防抖期间也不接收旧任务的回写。
    _pendingPage = null;
    if (_searchState.items.isEmpty) {
      _redoIds.clear();
      _conversations.clear();
    }
    _publishPreview();
    setState(() {});
  }

  /// 共享的查找范围变了：换条件重取第一页；没有关键词时只更新筛选入口与说明。
  void _onScopeChanged() {
    if (!mounted) return;
    _searchState.clear();
    final query = _query.text.trim();
    if (query.isNotEmpty) unawaited(_search(query));
  }

  void _publishPreview() => publishSearchPreview(widget.preview, _searchState);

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

  /// 读筛选面板要列的标签、材料，以及题目行要用的题目与标签名称。
  ///
  /// 预览里只读题目范围与讨论需要的部分，选项读不到时仍可查找，不阻塞本次查找。
  Future<void> _loadOptions() async {
    try {
      final scope = AppScope.of(context);
      final full = widget.preview == null;
      final needsQuestions = full || widget.range == SearchRange.questions;
      final (goals, materials, questions) = await (
        // 结果行与筛选范围要能认出已暂停或已结束标签的名称；不能把仍持有
        // 题目的标签误写成“标签已删除”。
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
    _semanticTextFailure = IndexFailure.none;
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
      query: (widget.range, _scope, query),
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
      query: (widget.range, _scope, query),
      active: true,
      fetch: (offset) => _fetchPage(query, offset),
    );
  }

  Future<void> _loadMoreResults() async {
    _notice = null;
    await _searchState.loadMore();
  }

  /// 首读失败后按当前关键词与筛选范围立即重查。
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
    final pending = _pendingPage = _fetchEntries(query, offset);
    try {
      final page = await pending;
      if (mounted &&
          identical(_pendingPage, pending) &&
          page.items.isNotEmpty) {
        if (widget.range == SearchRange.questions) {
          unawaited(_ensureQuestionMeta(page.items));
          if (widget.onOpenFreshAttempt != null) {
            unawaited(_loadRedoIds(page.items));
          }
        } else if (widget.range == SearchRange.discussions) {
          unawaited(_ensureConversationMeta(page.items));
        }
      }
      return page;
    } catch (error, stack) {
      if (mounted && identical(_pendingPage, pending)) {
        _notice = describeSearchFailure(
          context,
          error,
          stack,
          action: action ?? '查找记录',
          kind: kind ?? 'search',
          next: next ?? retryNext,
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

  /// 关键词可能只命中题干。按本页题号批量核对作答与草稿，不逐行查询。
  Future<void> _loadRedoIds(List<SearchEntry> entries) async {
    final ids = entries.map(_questionIdOf).whereType<String>().toSet();
    if (ids.isEmpty) return;
    try {
      final attempts = AppScope.of(context).chat.learning.attempts;
      final (submitted, open) = await (
        attempts.latestSubmittedByQuestion(ids),
        attempts.openByQuestion(ids),
      ).wait;
      // 分页结果发布后 pending 已清空，依据当前列表是否仍含这一页判断。
      if (!mounted || !_searchState.items.contains(entries.first)) return;
      setState(() {
        _redoIds.removeAll(ids);
        _redoIds.addAll(submitted.keys.where((id) => !open.containsKey(id)));
      });
    } catch (_) {
      // 读取失败时仍可正常打开题目。
    }
  }

  /// 题目行要的掌握度、下次复习日期与标签归属：缺哪道题就补读一次题目列表。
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

  /// 当前结果页只读一次讨论概况，略过已被下一次查询替换的结果。
  Future<void> _ensureConversationMeta(List<SearchEntry> entries) async {
    final ids = entries.map(_conversationIdOf).whereType<String>().toSet();
    if (ids.isEmpty) return;
    try {
      final records = await AppScope.of(context).chat.discussion.conversations
          .summariesByIds(ids);
      if (!mounted || !_searchState.items.contains(entries.first)) return;
      setState(() {
        for (final record in records) {
          _conversations[record.id] = record;
        }
      });
    } catch (_) {
      // 没有题数仍可按命中的原消息定位。
    }
  }

  /// 先取语义命中，再以同一份命中重查第一页；本地结果在等待期间保持不动。
  ///
  /// 语义检索失败时保留当前结果和翻页条件。索引退回的少量关键词候选
  /// 不能替换本地已经排好的原话，也不为恢复这些原话再发一次查询。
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
    final keepResults = !result.usable || result.keywordOnly;
    setState(() {
      _semanticLoading = false;
      _semanticFailed = !result.usable;
      if (!keepResults) _semanticHits = result.hits;
      _semanticEmptyIndex =
          result.entries == 0 && result.textFailure == IndexFailure.none;
      _semanticKeywordOnly = result.keywordOnly;
      _semanticVectorFailure = result.vectorFailure;
      _semanticTextFailure = result.textFailure;
      _semanticAttempted = true;
    });
    if (!keepResults && result.hits.isNotEmpty) await _reloadFused(query);
  }

  /// 用已经取回的语义命中重查第一页，整表按融合顺序刷新。
  Future<void> _reloadFused(String query) async {
    _appliedQuery = query;
    _notice = null;
    await _searchState.refresh(
      query: (widget.range, _scope, query),
      active: true,
      fetch: (offset) => _fetchPage(
        query,
        offset,
        action: '合并语义结果',
        kind: 'search_fusion',
        next: '可重试“按意思找”',
      ),
    );
  }

  /// 把这一条来源加入下一次回答；只保存在应用根上，不写进记录。
  void _bring(EvidenceHit hit, {QuestionMatch? match}) {
    final sources = AppScope.of(context).broughtSources;
    final anchor = SourceExcerpt.capture(
      hit,
      field: match?.field,
      excerpt: match?.excerpt,
    );
    if (anchor == null) {
      showToast(context, '无法核对这段原文，请重新查找。');
      return;
    }
    final replacing = sources.identities.contains(hit.identity);
    if (!sources.add(hit.identity, excerpt: anchor)) {
      showToast(context, '一次最多带入 $maxContextEvidenceHits 条来源，已保留之前的选择。');
    } else if (replacing) {
      showToast(context, '同一条来源只带入这次选中的原文。');
    }
  }

  /// 返回时只核对刚才打开的原文。内容未变时保留分页、滚动位置和语义结果。
  Future<void> _checkOpenedEntry(SearchEntry entry) async {
    if (!mounted || !_searchState.items.contains(entry)) return;
    final scope = AppScope.of(context);
    try {
      final title = entry.titleMatch;
      if (title != null) {
        final records = await scope.chat.discussion.conversations
            .summariesByIds([title.id]);
        final record = records.firstOrNull;
        if (record != null &&
            record.messageCount > 0 &&
            record.title == title.title &&
            record.updatedAt == title.updatedAt) {
          return;
        }
      } else {
        final search = scope.library.search;
        final other = entry.otherSpeaker;
        if (await search.isCurrent(entry.hits.first, scope: _scope) &&
            (other == null || await search.isCurrent(other, scope: _scope))) {
          return;
        }
      }
    } catch (_) {
      // 单条核对失败时沿用查找页的重读和错误提示。
    }
    if (mounted && _searchState.items.contains(entry)) await _refreshResults();
  }

  /// 复查（先不看上次）：先读这条记录有没有未提交草稿。
  ///
  /// 查找只收录已提交的作答，同一道题可能已经有另一份新草稿。
  /// 点按时再核对一次，有草稿就接着作答。
  Future<void> _openFreshAttempt(SearchEntry entry) async {
    final questionId = _questionIdOf(entry);
    final openFreshAttempt = widget.onOpenFreshAttempt;
    if (questionId == null || openFreshAttempt == null) return;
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
          next: retryAgain,
        ),
      );
      return;
    }
    if (!mounted) return;
    if (view.openAttempt != null || !view.hasSubmittedAttempt) {
      await widget.onOpenLearning(questionId);
      return;
    }
    await openFreshAttempt(questionId);
    if (mounted) unawaited(_loadRedoIds([entry]));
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
    if (_semanticLoading) return '正在按意思查找…';
    if (_semanticHits.isNotEmpty && (_semanticFailed || _semanticKeywordOnly)) {
      return '这次语义查找未完成，保留上次结果';
    }
    if (_semanticFailed) return '语义查找未完成，当前显示文字匹配结果';
    if (_semanticTextFailure != IndexFailure.none) {
      return '文字匹配未完成，当前仅显示语义结果';
    }
    if (_semanticEmptyIndex) return '暂无语义数据，当前显示文字匹配结果';
    if (_semanticKeywordOnly) {
      if (_semanticVectorFailure != IndexFailure.none) {
        return '本地语义数据读取未完成，当前仅按关键词查找';
      }
      return '语义服务暂不可用，当前仅按关键词查找';
    }
    if (_semanticAttempted && _semanticHits.isEmpty) return '未找到其他相关记录';
    return null;
  }

  /// 打开筛选面板：范围按全部记录、标签与材料三组列，选中一项就生效。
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
    widget.onScopeLabelChanged?.call(_scopeLabel);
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
    final scoped = _scope.kind != EvidenceScopeKind.all;
    final hasQuery = _appliedQuery.isNotEmpty;
    return SearchPanelShell<SearchEntry>(
      range: widget.range,
      searchFieldKey: _searchFieldKey,
      filterButtonKey: const ValueKey('records-search-filter-entry'),
      filterLabel: '标签或材料',
      input: _input,
      hint: _hint,
      scroll: _scroll,
      state: _searchState,
      preview: widget.preview,
      notice: _notice,
      onRetry: _retrySearch,
      onLoadMore: _loadMoreResults,
      onChanged: _onQueryChanged,
      onSubmitted: _search,
      onCleared: () => _search(''),
      filtersActive: scoped,
      filterSummary: _scopeLabel,
      onOpenFilter: _openFilterSheet,
      onClearFilter: _resetScope,
      extraControls: _semanticControls(theme),
      banner: ListenableBuilder(
        listenable: AppScope.of(context).broughtSources,
        builder: (context, _) =>
            _broughtBanner(theme) ?? const SizedBox.shrink(),
      ),
      holdEmpty: _semanticLoading,
      entry: _entry(),
      empty: (context) {
        return SearchEmptyState(
          message: hasQuery
              ? '${widget.range.label}里没有找到‘$_appliedQuery’'
              : '${widget.range.label}里没有找到符合条件的内容',
          description: scoped
              ? '当前范围：$_scopeLabel。'
              : (hasQuery ? '可换用原句或更短的关键词。' : null),
          action: scoped
              ? forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: _resetScope,
                  child: const Text('清除筛选'),
                )
              : (hasQuery
                    ? forui.FButton(
                        variant: forui.FButtonVariant.secondary,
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
          Expanded(
            child: SelectedSourcesLabel(
              '已加入 ${AppScope.of(context).broughtSources.length} 条来源（仅下次回答有效）',
              onReview: () => reviewSelectedSources(context),
            ),
          ),
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: () {
              AppScope.of(context).broughtSources.clear();
            },
            child: const Text('清除'),
          ),
        ],
      ),
    );
  }

  /// “按意思找”控制区；没有打开开发者模式时不占位置。
  Widget? _semanticControls(ZhixinTheme theme) {
    if (!_developerMode) return null;
    final index = AppScope.of(context).library.searchIndex;
    final configured = index.configured;
    final status = _semanticStatus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        forui.FButton(
          variant: forui.FButtonVariant.secondary,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          onPress: configured && !_semanticLoading ? _searchByMeaning : null,
          prefix: const Icon(FLucideIcons.brain),
          child: const Text('按意思找'),
        ),
        if (!configured || index.client?.usesNetwork == true)
          Padding(
            padding: EdgeInsets.only(top: theme.space.xs),
            child: Text(
              configured ? '按意思找会将搜索词发给语义服务，可能消耗积分' : '配置语义服务后可用',
              style: theme.text.bodySmall,
            ),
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
  /// 摘录里命中的词用主色加粗，不加底色；页码只写在标题里。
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
    final shape = shapeQuery(_appliedQuery);
    final query = hit.literal ? shape.text : shape.libraryKeywords;
    final inBody = literalMatchIndex(hit.text, shape.text) >= 0;
    final file = hit.sourceRef;
    final hasExcerpt =
        file == null &&
        (!hit.literal || inBody) &&
        hit.snippet.trim().isNotEmpty;
    final snippet = file != null
        ? '按文件名找到 · $file'
        : hit.literal && !inBody
        ? (literalMatchIndex(title, query) >= 0 ? '按标题找到' : '按页标签找到')
        : hit.snippet.trim().isNotEmpty
        ? hit.snippet
        : hit.text;
    final materialId = hit.location.materialId;
    Future<void> open() async {
      if (materialId == null) return;
      await openMaterial(
        context,
        materialId,
        pageNo: pageNo,
        searchText: inBody
            ? shape.text
            : hasExcerpt
            ? materialSearchPhrase(
                hit.text,
                hit.snippet,
                searchTerms(query, maxTerms: 16),
              )
            : null,
      );
      await _checkOpenedEntry(entry);
    }

    void editTags() => _editTags(materialId: materialId);
    return ZhixinInteractiveRow(
      rowKey: ValueKey('records-search-row-${entry.key}'),
      previewTitle: titleText,
      previewSubtitle: snippet,
      clipRadius: BorderRadius.zero,
      trailingSwipe: materialId == null ? null : _tagSwipe(theme, editTags),
      contextActions: [
        ZhixinContextAction(
          label: '打开材料',
          icon: FLucideIcons.bookOpen,
          onSelected: open,
        ),
        if (materialId != null) _tagAction(editTags),
        if (hasExcerpt)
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
            SearchHighlightText(
              titleText,
              query: query,
              literal: hit.literal,
              maxLines: 2,
            ),
          ],
        ),
        subtitle: SearchHighlightText(
          snippet,
          query: query,
          literal: hit.literal,
          maxLines: 2,
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
            height: 1.5,
          ),
        ),
        trailing: ZhixinRowMenuButton(label: '材料更多操作，$titleText'),
        onTap: open,
      ),
    );
  }

  /// 讨论显示原话的说话人和时间，点按后在完整讨论中定位这条消息。
  Widget _discussionTile(BuildContext context, SearchEntry entry) {
    final theme = context.zhixin;
    final message = entry.hits
        .where((hit) => hit.kind == EvidenceKind.message)
        .firstOrNull;
    final conversationId = _conversationIdOf(entry);
    final record = conversationId == null
        ? null
        : _conversations[conversationId];
    final title = _entryTitle(entry);
    final other = entry.otherSpeaker;
    final now = AppScope.of(context).timePolicy.now;
    final excerpt = message?.snippet.trim() ?? '';
    final discussionTitle = (record?.title ?? message?.conversationTitle ?? '')
        .trim();
    final shape = shapeQuery(_appliedQuery);
    final query = shape.text;
    late final keywords = shape.libraryKeywords;
    final headline = entry.titleMatch != null
        ? searchSnippet(
            entry.titleMatch!.title,
            [query],
            limit: 40,
            literal: true,
          )
        : excerpt.isEmpty
        ? title
        : excerpt;
    final showTitle =
        message != null &&
        discussionTitle.isNotEmpty &&
        !headline.contains(discussionTitle);
    String byline(EvidenceHit? hit) {
      final at = hit?.createdAt ?? entry.titleMatch?.updatedAt;
      final role = hit?.messageRole;
      return [
        if (entry.titleMatch != null) '按标题找到',
        if (role != null && role != MessageRole.unknown) role.label,
        if (at != null) sourceTime(at, now: now),
        if (identical(hit, message) &&
            record != null &&
            record.questionCount > 0)
          '${record.questionCount} 道题',
      ].join(' · ');
    }

    final meta = byline(message);
    Future<void> open([EvidenceHit? selected]) async {
      if (conversationId == null) return;
      final target = selected ?? message;
      final messageId = target?.location.messageId;
      final openMessage = widget.onOpenMessage;
      if (target != null && messageId != null && openMessage != null) {
        // 只从逐字命中的原文展开翻阅。另一人的关键词摘录直接定位到所点消息。
        final multiple =
            target.literal &&
            entry.hits.any(
              (hit) =>
                  hit.literal &&
                  hit.kind == EvidenceKind.message &&
                  hit.location.messageId != messageId,
            );
        await openMessage(conversationId, messageId, multiple ? query : null);
      } else {
        await widget.onOpenDiscussion(conversationId);
      }
      await _checkOpenedEntry(entry);
    }

    Widget result(
      EvidenceHit? hit,
      String excerptText,
      String origin, {
      bool first = false,
      bool last = false,
    }) => SearchResultRow(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (entry.semanticOnly)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: _semanticTag(theme),
            ),
          if (origin.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                origin,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
          SearchHighlightText(
            excerptText,
            query: (hit?.literal ?? entry.hasLiteral) ? query : keywords,
            literal: hit?.literal ?? entry.hasLiteral,
            maxLines: 3,
          ),
        ],
      ),
      subtitle: last && showTitle
          ? SearchHighlightText(
              discussionTitle,
              query: entry.hasLiteral ? query : keywords,
              literal: entry.hasLiteral,
              maxLines: 1,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            )
          : null,
      trailing: first ? ZhixinRowMenuButton(label: '讨论更多操作，$title') : null,
      onTap: conversationId == null ? null : () => open(hit),
    );

    return ZhixinInteractiveRow(
      rowKey: ValueKey('records-search-row-${entry.key}'),
      previewTitle: headline,
      previewSubtitle: [
        if (meta.isNotEmpty) meta,
        if (showTitle) discussionTitle,
      ].join('\n'),
      clipRadius: BorderRadius.zero,
      trailingSwipe: conversationId == null
          ? null
          : _tagSwipe(theme, () => _changeGoal(entry)),
      contextActions: [
        if (conversationId != null)
          ZhixinContextAction(
            label: '打开讨论',
            icon: FLucideIcons.messageCircle,
            onSelected: open,
          ),
        if (conversationId != null) _tagAction(() => _changeGoal(entry)),
        for (final hit in [?message, ?other])
          ZhixinContextAction(
            label: other == null
                ? '加入本次回答'
                : hit.messageRole == MessageRole.user
                ? '带入我的原话'
                : '带入搭子的回答',
            icon: FLucideIcons.listPlus,
            onSelected: () => _bring(hit),
          ),
        if (conversationId != null)
          ZhixinContextAction(
            label: '清空记录',
            icon: FLucideIcons.trash2,
            destructive: true,
            onSelected: () => _clearEntry(entry),
          ),
      ],
      child: other == null
          ? result(message, headline, meta, first: true, last: true)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                result(message, headline, meta, first: true),
                result(other, other.snippet.trim(), byline(other), last: true),
              ],
            ),
    );
  }

  /// 点按和返回时都核对这一题。范围、库或查询已经改变时不再使用旧结果。
  Future<bool> _questionStillCurrent(SearchEntry entry) async {
    if (!mounted || !_searchState.items.contains(entry)) return false;
    final scope = AppScope.of(context);
    final version = scope.dataVersion.value;
    try {
      if (await scope.library.search.questionSourcesCurrent(
        entry,
        scope: _scope,
      )) {
        return mounted &&
            scope.dataVersion.value == version &&
            _searchState.items.contains(entry);
      }
    } catch (_) {
      // 批量核对失败后沿用查找页的错误与重试。
    }
    if (mounted &&
        scope.dataVersion.value == version &&
        _searchState.items.contains(entry)) {
      await _refreshResults();
    }
    return false;
  }

  /// 每题一行，直接给出匹配处的原句与出处，原题仍可从作答或解法进入。
  Widget _questionTile(BuildContext context, SearchEntry entry) {
    final theme = context.zhixin;
    final shape = shapeQuery(_appliedQuery);
    final matches = questionMatches(entry.hits, _appliedQuery);
    final primary = matches.firstOrNull;
    final query = (primary?.literal ?? entry.hasLiteral)
        ? shape.text
        : shape.libraryKeywords;
    final label = [
      if (primary != null) primary.label(AppScope.of(context).timePolicy.now),
      if (matches.length > 1) '共 ${matches.length} 处',
    ].join(' · ');
    final questionHit = entry.hits
        .where((hit) => hit.kind == EvidenceKind.question)
        .firstOrNull;
    final questionId = _questionIdOf(entry);
    final meta = questionId == null ? null : _questionById(questionId);
    // 只有作答命中时，仍补上原题标题，便于分清不同题目的相似回答。
    final title = (questionHit?.title.trim().isNotEmpty ?? false)
        ? questionHit!.title.trim()
        : ((meta?.displayTitle.trim().isNotEmpty ?? false)
              ? meta!.displayTitle.trim()
              : '未命名题目');
    final tags = meta == null ? '' : libraryTags(meta.tagNames);
    final headline = primary?.excerpt ?? title;
    final showTitle =
        primary != null &&
        primary.field != QuestionField.title &&
        !headline.contains(title) &&
        !(primary.field == QuestionField.stem &&
            title == primary.hit.questionFields[QuestionField.stem]?.trim());
    final due = meta?.nextReviewAt;
    final subline = [
      if (tags.isNotEmpty) tags,
      if (due != null) '下次复习 ${_dayText(due)}',
    ].join(' · ');
    final canRedo =
        widget.onOpenFreshAttempt != null && _redoIds.contains(questionId);
    void editTags() => _editTags(questionId: questionId);
    final conversationId = _conversationIdOf(entry);
    final open = questionId == null
        ? null
        : () async {
            await widget.onOpenLearning(questionId);
            if (mounted && widget.onOpenFreshAttempt != null) {
              unawaited(_loadRedoIds([entry]));
            }
          };
    Future<void> review() async {
      if (questionId == null ||
          !await _questionStillCurrent(entry) ||
          !context.mounted) {
        return;
      }
      final goToQuestion = await reviewQuestionMatches(
        context,
        questionId,
        matches,
        query,
      );
      if (goToQuestion && mounted && _searchState.items.contains(entry)) {
        await open!();
      }
      await _questionStillCurrent(entry);
    }

    Future<void> bringMatch() async {
      if (questionId == null ||
          !await _questionStillCurrent(entry) ||
          !context.mounted) {
        return;
      }
      final match = await selectQuestionMatch(
        context,
        questionId,
        matches,
        query,
        title: '选择带入的原文',
      );
      if (match != null && mounted) _bring(match.hit, match: match);
    }

    final mastery = meta?.mastery.isRated == true ? meta?.mastery : null;
    final muted = planMetaStyle(theme);

    return ZhixinInteractiveRow(
      rowKey: ValueKey('records-search-row-${entry.key}'),
      previewTitle: title,
      previewSubtitle: primary?.excerpt ?? (subline.isEmpty ? null : subline),
      clipRadius: BorderRadius.zero,
      leadingSwipe: canRedo
          ? ZhixinSwipeAction(
              label: '重做',
              icon: FLucideIcons.rotateCcw,
              onTriggered: () => _openFreshAttempt(entry),
            )
          : null,
      trailingSwipe: questionId == null ? null : _tagSwipe(theme, editTags),
      contextActions: [
        if (questionId != null)
          ZhixinContextAction(
            label: '继续作答',
            icon: FLucideIcons.notebookPen,
            onSelected: open!,
          ),
        if (canRedo)
          ZhixinContextAction(
            label: '重做',
            icon: FLucideIcons.rotateCcw,
            onSelected: () => _openFreshAttempt(entry),
          ),
        if (conversationId != null)
          ZhixinContextAction(
            label: '打开讨论',
            icon: FLucideIcons.messageCircle,
            onSelected: () => widget.onOpenDiscussion(conversationId),
          ),
        if (questionId != null) _tagAction(editTags),
        if (primary != null)
          ZhixinContextAction(
            label: '加入本次回答',
            icon: FLucideIcons.listPlus,
            onSelected: bringMatch,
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
            if (label.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(label, style: muted),
              ),
            SearchHighlightText(
              headline,
              query: query,
              literal: primary?.literal ?? entry.hasLiteral,
              maxLines: 3,
            ),
            if (showTitle)
              Text(
                title,
                style: muted,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
        subtitle: subline.isEmpty && mastery == null
            ? null
            : Wrap(
                spacing: 10,
                runSpacing: 4,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (subline.isNotEmpty) Text(subline, style: muted),
                  if (mastery != null)
                    Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ZhixinMasteryTicks(mastery: mastery, compact: true),
                        Text(mastery.label, style: muted),
                      ],
                    ),
                ],
              ),
        trailing: ZhixinRowMenuButton(label: '题目更多操作，$title'),
        onTap: primary == null ? open : review,
      ),
    );
  }

  /// 清空确认与结果行都用同一个讨论标题。
  String _entryTitle(SearchEntry entry) {
    final record = _conversations[_conversationIdOf(entry)] ?? entry.titleMatch;
    if (record != null) return record.displayTitle;
    final message = entry.hits
        .where((hit) => hit.kind == EvidenceKind.message)
        .firstOrNull;
    final title = message?.title.trim() ?? '';
    return title.isEmpty ? '一次讨论' : title;
  }

  static String? _conversationIdOf(SearchEntry entry) =>
      entry.titleMatch?.id ??
      entry.hits
          .map((hit) => hit.location.conversationId)
          .whereType<String>()
          .firstOrNull;

  static String? _questionIdOf(SearchEntry entry) => entry.hits
      .map((hit) => hit.location.questionId)
      .whereType<String>()
      .firstOrNull;

  ZhixinSwipeAction _tagSwipe(ZhixinTheme theme, VoidCallback edit) =>
      ZhixinSwipeAction(
        label: '改标签',
        icon: FLucideIcons.folderInput,
        backgroundColor: theme.colors.onSurfaceVariant,
        onTriggered: edit,
      );

  ZhixinContextAction _tagAction(VoidCallback edit) => ZhixinContextAction(
    label: '改标签',
    icon: FLucideIcons.folderInput,
    onSelected: edit,
  );

  /// 结果可能来自“全部”的预览，打开选择器时读取当前条目的完整标签。
  Future<void> _editTags({String? questionId, String? materialId}) async {
    final scope = AppScope.of(context);
    void changed() {
      if (!mounted) return;
      unawaited(_loadOptions());
      unawaited(_refreshResults());
    }

    try {
      if (questionId != null) {
        final question = await scope.chat.learning.questions.byId(questionId);
        if (!mounted) return;
        if (question == null || question.deletedAt != null) {
          showToast(context, '这道题已经删除');
          return;
        }
        await RecordActions(
          context: context,
          goals: _goals,
          onChanged: changed,
        ).changeQuestionTags(question);
      } else if (materialId != null) {
        final material = await scope.library.material.byId(materialId);
        if (!mounted) return;
        if (material == null || material.deleted) {
          showToast(context, '这份材料已经删除');
          return;
        }
        await changeMaterialGoal(context, material, onChanged: changed);
      }
    } catch (error, stack) {
      if (!mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '读取标签',
        kind: 'search_entry_tags',
      );
    }
  }

  /// 改讨论标签时读取这条讨论的当前选择。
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
