import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../application/plan_search.dart';
import '../design/theme.dart';
import '../shared/format.dart';
import '../shared/search_page_frame.dart';
import '../shared/workspace_widgets.dart';
import 'memory_search_panel.dart';
import 'plan_search_panel.dart';
import 'records_search_panel.dart';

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
  bool _fromPreview = false;

  // “查看全部”延续分组中的所有匹配，不改动安排页已有的目标与状态。
  ValueNotifier<PlanFilter> get _planFilter =>
      _fromPreview ? _localPlanFilter : widget.planFilter ?? _localPlanFilter;
  final _scroll = ScrollController();
  final _debounce = Debouncer();
  String _query = '';

  @override
  void initState() {
    super.initState();
    if (_range == SearchRange.all) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) focusSearchAfterTransition(context, _input.focus);
      });
    }
  }

  @override
  void dispose() {
    _debounce.dispose();
    _input.dispose();
    _scroll.dispose();
    _localPlanFilter.dispose();
    super.dispose();
  }

  void _select(SearchRange range, {bool fromPreview = false}) {
    if (range == _range) return;
    _debounce.cancel();
    if (range == SearchRange.plan && fromPreview) {
      _localPlanFilter.value = PlanFilter.none;
    }
    setState(() {
      _fromPreview = fromPreview;
      _range = range;
      _query = _input.controller.text.trim();
    });
  }

  void _submit(String text) {
    _debounce.cancel();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _query = text.trim());
  }

  Widget _results(SearchRange range) {
    final grouped = _range == SearchRange.all;
    final input = grouped ? null : _input;
    final SearchPreview? preview = grouped
        ? (
            query: _query,
            range: range,
            open: () => _select(range, fromPreview: true),
          )
        : null;
    return switch (range) {
      SearchRange.records => RecordsSearchPanel(
        input: input,
        preview: preview,
        onOpenLearning: widget.onOpenLearning,
        onOpenDiscussion: widget.onOpenDiscussion,
        onOpenLearningRedo: widget.onOpenLearningRedo,
      ),
      SearchRange.plan => PlanSearchPanel(
        input: input,
        preview: preview,
        filter: grouped ? null : _planFilter,
      ),
      SearchRange.memory => MemorySearchPanel(input: input, preview: preview),
      SearchRange.all => throw StateError('全部范围不参与分组'),
    };
  }

  @override
  Widget build(BuildContext context) {
    if (_range != SearchRange.all) return _results(_range);
    return SearchPageFrame(
      range: _range,
      searchFieldKey: const ValueKey('all-search-field'),
      input: _input,
      hint: '搜索记录、安排和记忆',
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
        padding: context.zhixin.space.pageInsets(top: context.zhixin.space.xs),
        child: _query.isEmpty
            ? const EmptyCard(
                icon: FLucideIcons.search,
                title: '输入要查找的文字',
                description: '输入题号、公式或关键词，查找讨论、题目、作答、材料原文、安排和记忆。',
              )
            : Column(
                key: ValueKey(_query),
                children: [
                  for (final range in SearchRange.values)
                    if (range != SearchRange.all) _results(range),
                ],
              ),
      ),
    );
  }
}
