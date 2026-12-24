import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/zhixin_chip.dart';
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

/// 查找面板的共用外壳：单范围渲染页头、搜索框、筛选胶囊与结果区，分组预览只画结果区。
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
    this.filterLabel = '筛选',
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

  /// 筛选胶囊没有选条件时的文字；选过之后换成 [filterSummary]。
  final String filterLabel;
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
    return SearchPageFrame(
      range: range,
      filters: [
        if (onOpenFilter != null)
          ZhixinChip(
            key: filterButtonKey,
            label: filtersActive && filterSummary.isNotEmpty
                ? filterSummary
                : filterLabel,
            selected: filtersActive,
            menu: true,
            onPressed: _openFilter,
          ),
        if (filtersActive && clear != null)
          ZhixinChip(
            key: const ValueKey('search-filter-clear'),
            label: '清除',
            icon: FLucideIcons.x,
            semanticsLabel: '清除筛选',
            onPressed: clear,
          ),
      ],
      searchFieldKey: searchFieldKey,
      input: input,
      hint: hint,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      onCleared: onCleared,
      scroll: scroll,
      controls: extraControls,
      busy: busy ?? (state.isLoading && state.page != null),
      banner: banner,
      results: results,
    );
  }
}
