import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/paged_result.dart';
import '../../application/plan_search.dart';
import '../../domain/models/study.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../shared/goal_picker.dart';
import 'navigation.dart';
import 'plan_filter_sheet.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_panel_shell.dart';
import '../shared/search_result_widgets.dart';
import '../shared/search_state.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_toast.dart';

/// 事项查找：按标题与说明匹配，共用目标归属、状态与截止日期筛选。
///
/// 外框、预览状态与筛选条件行由 [SearchPanelShell] 统一渲染。
class PlanSearchPanel extends StatefulWidget {
  const PlanSearchPanel({
    super.key,
    this.input,
    this.preview,
    this.search,
    this.filter,
  });

  final PlanSearchRunner? search;
  final ValueNotifier<PlanFilter>? filter;
  final SearchInput? input;
  final SearchPreview? preview;

  @override
  State<PlanSearchPanel> createState() => _PlanSearchPanelState();
}

class _PlanSearchPanelState extends State<PlanSearchPanel> {
  late final _input = widget.input ?? SearchInput(text: widget.preview?.query);
  TextEditingController get _keyword => _input.controller;
  FocusNode get _searchFocus => _input.focus;
  final ScrollController _scroll = ScrollController();

  late final SearchState<PlanSearchHit> _searchState =
      SearchState<PlanSearchHit>(
        pageSize: widget.preview == null ? kSearchPageSize : searchPreviewSize,
        key: (hit) => hit.id,
      );

  String? _notice;
  PlanSearchQuery _applied = const PlanSearchQuery();
  List<LearningGoal> _goals = const [];
  bool _optionsRequested = false;

  @override
  void initState() {
    super.initState();
    _searchState.addListener(_onSearchStateChanged);
    widget.filter?.addListener(_onFilterChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (widget.preview == null) {
        focusSearchAfterTransition(context, _searchFocus);
      }
      if (!_currentQuery.isEmpty) await _search();
    });
  }

  void _onSearchStateChanged() {
    if (!mounted) return;
    publishSearchPreview(widget.preview, _searchState);
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_optionsRequested) return;
    _optionsRequested = true;
    _loadGoals();
  }

  @override
  void didUpdateWidget(covariant PlanSearchPanel oldWidget) {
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
    if (widget.input == null) _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadGoals() async {
    try {
      final goals = await AppScope.of(context).study.plan.goals();
      if (!mounted) return;
      setState(() => _goals = goals);
    } catch (_) {
      // 目标选项读取失败时仍可查找全部目标。
    }
  }

  PlanFilter get _currentFilter => widget.filter?.value ?? PlanFilter.none;
  PlanSearchQuery get _currentQuery =>
      _currentFilter.withKeyword(_keyword.text);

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

  Future<PagedResult<PlanSearchHit>> _fetchPage(
    PlanSearchQuery query,
    int offset,
  ) async {
    final loadingMore = _searchState.loadingMore;
    try {
      final page = await _runSearch(query, offset: offset);
      if (mounted && query == _currentQuery) _applied = query;
      if (widget.preview != null && offset == 0) {
        final total = page.total ?? (page.hasMore ? null : page.items.length);
        final items = page.items
            .take(searchPreviewSize)
            .toList(growable: false);
        final hasMore = page.hasMore || page.items.length > searchPreviewSize;
        return PagedResult(
          items: items,
          hasMore: hasMore,
          nextOffset: items.length,
          total: total,
        );
      }
      return page;
    } catch (error, stack) {
      if (mounted && query == _currentQuery) {
        _notice = describeSearchFailure(
          context,
          error,
          stack,
          action: '查找事项',
          kind: 'plan_search',
          kept: '已经保存的事项没有改动',
          loadingMore: loadingMore,
        );
      }
      rethrow;
    }
  }

  Future<PagedResult<PlanSearchHit>> _runSearch(
    PlanSearchQuery query, {
    required int offset,
  }) {
    final injected = widget.search;
    if (injected != null) return injected(query, offset: offset);
    if (widget.preview != null) {
      return AppScope.of(
        context,
      ).study.plan.searchPage(query, offset: 0, pageSize: 1000).then((all) {
        final items = all.items.take(searchPreviewSize).toList(growable: false);
        return PagedResult(
          items: items,
          hasMore: all.items.length > searchPreviewSize || all.hasMore,
          nextOffset: items.length,
          total: all.hasMore ? null : all.items.length,
        );
      });
    }
    return AppScope.of(context).study.plan
        .searchPage(query, offset: offset, pageSize: _searchState.pageSize);
  }

  void _onFilterChanged() {
    if (!mounted) return;
    setState(() {});
    unawaited(_search());
  }

  Future<void> _openFilterSheet() => showPlanFilterSheet(
    context,
    goals: _goals,
    filter: _currentFilter,
    onSelected: (next) {
      final filter = widget.filter;
      if (filter == null || next == filter.value) return;
      filter.value = next;
    },
  );

  void _clearFilter() {
    final filter = widget.filter;
    if (filter == null || !filter.value.isActive) return;
    filter.value = PlanFilter.none;
  }

  void _clearFilters() {
    _keyword.clear();
    final filter = widget.filter;
    if (filter != null && filter.value.isActive) {
      filter.value = PlanFilter.none;
      return;
    }
    unawaited(_search());
  }

  Future<void> _openHit(PlanSearchHit hit) async {
    try {
      final item = hit.item;
      final hasTarget =
          item.questionId != null ||
          item.conversationId != null ||
          item.materialId != null;
      if (hasTarget) {
        await openPlanItem(context, item);
      } else {
        await openPlanDetail(context, item.id);
      }
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '打开查找结果',
          kind: 'plan_search_open',
          kept: '事项与学习记录没有改动',
          next: retryAgain,
        ),
      );
    }
  }

  String _conditionText({
    String? goalId,
    bool unassignedOnly = false,
    PlanItemStatus? status,
    DateTime? day,
  }) => [
    if (unassignedOnly)
      '无归属'
    else if (goalId != null)
      goalTagLabel(_goals, goalId),
    if (status != null) '状态：${status.label}',
    if (day != null) '日期：${dateText(day)}',
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final filterSummary = _conditionText(
      goalId: _applied.goalId,
      unassignedOnly: _applied.unassignedOnly,
      status: _applied.status,
      day: _applied.day,
    );
    return SearchPanelShell<PlanSearchHit>(
      range: SearchRange.plan,
      searchFieldKey: const ValueKey('plan-search-field'),
      filterButtonKey: const ValueKey('plan-search-filter-entry'),
      filterTooltip: '筛选事项',
      input: _input,
      hint: '搜索事项标题或说明',
      scroll: _scroll,
      state: _searchState,
      preview: widget.preview,
      notice: _notice,
      onRetry: _search,
      onChanged: _onKeywordChanged,
      onSubmitted: (_) => _search(),
      onCleared: _search,
      filtersActive: _currentFilter.isActive,
      filterSummary: _conditionText(
        goalId: _currentFilter.goalId,
        unassignedOnly: _currentFilter.unassignedOnly,
        status: _currentFilter.status,
        day: _currentFilter.day,
      ),
      onOpenFilter: widget.filter == null ? null : _openFilterSheet,
      onClearFilter: _clearFilter,
      entry: const EmptyCard(
        icon: FLucideIcons.search,
        title: '输入要查找的文字',
        description: '按标题与说明查事项；关键词在本机匹配，断网也能用。',
      ),
      empty: (context) {
        final keyword = _applied.keyword.trim();
        return SearchEmptyState(
          message: keyword.isNotEmpty
              ? '${SearchRange.plan.label}里没有找到‘$keyword’'
              : '事项里没有符合筛选条件的内容',
          description: filterSummary.isEmpty
              ? '可以换几个关键词，或换一组筛选条件再试。'
              : '当前筛选：$filterSummary。可以换关键词或清除筛选再试。',
          action: forui.FButton(
            variant: forui.FButtonVariant.outline,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: _clearFilters,
            child: const Text('清除筛选'),
          ),
        );
      },
      itemBuilder: (context, hit, index) => _hitRow(theme, hit),
    );
  }

  Widget _hitRow(ZhixinTheme theme, PlanSearchHit hit) {
    final item = hit.item;
    final hasTarget =
        item.questionId != null ||
        item.conversationId != null ||
        item.materialId != null;
    final leading = hasTarget ? FLucideIcons.route : FLucideIcons.listChecks;
    final at = hit.at;
    final time = at == null
        ? '不设截止'
        : '截止 ${searchDayText(at, now: AppScope.of(context).timePolicy.now)}';
    final subline = [
      goalTagLabel(_goals, item.goalId),
      time,
      if (hit.status != PlanItemStatus.todo) hit.status.label,
    ].join(' · ');
    final query = _applied.keyword.trim().isNotEmpty
        ? _applied.keyword
        : _keyword.text;
    final openLabel = hasTarget ? '打开关联内容' : '打开事项';
    return ZhixinInteractiveRow(
      rowKey: ValueKey('plan-search-row-${hit.id}'),
      clipRadius: BorderRadius.zero,
      previewTitle: hit.title,
      previewSubtitle: subline,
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
      child: SearchResultRow(
        title: SearchHighlightText(hit.title, query: query, maxLines: 2),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              subline,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            if (hit.note?.trim().isNotEmpty ?? false)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SearchHighlightText(
                  hit.note!.trim(),
                  query: query,
                  maxLines: 2,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
              ),
          ],
        ),
        onTap: () => _openHit(hit),
      ),
    );
  }
}
