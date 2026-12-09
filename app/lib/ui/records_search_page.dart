import 'dart:async';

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
import '../domain/models/conversation.dart';
import '../domain/models/evidence.dart';
import '../domain/models/search.dart';
import '../domain/models/study.dart';
import '../domain/models/material.dart';
import 'failure_feedback.dart';
import 'goal_picker.dart';
import 'navigation.dart';
import 'search_state.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_filter.dart';
import 'zhixin_header.dart';
import 'zhixin_icon_button.dart';
import 'zhixin_list_actions.dart';
import 'zhixin_toast.dart';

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

  /// 失败时的调用栈已直接交给 `describeFailure` 写入本机诊断记录。

  /// 这一份结果对应的条件；空态标题与翻页都用它，查询条件留在页面上。
  String _appliedQuery = '';

  EvidenceScope _scope = const EvidenceScope.userAll();
  bool _scopeMenuOpen = false;

  /// 返回键收起范围菜单时让菜单重建一次：菜单的浮层控制由它自己持有，页面只能
  /// 通过换 key 让它退场，否则浮层会留在屏幕上。
  int _scopeMenuEpoch = 0;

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

  /// 语义检索入口只对打开开发者模式的设备显示；普通用户只看到原文与关键词查找。
  bool _developerMode = false;
  bool _developerModeRequested = false;

  @override
  void initState() {
    super.initState();
    _searchState.addListener(_onSearchStateChanged);
    // 输入框在页面推入的过渡结束后再取焦点。过渡期间用户先点了“查找范围”，
    // 菜单已经打开，这时再弹键盘会盖住菜单，所以跳过这一次聚焦。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => focusSearchAfterTransition(
        context,
        _searchFocus,
        skip: () => _scopeMenuOpen,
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
    if (!_developerModeRequested) {
      _developerModeRequested = true;
      unawaited(_readDeveloperMode());
    }
    // 范围选项要读应用根上的仓库，放在 initState 里会依赖尚未就绪的上下文。
    if (_scopeOptionsRequested) return;
    _scopeOptionsRequested = true;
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
        _notice = describeFailure(
          context,
          error,
          stack,
          action: action ?? (loadingMore ? '继续读取查找结果' : '搜索本机记录'),
          kind: kind ?? (loadingMore ? 'search_page' : 'search_read'),
          kept: loadingMore ? '已经显示的记录没有改动' : '已经保存的记录没有改动',
          next: next ?? (loadingMore ? '可以再点一次“加载更多结果”' : '可以再搜一次'),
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
      fetch: (offset) => _fetchPage(
        query,
        offset,
        action: _semanticKeywordOnly ? '合并关键词找到的结果' : '合并按意思找到的结果',
        kind: 'search_fusion',
        next: '可以再按一次“按意思找”',
      ),
    );
  }

  /// 接着向后取一页；已经显示的记录在失败时保持不变。
  Future<void> _loadMore() async {
    await _searchState.loadMore();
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
    if (_semanticEmptyIndex) return '检索索引还没有内容，暂时按原文与关键词查找';
    if (_semanticKeywordOnly) {
      return '只按关键词查找：这次没有取到查询向量，可以再按一次“按意思找”';
    }
    if (_semanticAttempted && _semanticHits.isEmpty) return '索引里没有其他相关的记录';
    return null;
  }

  /// 查找范围：全部、目标与材料分成三组，说明写清它只影响这一次查找。
  ///
  /// 触发器统一为“图标 + 标签：当前值 + 下箭头”，不是全部记录时改用次色底；
  /// 原来这一枚按钮的文字本身带着“查找范围”前缀，和另外几页的筛选写法不一致。
  Widget _scopeMenu() {
    final focus = _searchFocus;
    return ZhixinFilterMenu<EvidenceScope>(
      key: ValueKey('records-scope-filter-$_scopeMenuEpoch'),
      semanticsLabel: '查找范围',
      label: '查找范围',
      valueLabel: _scopeLabel,
      icon: FLucideIcons.slidersHorizontal,
      active: _scope.kind != EvidenceScopeKind.all,
      onOpenChanged: (open) {
        // 打开范围菜单时收起键盘，菜单不会被输入法挡住。
        if (open) focus.unfocus();
        setState(() => _scopeMenuOpen = open);
      },
      sections: [
        ZhixinFilterSection(
          title: '查找范围',
          description: '只影响这一次查找；回答只使用本次讨论的范围。',
          options: [
            const ZhixinFilterOption<EvidenceScope>(
              value: EvidenceScope.userAll(),
              label: '本机全部记录',
            ),
          ],
        ),
        if (_goals.isNotEmpty)
          ZhixinFilterSection(
            title: '目标',
            options: [
              for (final goal in _goals)
                ZhixinFilterOption(
                  value: EvidenceScope.userGoal(goal.id),
                  label: '目标：${goal.title}',
                ),
            ],
          ),
        if (_materials.isNotEmpty)
          ZhixinFilterSection(
            title: '材料',
            options: [
              for (final material in _materials)
                ZhixinFilterOption(
                  value: EvidenceScope.userMaterial(material.id),
                  label: '材料：${material.title}',
                ),
            ],
          ),
      ],
      isSelected: (scope) => _sameScope(_scope, scope),
      onSelected: (scope) {
        if (_sameScope(scope, _scope)) return;
        setState(() => _scope = scope);
        if (_query.text.trim().isNotEmpty) unawaited(_search(_query.text));
      },
    );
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
    return PopScope<void>(
      canPop: !_scopeMenuOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !_scopeMenuOpen) return;
        // 菜单的浮层控制由它自己持有，换一次 key 让菜单连同浮层一起退场。
        setState(() {
          _scopeMenuOpen = false;
          _scopeMenuEpoch++;
        });
      },
      child: DetailScaffold(
        primaryScrollController: _scroll,
        header: const ZhixinHeader(title: Text('查找记录'), showBack: true),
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
                  key: const ValueKey('records-search-field'),
                  controller: _query,
                  focusNode: _searchFocus,
                  hint: '搜索讨论、题目、作答或材料原文',
                  onChanged: _onQueryChanged,
                  onSubmitted: _search,
                  onCleared: () => _search(''),
                ),
              ),
              _searchControls(theme),
              // 已有结果时换条件或合并语义结果才用线性进度条；首查由下面的骨架占位。
              if (state.isLoading && state.page != null) const BusyLine(),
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
      ),
    );
  }

  /// 范围标签、按意思找与语义状态；没有配置嵌入来源时按钮不可用。
  ///
  /// 没有打开开发者模式时只留查找范围，语义检索入口与它的状态都不显示。
  Widget _searchControls(ZhixinTheme theme) {
    final padding = EdgeInsets.fromLTRB(
      theme.space.page,
      theme.space.xs,
      theme.space.page,
      0,
    );
    if (!_developerMode) {
      return Padding(
        padding: padding,
        child: Align(alignment: Alignment.centerLeft, child: _scopeMenu()),
      );
    }
    final configured = AppScope.of(context).library.searchIndex.configured;
    final status = _semanticStatus;
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 范围按钮的当前值较长，换行而不是压缩输入框：窄屏上与“按意思找”
          // 放在同一行会超出可用宽度。
          Wrap(
            spacing: theme.space.sm,
            runSpacing: theme.space.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _scopeMenu(),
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
      // 首查用与结果卡片同高的骨架占位，标题栏与搜索框不动；读完原位换成结果。
      if (state.isLoading) {
        return SingleChildScrollView(
          padding: theme.space.pageInsets(top: theme.space.xs),
          child: const ListSkeleton(rows: 3),
        );
      }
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
              ? Wrap(
                  spacing: theme.space.sm,
                  runSpacing: theme.space.sm,
                  alignment: WrapAlignment.center,
                  children: [
                    forui.FButton(
                      variant: forui.FButtonVariant.outline,
                      mainAxisSize: MainAxisSize.min,
                      onPress: _resetScope,
                      child: const Text('改回本机全部记录'),
                    ),
                    forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      mainAxisSize: MainAxisSize.min,
                      onPress: _clearSearch,
                      child: const Text('清除查询'),
                    ),
                  ],
                )
              : forui.FButton(
                  variant: forui.FButtonVariant.outline,
                  mainAxisSize: MainAxisSize.min,
                  onPress: _clearSearch,
                  child: const Text('清除查询'),
                ),
        ),
      );
    }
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
    // 结果不足一页时不写“已经到最后一条”，免得刚搜完就多一行无关的结束语。
    final showEnd = !state.hasMore && state.items.length >= kSearchPageSize;
    final hasFooter = state.hasMore || showEnd;
    final hasSemanticNote = _semanticHits.isNotEmpty;
    final itemCount =
        specs.length + (hasFooter ? 1 : 0) + (hasSemanticNote ? 1 : 0);
    final dividerIndent = theme.space.lg + 36 + theme.space.md;
    // 结果区所有命中行共用一张卡片，行间由切片画分隔线，按视口懒加载；分页入口留在卡外。
    return AutoLoadMore(
      enabled: state.canLoadMore,
      onLoadMore: _loadMore,
      child: ListView.builder(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: theme.space.pageInsets(top: theme.space.xs),
        itemCount: itemCount,
        itemBuilder: (context, index) {
          if (index < specs.length) {
            final entry = state.items[index];
            final spec = specs[index];
            final tile = spec.material != null
                ? _materialTile(theme, entry, spec.material!, hero: spec.hero)
                : _recordTile(theme, entry);
            return GroupCardSlice(
              index: index,
              count: specs.length,
              dividerIndent: dividerIndent,
              child: tile,
            );
          }
          final extraIndex = index - specs.length;
          if (hasFooter && extraIndex == 0) {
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
          }
          return Padding(
            padding: EdgeInsets.only(top: theme.space.xs),
            child: Center(
              child: Text(
                '按意思查找最多读取前 ${SearchService.fusionWindow} 条本地候选。',
                style: theme.text.bodySmall,
              ),
            ),
          );
        },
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
    if (conversationId != null) {
      open = question != null
          ? () => widget.onOpenLearning(conversationId)
          : () => widget.onOpenDiscussion(conversationId);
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
      leadingSwipe: conversationId == null
          ? null
          : ZhixinSwipeAction(
              label: question != null ? '去作答' : '打开讨论',
              icon: leading,
              onTriggered: open!,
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
        if (conversationId != null && question != null)
          ZhixinContextAction(
            label: '继续作答',
            icon: FLucideIcons.notebookPen,
            onSelected: () => widget.onOpenLearning(conversationId),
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

  /// 改归属：先读这条记录当前的归属，再复用记录页的目标选择器。
  Future<void> _changeGoal(SearchEntry entry) async {
    final conversationId = _conversationIdOf(entry);
    if (conversationId == null) return;
    final scope = AppScope.of(context);
    ConversationRecord? record;
    try {
      record = await scope.chat.discussion.byId(conversationId);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '读取这条记录的归属',
          kind: 'records_search_goal_read',
          kept: '这条记录没有改动',
          next: '可以再点一次',
        ),
      );
      return;
    }
    if (!mounted || record == null) return;
    final choice = await showGoalChoice(
      context,
      goals: _goals,
      initialGoalId: record.goalId,
      title: '这条记录属于哪个目标',
      note: '目标用于筛选和后续建议，已有记录保持原样。',
    );
    if (choice == null || !mounted) return;
    try {
      await scope.chat.discussion.setGoal(conversationId, choice.goalId);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '更改记录的目标',
          kind: 'records_search_goal',
          kept: '原来的归属没有改动',
          next: '可以重新选择一次',
        ),
      );
      return;
    }
    if (!mounted) return;
    await _refreshResults();
  }

  /// 清空一条记录；消息与作答一起删除，成功后按当前条件重查一次。
  Future<void> _clearEntry(SearchEntry entry) async {
    final conversationId = _conversationIdOf(entry);
    if (conversationId == null) return;
    final confirmed = await confirmZhixin(
      context: context,
      title: '清空这条记录',
      content: Text(
        '清空“${_entryTitle(entry)}”后，这条记录的消息与作答将被删除且无法恢复。'
        '确定清空这条记录？',
      ),
      confirmLabel: '清空',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await AppScope.of(context).chat.discussion.clear(conversationId);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '清空这条记录',
          kind: 'records_search_clear',
          kept: '这条记录还在',
          next: '可以再试一次',
        ),
      );
      return;
    }
    if (!mounted) return;
    showToast(context, '已清空这条记录');
    await _refreshResults();
  }

  /// 写入之后按屏幕上这份结果的条件重查第一页。
  Future<void> _refreshResults() async {
    if (!mounted) return;
    final query = _appliedQuery.trim();
    if (query.isEmpty) return;
    await _search(query);
  }
}
