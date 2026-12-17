import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material;

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/learning_service.dart';
import '../../application/paged_result.dart';
import '../../application/search_service.dart';
import '../../application/search_index_service.dart';
import '../../domain/models/evidence.dart';
import '../../domain/models/search.dart';
import '../../domain/models/study.dart';
import '../../domain/models/material.dart';
import '../shared/failure_feedback.dart';
import '../design/filter_condition_line.dart';
import '../shared/goal_picker.dart';
import 'navigation.dart';
import 'record_actions.dart';
import 'records_search_filter_sheet.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_state.dart';
import '../shared/search_results_view.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_toast.dart';

/// 记录查找的读法：页面默认走应用根里的检索服务，测试可以换一份来控制完成
/// 顺序；与安排查找的入口保持同一种注入方式。
typedef RecordsSearchRunner = Future<PagedResult<SearchEntry>> Function(
  String query, {
  required EvidenceScope scope,
  required int offset,
  required int pageSize,
  required List<EvidenceHit> semanticHits,
});

/// 记录页的本地查找：讨论消息、题目、已提交作答与材料页一起找，点开回到
/// 原记录。
///
/// 查找范围是用户主动选择的，默认本机全部记录；回答时使用的范围由当前讨论
/// 决定，两者不共用。原文与关键词查找不调用网络，断网或没有配置模型时同样
/// 可用；用户按下“按意思找”之后才请求嵌入服务，语义命中与本地结果按名次
/// 融合成同一份记录列表。
///
/// 第一页、翻页、请求序号与空态都由共用的 [SearchState] 负责，页面只给取页函数
/// 与行渲染；条件留在页面上，换条件或换范围时发起一次新的查找。
class RecordsSearchPanel extends StatefulWidget {
  const RecordsSearchPanel({
    super.key,
    this.input,
    this.preview,
    required this.onOpenLearning,
    required this.onOpenDiscussion,
    this.onOpenLearningRedo,
    this.search,
  });

  final Future<void> Function(String questionId) onOpenLearning;
  final Future<void> Function(String conversationId) onOpenDiscussion;

  /// 从一条记录直接进入“先不看上次”的复查；为空时结果行不提供这项动作。
  final Future<void> Function(String questionId)? onOpenLearningRedo;

  /// 查找读法；为空时走应用根里的检索服务，测试可以换一份。
  final RecordsSearchRunner? search;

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

  /// 失败时的调用栈已直接交给 `describeFailure` 写入本机诊断记录。

  /// 这一份结果对应的条件；空态标题与翻页都用它，查询条件留在页面上。
  String _appliedQuery = '';

  EvidenceScope _scope = const EvidenceScope.userAll();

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

  bool _scopeOptionsRequested = false;

  /// 语义检索入口只对打开开发者模式的设备显示；普通用户只看到原文与关键词查找。
  bool _developerMode = false;

  @override
  void initState() {
    super.initState();
    _searchState.addListener(_onSearchStateChanged);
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

  /// 共用状态每次变化（开始读、读完、翻页、失败）都重画一次。
  void _onSearchStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scopeOptionsRequested) return;
    _scopeOptionsRequested = true;
    if (_query.text.trim().isNotEmpty) unawaited(_search(_query.text));
    if (widget.preview != null) return;
    unawaited(_readDeveloperMode());
    _loadScopeOptions();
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
    _semanticToken?.cancel();
    if (widget.input == null) _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadScopeOptions() async {
    try {
      final scope = AppScope.of(context);
      final goals = await scope.study.plan.activeGoals();
      final materials = await scope.library.material.list();
      if (!mounted) return;
      // 结果回来时若还在推入动画里，等动画结束再填，免得滑入途中整页重建。
      await context.afterTransition();
      if (!mounted) return;
      setState(() {
        _goals = goals;
        _materials = materials;
      });
    } catch (_) {
      // 范围选项读取失败时仍可查找全部记录，不阻塞本次查找。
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
      final injected = widget.search;
      if (injected != null) {
        return await injected(
          query,
          scope: _scope,
          offset: offset,
          pageSize: _searchState.pageSize,
          semanticHits: _semanticHits,
        );
      }
      return await AppScope.of(context).library.search.searchPage(
        query,
        scope: _scope,
        offset: offset,
        pageSize: _searchState.pageSize,
        semanticHits: _semanticHits,
      );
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

  /// 打开标题栏的筛选面板：范围按全部记录、目标与材料三组列，选中一项就生效。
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
    setState(() => _scope = scope);
    final query = _query.text.trim();
    if (query.isNotEmpty) unawaited(_search(query));
  }

  /// 两个查找范围是否指向同一组记录；[EvidenceScope] 没有值相等的定义。
  static bool _sameScope(EvidenceScope left, EvidenceScope right) =>
      left.kind == right.kind &&
      left.goalId == right.goalId &&
      left.materialId == right.materialId;

  /// 从“没有命中”的空态回到全部记录再查一次；查询与查看位置保留。
  void _resetScope() {
    setState(() => _scope = const EvidenceScope.userAll());
    final query = _query.text.trim();
    if (query.isNotEmpty) _search(query);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final state = _searchState;
    if (widget.preview != null) return _resultsArea(theme);
    return SearchPageFrame(
      range: SearchRange.records,
      // 每页只有一枚筛选入口，放标题栏右侧：扳开的选项与安排、记忆两页同一种写法。
      actions: [
        ZhixinHeaderAction(
          key: const ValueKey('records-search-filter-entry'),
          icon: FLucideIcons.listFilter,
          tooltip: '筛选记录',
          active: _scope.kind != EvidenceScopeKind.all,
          onPressed: _openFilterSheet,
        ),
      ],
      searchFieldKey: const ValueKey('records-search-field'),
      input: _input,
      hint: '搜索讨论、题目、作答或材料原文',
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
  ///
  /// 查找范围收在标题栏的筛选面板里，条件与记录列表一样写成一行，用户不必
  /// 点开面板才知道这次筛的是哪一组记录。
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
    final state = _searchState;
    // 同一份材料可能有多页命中，标题的 Hero tag 只给第一页，避免同一路由里
    // 出现多个相同 tag。
    final materialHeroes = <String>{};
    final specs = <({EvidenceHit? material, bool hero})>[];
    for (final entry in state.items) {
      final material = entry.hits
          .where((hit) => hit.kind == EvidenceKind.materialPage)
          .firstOrNull;
      final materialId = material?.location.materialId;
      final hero =
          material != null &&
          materialId != null &&
          materialHeroes.add(materialId);
      specs.add((material: material, hero: hero));
    }
    return SearchResultsView<SearchEntry>(
      state: state,
      preview: widget.preview,
      controller: _scroll,
      notice: _notice,
      dividerIndent: LeadingIcon.indentOf(context),
      // “按意思找”还在进行时本地可能暂时为空，空态等这一步结束再判断。
      holdEmpty: _semanticLoading,
      entry: const EmptyCard(
        icon: FLucideIcons.search,
        title: '输入要查找的文字',
        description: '题号、公式、原句和带下划线的名称按原样查找，普通问句会同时按关键词查找。',
      ),
      empty: (context) {
        final scoped = _scope.kind != EvidenceScopeKind.all;
        if (scoped) {
          return EmptyCard.filtered(
            title: '没有找到「$_appliedQuery」',
            description: '当前只在$_scopeLabel里查找；可以清除筛选，回到本机全部记录再试。',
            onClear: _resetScope,
          );
        }
        return EmptyCard(
          icon: FLucideIcons.searchX,
          title: '没有找到「$_appliedQuery」',
          description: '可以换一段原句，或换几个关键词再试。',
          action: forui.FButton(
            variant: forui.FButtonVariant.outline,
            mainAxisSize: MainAxisSize.min,
            onPress: _clearSearch,
            child: const Text('清除查询'),
          ),
        );
      },
      itemBuilder: (context, entry, index) {
        final spec = specs[index];
        return spec.material != null
            ? _materialTile(theme, entry, spec.material!, hero: spec.hero)
            : _recordTile(theme, entry);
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

  /// 一条材料命中的标题。
  ///
  /// 标题带上材料列表用的 Hero tag：从查找结果打开材料时标题能接上；同一份
  /// 材料只给第一页挂 tag。整行与材料列表一样支持长按预览与右滑打开。
  Widget _materialTile(
    ZhixinTheme theme,
    SearchEntry entry,
    EvidenceHit hit, {
    required bool hero,
  }) {
    final tags = <Widget>[
      if (entry.semanticOnly) const StatusTag('按意思', tone: TagTone.accent),
      if (hit.literal) const StatusTag('原样命中', icon: FLucideIcons.type),
    ];
    final materialId = hit.location.materialId;
    final title = Text(hit.title, maxLines: 2, overflow: TextOverflow.ellipsis);
    void open() => _openMaterial(hit);
    return ZhixinInteractiveRow(
      rowKey: ValueKey('records-search-row-${entry.key}'),
      previewTitle: hit.title,
      previewSubtitle: hit.snippet,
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
      child: GroupRow(
        leading: const LeadingIcon(FLucideIcons.bookOpen, tone: TagTone.muted),
        title: hit.title,
        titleWidget: hero && materialId != null
            ? ZhixinHero(
                tag: ZhixinHeroTags.materialTitle(materialId),
                child: title,
              )
            : title,
        subtitleWidget: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (tags.isNotEmpty) ...[
              TagRow(children: tags),
              SizedBox(height: theme.space.xs),
            ],
            Text(hit.snippet, maxLines: 2, overflow: TextOverflow.ellipsis),
          ],
        ),
        suffix: ZhixinIconButton(
          tooltip: '加入本次回答',
          icon: FLucideIcons.listPlus,
          onPressed: () => _bring(hit),
        ),
        onPress: open,
      ),
    );
  }

  /// 一条记录命中的标题与去向。
  ///
  /// 标题带上“继续”入口的 Hero tag，与学习页、讨论页标题栏的 tag 成对；整行
  /// 与记录列表一致：右滑去作答或打开讨论，左滑清空，长按可改归属。
  Widget _recordTile(ZhixinTheme theme, SearchEntry entry) {
    final conversationId = _conversationIdOf(entry);
    final questionId = _questionIdOf(entry);
    final question = entry.hits
        .where((hit) => hit.kind == EvidenceKind.question)
        .firstOrNull;
    final message = entry.hits
        .where((hit) => hit.kind == EvidenceKind.message)
        .firstOrNull;
    final answers = entry.hits
        .where((hit) => hit.kind == EvidenceKind.answer)
        .toList(growable: false);
    final title = _entryTitle(entry);
    final details = <String>[
      if (message != null) '讨论：${message.snippet}',
      for (final answer in answers) '作答：${answer.snippet}',
      if (question?.sourceRef != null) '出处：${question!.sourceRef}',
    ].join('\n');
    final tags = <Widget>[
      if (entry.semanticOnly) const StatusTag('按意思', tone: TagTone.accent),
      if (entry.hasLiteral) const StatusTag('原样命中', icon: FLucideIcons.type),
    ];
    // 整行去向与记录页一致：有题目回学习页，只有讨论内容回讨论页。
    void Function()? open;
    if (question != null && questionId != null) {
      open = () => widget.onOpenLearning(questionId);
    } else if (conversationId != null) {
      open = () => widget.onOpenDiscussion(conversationId);
    }
    final titleText = Text(title, maxLines: 2, overflow: TextOverflow.ellipsis);
    final leading = question == null
        ? FLucideIcons.messageCircle
        : FLucideIcons.notebookPen;
    return ZhixinInteractiveRow(
      rowKey: ValueKey('records-search-row-${entry.key}'),
      previewTitle: title,
      previewSubtitle: details.isEmpty ? null : details,
      clipRadius: BorderRadius.zero,
      leadingSwipe: open == null
          ? null
          : ZhixinSwipeAction(
              label: question != null ? '去作答' : '打开讨论',
              icon: leading,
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
        if (questionId != null && question != null)
          ZhixinContextAction(
            label: '继续作答',
            icon: FLucideIcons.notebookPen,
            onSelected: () => widget.onOpenLearning(questionId),
          ),
        if (questionId != null &&
            question != null &&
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
      ],
      child: GroupRow(
        leading: LeadingIcon(leading, tone: TagTone.muted),
        title: title,
        titleWidget: conversationId == null
            ? titleText
            : ZhixinHero(
                tag: ZhixinHeroTags.continueEntry(conversationId),
                child: titleText,
              ),
        subtitleWidget: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (tags.isNotEmpty) ...[
              TagRow(children: tags),
              SizedBox(height: theme.space.xs),
            ],
            if (details.isNotEmpty)
              Text(details, maxLines: 3, overflow: TextOverflow.ellipsis),
          ],
        ),
        suffix: ZhixinIconButton(
          tooltip: '加入本次回答',
          icon: FLucideIcons.listPlus,
          onPressed: entry.hits.isEmpty ? null : () => _bring(entry.hits.first),
        ),
        onPress: open,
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
