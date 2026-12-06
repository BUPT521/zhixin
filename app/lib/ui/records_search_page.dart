import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material;

import 'theme.dart';

import '../app_scope.dart';
import '../application/paged_result.dart';
import '../application/prefetch_results.dart';
import '../application/prefetch_service.dart';
import '../application/search_service.dart';
import '../application/search_index_service.dart';
import '../domain/models/evidence.dart';
import '../domain/models/search.dart';
import '../domain/models/study.dart';
import '../domain/models/material.dart';
import 'failure_feedback.dart';
import 'navigation.dart';
import 'search_state.dart';
import 'workspace_widgets.dart';
import 'zhixin_header.dart';
import 'zhixin_icon_button.dart';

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
class RecordsSearchPage extends StatefulWidget {
  const RecordsSearchPage({
    super.key,
    required this.onOpenLearning,
    required this.onOpenDiscussion,
    this.search,
  });

  final Future<void> Function(String questionId) onOpenLearning;
  final Future<void> Function(String conversationId) onOpenDiscussion;

  /// 查找读法；为空时走应用根里的检索服务，测试可以换一份。
  final RecordsSearchRunner? search;

  @override
  State<RecordsSearchPage> createState() => _RecordsSearchPageState();
}

class _RecordsSearchPageState extends State<RecordsSearchPage> {
  /// 一次“按意思找”最多取多少条语义候选；融合后仍按页面大小切片。
  static const int _semanticLimit = 40;

  final TextEditingController _query = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scroll = ScrollController();

  /// 查找的共用状态：请求序号、结果、翻页与空态都由它保存。
  late final SearchState<SearchEntry> _searchState = SearchState<SearchEntry>(
    pageSize: kSearchPageSize,
    key: (entry) => entry.key,
  );

  /// 最近一次失败时的说明；第一页失败显示在结果区，翻页失败留在列表上方。
  String? _notice;

  /// 失败时的调用栈，交给 `describeFailure` 写进本机诊断记录。
  StackTrace? _failureStack;

  /// 这一份结果对应的条件；空态标题与翻页都用它，查询条件留在页面上。
  String _appliedQuery = '';

  EvidenceScope _scope = const EvidenceScope.userAll();
  bool _scopeMenuOpen = false;

  /// 本次融合使用的语义命中；查询或范围变化时清空，需要重新按。
  List<EvidenceHit> _semanticHits = const [];
  IndexCancelToken? _semanticToken;
  bool _semanticLoading = false;
  bool _semanticFailed = false;

  /// 这一次只按关键词找到了结果：查询向量没有取到，界面据此说明原因。
  bool _semanticKeywordOnly = false;
  bool _semanticEmptyIndex = false;
  bool _semanticAttempted = false;

  List<LearningGoal> _goals = const [];
  List<Material> _materials = const [];

  bool _scopeOptionsRequested = false;

  @override
  void initState() {
    super.initState();
    _searchState.addListener(_onSearchStateChanged);
    // 输入框在页面推入的过渡结束后再取焦点。过渡期间用户先点了“查找范围”，
    // 菜单已经打开，这时再弹键盘会盖住菜单，所以跳过这一次聚焦。
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearchField());
  }

  /// 共用状态每次变化（开始读、读完、翻页、失败）都重画一次。
  void _onSearchStateChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _focusSearchField() async {
    if (!mounted) return;
    await context.afterTransition();
    if (!mounted || _scopeMenuOpen || _searchFocus.hasFocus) return;
    _searchFocus.requestFocus();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 范围选项要读应用根上的仓库，放在 initState 里会依赖尚未就绪的上下文。
    if (_scopeOptionsRequested) return;
    _scopeOptionsRequested = true;
    _loadScopeOptions();
  }

  @override
  void dispose() {
    _searchState.dispose();
    _semanticToken?.cancel();
    _query.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadScopeOptions() async {
    try {
      final scope = AppScope.of(context);
      // 进入“记录”时已经在后台读过范围选项，直接用这一份。
      final prewarm = scope.prefetch.peek<RecordsSearchOptionsPrewarm>(
        PrefetchKey.recordsSearchOptions,
      );
      final goals = prewarm?.goals ?? await scope.study.plan.activeGoals();
      final materials =
          prewarm?.materials ?? await scope.library.material.list();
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
    _semanticEmptyIndex = false;
    _semanticAttempted = false;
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
    if (!mounted) return;
    _reportFailure(
      '搜索本机记录',
      kind: 'search_read',
      kept: '已经保存的记录没有改动',
      next: '可以再搜一次',
    );
  }

  /// 取一页结果：服务直接返回共用的分页结果。
  ///
  /// 失败时记下调用栈再抛出，页面上的说明由 [describeFailure] 生成。
  Future<PagedResult<SearchEntry>> _fetchPage(String query, int offset) async {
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
      _failureStack = stack;
      rethrow;
    }
  }

  /// 第一页或翻页失败时把原始错误转成一句说明。
  ///
  /// [SearchState] 只保存错误本身，说明与诊断记录仍由页面生成。
  void _reportFailure(
    String action, {
    required String kind,
    required String kept,
    required String next,
  }) {
    if (!mounted) return;
    final error = _searchState.error;
    if (error == null) return;
    setState(
      () => _notice = describeFailure(
        context,
        error,
        _failureStack ?? StackTrace.current,
        action: action,
        kind: kind,
        kept: kept,
        next: next,
      ),
    );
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
      _semanticEmptyIndex = result.entries == 0;
      _semanticKeywordOnly = result.keywordOnly;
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
      fetch: (offset) => _fetchPage(query, offset),
    );
    if (!mounted) return;
    _reportFailure(
      _semanticKeywordOnly ? '合并关键词找到的结果' : '合并按意思找到的结果',
      kind: 'search_fusion',
      kept: '已经显示的记录没有改动',
      next: '可以再按一次“按意思找”',
    );
  }

  /// 接着向后取一页；已经显示的记录在失败时保持不变。
  Future<void> _loadMore() async {
    await _searchState.loadMore();
    if (!mounted || !_searchState.loadMoreFailed) return;
    _reportFailure(
      '继续读取查找结果',
      kind: 'search_page',
      kept: '已经显示的记录没有改动',
      next: '可以再点一次“加载更多结果”',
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

  String get _scopeLabel {
    return switch (_scope.kind) {
      EvidenceScopeKind.all => '本机全部记录',
      EvidenceScopeKind.goal =>
        '目标：${_goals.where((goal) => goal.id == _scope.goalId).map((goal) => goal.title).firstOrNull ?? '已删除的目标'}',
      EvidenceScopeKind.material =>
        '材料：${_materials.where((material) => material.id == _scope.materialId).map((material) => material.title).firstOrNull ?? '已删除的材料'}',
    };
  }

  /// 一条状态行，说明语义这一步正在做什么、为什么没有补充结果。
  String? get _semanticStatus {
    if (_semanticLoading) return '正在检索…';
    if (_semanticFailed) return '检索索引没有完成，下面是原文与关键词结果';
    if (_semanticEmptyIndex) return '检索索引还没有内容，可以在设置里更新';
    if (_semanticKeywordOnly) {
      return '只按关键词查找：这次没有取到查询向量，可以再按一次“按意思找”';
    }
    if (_semanticAttempted && _semanticHits.isEmpty) return '索引里没有其他相关的记录';
    return null;
  }

  /// 查找范围做成输入框下方的一枚可点标签，与“按意思找”同一行。
  ///
  /// 范围只影响查找，回答仍用当前讨论的范围；这句说明放进菜单，不再占一排。
  Widget _scopeMenu() {
    return forui.FPopoverMenu.tiles(
      control: forui.FPopoverControl.lifted(
        shown: _scopeMenuOpen,
        onChange: (open) {
          // 打开范围菜单时收起键盘，菜单不会被输入法挡住。
          if (open) _searchFocus.unfocus();
          setState(() => _scopeMenuOpen = open);
        },
      ),
      menuAnchor: AlignmentDirectional.topStart,
      childAnchor: AlignmentDirectional.bottomStart,
      style: const .delta(maxWidth: 320),
      semanticsLabel: '查找范围',
      barrierSemanticsLabel: '关闭查找范围',
      builder: (context, controller, _) => forui.FButton(
        variant: forui.FButtonVariant.outline,
        size: forui.FButtonSizeVariant.sm,
        mainAxisSize: MainAxisSize.min,
        onPress: controller.toggle,
        prefix: const Icon(FLucideIcons.slidersHorizontal),
        child: Flexible(
          child: Text(
            '查找范围：$_scopeLabel',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
      menuBuilder: (context, controller, _) {
        forui.FTile option(String label, EvidenceScope scope) {
          final selected =
              scope.kind == _scope.kind &&
              scope.goalId == _scope.goalId &&
              scope.materialId == _scope.materialId;
          return forui.FTile(
            title: Text(label),
            selected: selected,
            suffix: selected
                ? Icon(FLucideIcons.check, color: context.zhixin.colors.primary)
                : null,
            onPress: () {
              controller.hide();
              setState(() => _scope = scope);
              if (_query.text.trim().isNotEmpty) _search(_query.text);
            },
          );
        }

        return [
          forui.FTileGroup(
            children: [
              forui.FTile(
                title: const Text('查找范围'),
                subtitle: const Text('只影响这一次查找；回答只使用本次讨论的范围。'),
                enabled: false,
              ),
            ],
          ),
          forui.FTileGroup(
            children: [option('本机全部记录', const EvidenceScope.userAll())],
          ),
          if (_goals.isNotEmpty)
            forui.FTileGroup(
              children: [
                for (final goal in _goals)
                  option('目标：${goal.title}', EvidenceScope.userGoal(goal.id)),
              ],
            ),
          if (_materials.isNotEmpty)
            forui.FTileGroup(
              children: [
                for (final material in _materials)
                  option(
                    '材料：${material.title}',
                    EvidenceScope.userMaterial(material.id),
                  ),
              ],
            ),
        ];
      },
    );
  }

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
    return PopScope<void>(
      canPop: !_scopeMenuOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _scopeMenuOpen) {
          setState(() => _scopeMenuOpen = false);
        }
      },
      child: DetailScaffold(
        header: const ZhixinHeader(title: Text('搜索记录'), showBack: true),
        child: Column(
          children: [
            Padding(
              padding: theme.space.pageInsets(
                top: theme.space.sm,
                bottom: theme.space.xs,
              ),
              child: forui.FTextField(
                control: .managed(controller: _query),
                focusNode: _searchFocus,
                textInputAction: TextInputAction.search,
                onSubmit: _search,
                hint: '搜索讨论、题目、作答或材料原文',
                suffixBuilder: (_, style, _) => ZhixinIconButton(
                  tooltip: '搜索',
                  onPressed: () => _search(_query.text),
                  icon: FLucideIcons.search,
                  style: style.clearButtonStyle,
                ),
              ),
            ),
            _searchControls(theme),
            if (state.isLoading) const forui.FProgress(),
            if (AppScope.of(context).broughtSources.length > 0)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  theme.space.page,
                  theme.space.xs,
                  theme.space.page,
                  0,
                ),
                child: Row(
                  children: [
                    Icon(
                      FLucideIcons.listChecks,
                      size: 16,
                      color: theme.colors.primary,
                    ),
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
                        setState(
                          () => AppScope.of(context).broughtSources.clear(),
                        );
                      },
                      child: const Text('清除'),
                    ),
                  ],
                ),
              ),
            // 翻页失败时结果仍在屏幕上，说明放在列表上方；第一页失败的说明进
            // 结果区，避免整页只剩一条说明和一个空列表。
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
                  state.isLoading && state.page == null,
                  state.isFailed,
                  state.page == null,
                  state.items.isEmpty,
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

  /// 范围标签、按意思找与语义状态；没有配置嵌入来源时按钮不可用。
  Widget _searchControls(ZhixinTheme theme) {
    final configured = AppScope.of(context).library.searchIndex.configured;
    final status = _semanticStatus;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        theme.space.xs,
        theme.space.page,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _scopeMenu(),
                ),
              ),
              SizedBox(width: theme.space.sm),
              forui.FButton(
                variant: forui.FButtonVariant.outline,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: configured && !_semanticLoading
                    ? _searchByMeaning
                    : null,
                prefix: const Icon(FLucideIcons.brain),
                child: const Text('按意思找'),
              ),
            ],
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
      ),
    );
  }

  Widget _resultsArea(ZhixinTheme theme) {
    final state = _searchState;
    // 第一页读取失败：说明占结果区，已经显示的记录已经清空，入口仍在上方。
    if (state.isFailed) {
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.xs),
        child: InlineNotice(message: _notice ?? '查找没有完成，可以再搜一次。'),
      );
    }
    if (state.page == null) {
      return SingleChildScrollView(
        child: EmptyState(
          icon: FLucideIcons.search,
          title: '输入要查找的文字',
          description: '题号、公式、原句和带下划线的名称按原样查找，普通问句会同时按关键词查找。',
        ),
      );
    }
    if (state.items.isEmpty) {
      // “按意思找”还在进行时本地可能暂时为空，空态等这一步结束再判断。
      if (_semanticLoading) return const SizedBox.shrink();
      final scoped = _scope.kind != EvidenceScopeKind.all;
      return SingleChildScrollView(
        child: EmptyState(
          icon: FLucideIcons.searchX,
          title: '没有找到「$_appliedQuery」',
          description: scoped
              ? '当前只在$_scopeLabel里查找；可以改回本机全部记录再试。'
              : '可以换一段原句，或换几个关键词再试。',
          action: scoped
              ? forui.FButton(
                  variant: forui.FButtonVariant.outline,
                  mainAxisSize: MainAxisSize.min,
                  onPress: _resetScope,
                  child: const Text('改回本机全部记录'),
                )
              : null,
        ),
      );
    }
    // 结果不足一页时不写“已经到最后一条”，免得刚搜完就多一行无关的结束语。
    final showEnd = !state.hasMore && state.items.length >= kSearchPageSize;
    return ListView(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: theme.space.pageInsets(top: theme.space.xs),
      children: [
        for (final entry in state.items) _entryTile(theme, entry),
        if (state.hasMore)
          LoadMoreFooter(
            label: '加载更多结果',
            loading: state.loadingMore,
            onPressed: _loadMore,
          )
        else if (showEnd)
          Padding(
            padding: EdgeInsets.only(top: theme.space.md),
            child: Center(child: Text('已经到最后一条', style: theme.text.bodySmall)),
          ),
        if (_semanticHits.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: theme.space.xs),
            child: Center(
              child: Text(
                '按意思查找最多读取前 ${SearchService.fusionWindow} 条本地候选。',
                style: theme.text.bodySmall,
              ),
            ),
          ),
      ],
    );
  }

  /// 一条记录或一页材料；两类卡片沿用原有样式，只在语义独有时加标签。
  Widget _entryTile(ZhixinTheme theme, SearchEntry entry) {
    final material = entry.hits
        .where((hit) => hit.kind == EvidenceKind.materialPage)
        .firstOrNull;
    if (material != null) return _materialTile(theme, entry, material);
    return _recordTile(theme, entry);
  }

  Widget _materialTile(ZhixinTheme theme, SearchEntry entry, EvidenceHit hit) {
    final tags = <Widget>[
      if (entry.semanticOnly) const StatusTag('按意思', tone: TagTone.accent),
      if (hit.literal) const StatusTag('原样命中', icon: FLucideIcons.type),
    ];
    return Padding(
      padding: EdgeInsets.only(top: theme.space.tight),
      child: forui.FTile(
        prefix: const LeadingIcon(FLucideIcons.bookOpen, tone: TagTone.muted),
        title: Text(hit.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(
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
        onPress: () => _openMaterial(hit),
      ),
    );
  }

  Widget _recordTile(ZhixinTheme theme, SearchEntry entry) {
    final conversationId = entry.hits
        .map((hit) => hit.location.conversationId)
        .whereType<String>()
        .firstOrNull;
    final question = entry.hits
        .where((hit) => hit.kind == EvidenceKind.question)
        .firstOrNull;
    final message = entry.hits
        .where((hit) => hit.kind == EvidenceKind.message)
        .firstOrNull;
    final answers = entry.hits
        .where((hit) => hit.kind == EvidenceKind.answer)
        .toList(growable: false);
    final title =
        question?.title ??
        message?.title ??
        answers.firstOrNull?.title ??
        '一次讨论';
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
    if (conversationId != null) {
      open = question != null
          ? () => widget.onOpenLearning(conversationId)
          : () => widget.onOpenDiscussion(conversationId);
    }
    return Padding(
      padding: EdgeInsets.only(top: theme.space.tight),
      child: forui.FTile(
        prefix: LeadingIcon(
          question == null
              ? FLucideIcons.messageCircle
              : FLucideIcons.notebookPen,
          tone: TagTone.muted,
        ),
        title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(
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
}
