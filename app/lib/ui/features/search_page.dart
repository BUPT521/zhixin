import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:forui/forui.dart' as forui;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/evidence.dart';
import '../../domain/models/study.dart' show Tag;
import '../../domain/rules/discussion_search.dart';
import '../design/theme.dart';
import '../design/zhixin_chip.dart';
import '../shared/format.dart';
import '../shared/goal_picker.dart' show goalTagLabel;
import '../shared/search_page_frame.dart';
import '../shared/search_result_widgets.dart';
import 'memory_filter_sheet.dart';
import 'memory_search_panel.dart';
import 'records_search_panel.dart';
import 'selected_sources.dart';

/// 查找页：顶部搜索框与“取消”，下面一排范围胶囊；输入停下后由当前范围自己查。
///
/// 单范围直接显示该范围的分页列表；“全部”把题目、材料、讨论与记忆四组
/// 各取前三条并排在一页，组名写条数，超过三条时“查看全部”切到对应范围并保留
/// 关键词。四组都没有命中才显示总空态。
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.initialRange,
    this.initialGoal,
    this.onStartQuestion,
    required this.onOpenLearning,
    required this.onOpenDiscussion,
    this.onOpenMessage,
    required this.onOpenFreshAttempt,
  });

  final SearchRange initialRange;
  final Tag? initialGoal;
  final VoidCallback? onStartQuestion;
  final Future<void> Function(String) onOpenLearning;
  final Future<void> Function(String) onOpenDiscussion;
  final Future<void> Function(String, String, DiscussionMatch?)? onOpenMessage;
  final Future<void> Function(String) onOpenFreshAttempt;
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late SearchRange _range = widget.initialRange;
  late final _input = SearchInput(
    select: _select,
    onStartQuestion: widget.onStartQuestion,
  );
  final _recordScope = ValueNotifier<EvidenceScope>(
    const EvidenceScope.userAll(),
  );
  String _recordScopeLabel = '';
  final _memoryFilter = ValueNotifier<MemoryFilterChoice>((
    onlyPinned: false,
    onlyDeleted: false,
  ));

  // 记录范围与记忆两组筛选各自保留；“全部”里的对应组沿用它们，
  // 切换范围不把用户已经选好的条件清掉。
  /// “全部”里四组预览的落定状态；各组查到第一页后更新，SearchPage 据此画总空态。
  late final Map<SearchRange, SearchPreviewStatus> _previewStatus = {
    for (final range in SearchRange.values)
      if (range != SearchRange.all) range: SearchPreviewStatus(),
  };
  final _scroll = ScrollController();
  final _debounce = Debouncer();
  String _query = '';
  bool _telemetryRecorded = false;
  ValueNotifier<int>? _dataVersion;

  @override
  void initState() {
    super.initState();
    if (widget.initialGoal case final goal?) {
      _recordScope.value = EvidenceScope.userGoal(goal.id);
      _recordScopeLabel = goalTagLabel([goal], goal.id);
    }
    for (final status in _previewStatus.values) {
      status.addListener(_onPreviewChanged);
    }
    _input.focusOnEntry(context);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AppScope.of(context);
    if (_dataVersion != scope.dataVersion) {
      _dataVersion?.removeListener(_onDataReplaced);
      _dataVersion = scope.dataVersion..addListener(_onDataReplaced);
    }
    if (!_telemetryRecorded) {
      _telemetryRecorded = true;
      scope.recordTelemetryFeature('search');
    }
  }

  // 整库替换后，同一个 ID 可能已经指向另一条记录。丢弃上次的摘录和标签。
  void _onDataReplaced() {
    _range = SearchRange.all;
    _recordScopeLabel = '';
    _clearQuery();
    _recordScope.value = const EvidenceScope.userAll();
    _memoryFilter.value = (onlyPinned: false, onlyDeleted: false);
  }

  @override
  void dispose() {
    _dataVersion?.removeListener(_onDataReplaced);
    for (final status in _previewStatus.values) {
      status.removeListener(_onPreviewChanged);
      status.dispose();
    }
    _debounce.dispose();
    _input.dispose();
    _scroll.dispose();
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

  // 改词就撤下旧结果，避免等候期间点进上一条原文。只延后新查询。
  void _onQueryChanged(String text) {
    final query = text.trim();
    if (query == _query) {
      _debounce.cancel();
      return;
    }
    if (_query.isNotEmpty) _submit('');
    if (query.isNotEmpty) _debounce(() => _submit(query));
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

  bool get _noResults => _previewStatus.values.every(
    (status) => status.settled && !status.failed && status.count == 0,
  );

  void _clearFilter(VoidCallback clear) {
    // 总空态已卸载四个面板，先复位才能重新挂载。还有结果时由各面板监听条件变化。
    if (_noResults) _resetPreviewStatus();
    clear();
    _submit(_input.controller.text);
  }

  void _clearAllFilters() => _clearFilter(() {
    _recordScope.value = const EvidenceScope.userAll();
    _memoryFilter.value = (onlyPinned: false, onlyDeleted: false);
  });

  List<Widget> _activeFilters() {
    final memory = _memoryFilter.value;
    Widget chip(String name, String label, VoidCallback clear) => ZhixinChip(
      key: ValueKey('all-search-clear-$name'),
      label: label,
      icon: FLucideIcons.x,
      selected: true,
      semanticsLabel: '清除筛选，$label',
      onPressed: () => _clearFilter(clear),
    );
    return [
      if (_recordScope.value.kind != EvidenceScopeKind.all)
        chip('records', _recordScopeLabel, () {
          _recordScope.value = const EvidenceScope.userAll();
        }),
      if (memory.onlyPinned)
        chip('pinned', '记忆：仅置顶常驻', () {
          _memoryFilter.value = (
            onlyPinned: false,
            onlyDeleted: memory.onlyDeleted,
          );
        }),
      if (memory.onlyDeleted)
        chip('deleted', '记忆：仅已删除', () {
          _memoryFilter.value = (
            onlyPinned: memory.onlyPinned,
            onlyDeleted: false,
          );
        }),
    ];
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
        initialGoal: _recordScope.value.goalId == widget.initialGoal?.id
            ? widget.initialGoal
            : null,
        onScopeLabelChanged: (label) => _recordScopeLabel = label,
        onOpenLearning: widget.onOpenLearning,
        onOpenDiscussion: widget.onOpenDiscussion,
        onOpenMessage: widget.onOpenMessage,
        onOpenFreshAttempt: widget.onOpenFreshAttempt,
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
    final filters = _activeFilters();
    return SearchPageFrame(
      range: _range,
      filters: filters,
      searchFieldKey: const ValueKey('all-search-field'),
      input: _input,
      hint: '输入关键词或记得的原话',
      onChanged: _onQueryChanged,
      onSubmitted: _submit,
      onCleared: () => _submit(''),
      scroll: _scroll,
      banner: SearchSourcesBanner(onStartQuestion: _input.onStartQuestion),
      results: SingleChildScrollView(
        controller: _scroll,
        dragStartBehavior: pageDragStartBehavior,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: theme.space.pageInsets(
          top: theme.space.xs,
          bottom: theme.space.xl,
        ),
        child: _query.isEmpty
            ? const SizedBox.shrink()
            : _noResults
            ? SearchEmptyState(
                message: '没有找到‘$_query’',
                action: forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: filters.isEmpty ? _clearQuery : _clearAllFilters,
                  child: Text(filters.isEmpty ? '清除查询' : '清除筛选'),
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
