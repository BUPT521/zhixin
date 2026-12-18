import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:forui/forui.dart' as forui;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/memory_service.dart';
import '../../application/plan_search.dart';
import '../../domain/models/evidence.dart';
import '../design/theme.dart';
import '../shared/format.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_result_widgets.dart';
import '../shared/workspace_widgets.dart';
import 'memory_filter_sheet.dart';
import 'memory_search_panel.dart';
import 'plan_search_panel.dart';
import 'records_search_panel.dart';

/// 查找页：顶部搜索框与“取消”，下面一排范围胶囊；输入停下后由当前范围自己查。
///
/// 单范围直接显示该范围的分页列表；“全部”把题目、材料、讨论、事项与记忆五组
/// 各取前三条并排在一页，组名写条数，超过三条时“查看全部”切到对应范围并保留
/// 关键词。五组都没有命中才显示总空态。
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.initialRange,
    required this.onOpenLearning,
    required this.onOpenDiscussion,
    required this.onOpenLearningRedo,
    this.planFilter,
  });

  final SearchRange initialRange;
  final Future<void> Function(String) onOpenLearning;
  final Future<void> Function(String) onOpenDiscussion;
  final Future<void> Function(String) onOpenLearningRedo;
  final ValueNotifier<PlanFilter>? planFilter;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late SearchRange _range = widget.initialRange;
  late final _input = SearchInput(select: _select);
  final _localPlanFilter = ValueNotifier(PlanFilter.none);
  final _recordScope = ValueNotifier<EvidenceScope>(
    const EvidenceScope.userAll(),
  );
  final _memoryFilter = ValueNotifier<MemoryFilterChoice>((
    onlyPinned: false,
    onlyDeleted: false,
    scope: const MemoryScopeFilter.all(),
  ));

  // 记录范围、事项与记忆三组筛选各自保留；“全部”里的对应组沿用它们，
  // 切换范围不把用户已经选好的条件清掉。
  ValueNotifier<PlanFilter> get _planFilter =>
      widget.planFilter ?? _localPlanFilter;

  /// “全部”里五组预览的落定状态；各组查到第一页后更新，SearchPage 据此画总空态。
  late final Map<SearchRange, SearchPreviewStatus> _previewStatus = {
    for (final range in SearchRange.values)
      if (range != SearchRange.all) range: SearchPreviewStatus(),
  };
  final _scroll = ScrollController();
  final _debounce = Debouncer();
  String _query = '';
  bool _telemetryRecorded = false;

  @override
  void initState() {
    super.initState();
    for (final status in _previewStatus.values) {
      status.addListener(_onPreviewChanged);
    }
    if (_range == SearchRange.all) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) focusSearchAfterTransition(context, _input.focus);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_telemetryRecorded) {
      _telemetryRecorded = true;
      AppScope.of(context).recordTelemetryFeature('search');
    }
  }

  @override
  void dispose() {
    for (final status in _previewStatus.values) {
      status.removeListener(_onPreviewChanged);
      status.dispose();
    }
    _debounce.dispose();
    _input.dispose();
    _scroll.dispose();
    _localPlanFilter.dispose();
    _recordScope.dispose();
    _memoryFilter.dispose();
    super.dispose();
  }

  /// 预览状态在查询返回后更新；构建阶段里先排到下一帧再重建，避免边建边改。
  void _onPreviewChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  void _resetPreviewStatus() {
    for (final status in _previewStatus.values) {
      status.reset();
    }
  }

  void _select(SearchRange range) {
    if (range == _range) return;
    _debounce.cancel();
    setState(() {
      _range = range;
      _query = _input.controller.text.trim();
    });
    if (range == SearchRange.all) _resetPreviewStatus();
  }

  void _submit(String text) {
    _debounce.cancel();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    final query = text.trim();
    final changed = query != _query;
    setState(() => _query = query);
    if (changed) _resetPreviewStatus();
  }

  /// 清空输入框并回到入口提示；清掉之后旧查询不会在切回“全部”时恢复。
  void _clearQuery() {
    _debounce.cancel();
    _input.controller.clear();
    setState(() => _query = '');
    _resetPreviewStatus();
  }

  Widget _results(SearchRange range) {
    final grouped = _range == SearchRange.all;
    final input = grouped ? null : _input;
    final preview = grouped
        ? SearchPreview(
            query: _query,
            range: range,
            open: () => _select(range),
            status: _previewStatus[range]!,
          )
        : null;
    final key = grouped
        ? ValueKey('search-preview-${range.name}-$_query')
        : null;
    return switch (range) {
      SearchRange.questions ||
      SearchRange.materials ||
      SearchRange.discussions => RecordsSearchPanel(
        key: key,
        range: range,
        input: input,
        preview: preview,
        scope: _recordScope,
        onOpenLearning: widget.onOpenLearning,
        onOpenDiscussion: widget.onOpenDiscussion,
        onOpenLearningRedo: widget.onOpenLearningRedo,
      ),
      SearchRange.plan => PlanSearchPanel(
        key: key,
        input: input,
        preview: preview,
        filter: _planFilter,
      ),
      SearchRange.memory => MemorySearchPanel(
        key: key,
        input: input,
        preview: preview,
        filter: _memoryFilter,
      ),
      SearchRange.all => throw StateError('全部范围不参与分组'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    if (_range != SearchRange.all) return _results(_range);
    final statuses = _previewStatus.values;
    final allSettled = statuses.every((status) => status.settled);
    final anyFailed = statuses.any((status) => status.failed);
    final anyResult = statuses.any((status) => status.count > 0);
    return SearchPageFrame(
      range: _range,
      searchFieldKey: const ValueKey('all-search-field'),
      input: _input,
      hint: '搜索题目、材料、讨论、事项和记忆',
      onChanged: (text) {
        if (text.trim().isEmpty) {
          _submit('');
        } else {
          _debounce(() => _submit(text));
        }
      },
      onSubmitted: _submit,
      onCleared: () => _submit(''),
      scroll: _scroll,
      results: SingleChildScrollView(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: theme.space.pageInsets(
          top: theme.space.xs,
          bottom: theme.space.xl,
        ),
        child: _query.isEmpty
            ? const EmptyCard(
                icon: FLucideIcons.search,
                title: '输入要查找的文字',
                description: '输入题号、公式或关键词，查找题目、材料、讨论、事项和记忆。',
              )
            : !anyResult && allSettled && !anyFailed
            ? SearchEmptyState(
                message: '没有找到‘$_query’',
                description: '可以换一个关键词，或用更短的字词再试。',
                action: forui.FButton(
                  variant: forui.FButtonVariant.outline,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: _clearQuery,
                  child: const Text('清除查询'),
                ),
              )
            : Column(
                key: ValueKey('search-groups-$_query'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final range in SearchRange.values)
                    if (range != SearchRange.all) _results(range),
                ],
              ),
      ),
    );
  }
}
