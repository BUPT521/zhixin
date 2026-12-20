import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/filter_condition_line.dart';
import 'search_page_frame.dart';
import 'search_results_view.dart';
import 'search_state.dart';

/// 把一个查找面板的当前状态同步给“全部”分组预览。
void publishSearchPreview<T>(
  SearchPreview? preview,
  SearchState<T> state, {
  bool? settled,
  bool? failed,
  int? count,
  bool? hasMore,
}) {
  if (preview == null) return;
  preview.status.update(
    settled: settled ?? (state.isFailed || state.page != null || !state.active),
    failed: failed ?? state.isFailed,
    count: count ?? (state.total ?? state.items.length),
    hasMore: hasMore ?? state.hasMore,
  );
}

/// 查找面板的共用外壳：单范围渲染页头、搜索框、筛选条件行与结果区，分组预览只画结果区。
class SearchPanelShell<T> extends StatelessWidget {
  const SearchPanelShell({
    super.key,
    required this.range,
    required this.searchFieldKey,
    required this.input,
    required this.hint,
    required this.scroll,
    required this.state,
    required this.onChanged,
    required this.onSubmitted,
    required this.onCleared,
    required this.entry,
    required this.empty,
    required this.itemBuilder,
    this.preview,
    this.notice,
    this.onRetry,
    this.filterButtonKey,
    this.filterTooltip = '筛选',
    this.filtersActive = false,
    this.filterSummary = '',
    this.onOpenFilter,
    this.onClearFilter,
    this.extraControls,
    this.banner,
    this.loadingPadding,
    this.leading,
    this.trailing,
    this.onLoadMore,
    this.holdEmpty = false,
    this.busy,
  });

  final SearchRange range;
  final Key searchFieldKey;
  final SearchInput input;
  final String hint;
  final ScrollController scroll;
  final SearchState<T> state;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onCleared;
  final Widget entry;
  final Widget Function(BuildContext context) empty;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;
  final SearchPreview? preview;
  final String? notice;
  final VoidCallback? onRetry;
  final Key? filterButtonKey;
  final String filterTooltip;
  final bool filtersActive;
  final String filterSummary;
  final Future<void> Function()? onOpenFilter;
  final VoidCallback? onClearFilter;
  final Widget? extraControls;
  final Widget? banner;
  final EdgeInsetsGeometry? loadingPadding;
  final Widget? leading;
  final Widget? trailing;
  final Future<void> Function()? onLoadMore;
  final bool holdEmpty;
  final bool? busy;

  Future<void> _openFilter() async {
    final open = onOpenFilter;
    if (open == null) return;
    input.focus.unfocus();
    await open();
  }

  Widget _buildResults() => SearchResultsView<T>(
    state: state,
    preview: preview,
    controller: scroll,
    notice: notice,
    onRetry: onRetry,
    loadingPadding: loadingPadding,
    leading: leading,
    trailing: trailing,
    onLoadMore: onLoadMore,
    holdEmpty: holdEmpty,
    entry: entry,
    empty: empty,
    itemBuilder: itemBuilder,
  );

  @override
  Widget build(BuildContext context) {
    final results = _buildResults();
    if (preview != null) return results;
    final clear = onClearFilter;
    final controls = filtersActive && filterSummary.isNotEmpty && clear != null
        ? FilterConditionLine(text: '当前筛选：$filterSummary', onClear: clear)
        : null;
    final combinedControls = switch ((controls, extraControls)) {
      (final Widget a, final Widget b) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [a, const SizedBox(height: 8), b],
      ),
      (final Widget a, null) => a,
      (null, final Widget b) => b,
      (null, null) => null,
    };
    return SearchPageFrame(
      range: range,
      actions: onOpenFilter == null
          ? const []
          : [
              SearchFilterButton(
                key: filterButtonKey,
                icon: FLucideIcons.listFilter,
                tooltip: filterTooltip,
                active: filtersActive,
                onPressed: _openFilter,
              ),
            ],
      searchFieldKey: searchFieldKey,
      input: input,
      hint: hint,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      onCleared: onCleared,
      scroll: scroll,
      controls: combinedControls,
      busy: busy ?? (state.isLoading && state.page != null),
      banner: banner,
      results: results,
    );
  }
}
