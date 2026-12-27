import 'package:flutter/widgets.dart';

import '../../application/paged_result.dart';
import '../design/theme.dart';
import 'search_page_frame.dart';
import 'search_result_widgets.dart';
import 'search_state.dart';
import 'workspace_widgets.dart';

/// 查找结果区：把共用的 [SearchState] 画成骨架、失败说明、入口提示、空态与分页列表。
///
/// 结果行不再套卡片：单范围里直接用细线分隔各行，“全部”里每组先给组名与条数，
/// 最多显示前三条，超过时给“查看全部”。组内没有命中就不占位置；首查失败与空态
/// 仍沿用共用的状态分支。
class SearchResultsView<T> extends StatelessWidget {
  const SearchResultsView({
    super.key,
    required this.state,
    required this.controller,
    required this.entry,
    required this.empty,
    required this.itemBuilder,
    this.preview,
    this.notice,
    this.onRetry,
    this.loadingPadding,
    this.leading,
    this.trailing,
    this.onLoadMore,
    this.holdEmpty = false,
  });

  /// 查找的共用状态：结果、读取中、失败与分页都由它给出。
  final SearchState<T> state;
  final SearchPreview? preview;

  final ScrollController controller;

  /// 还没有条件或还没有第一页时的说明。
  final Widget entry;

  /// 有条件、已经读到结果但没有命中时的说明；条件由调用方在闭包里读取。
  final Widget Function(BuildContext context) empty;

  /// 一条结果的渲染；外面由这里套上细线分隔。
  final Widget Function(BuildContext context, T item, int index) itemBuilder;

  /// 这一次读取失败时的说明；第一页失败时放进结果区，翻页失败时只替换页尾。
  ///
  /// 没有业务说明时显示通用提示。
  final String? notice;

  /// 首读失败的重试入口。翻页失败只重试当前页。
  final VoidCallback? onRetry;

  /// 首查骨架的留白；为空时用页面级的左右留白。
  final EdgeInsetsGeometry? loadingPadding;

  /// 结果列表的首行附加说明，例如记忆查找的总数或默认条件说明。
  final Widget? leading;

  /// 结果列表末尾的附加说明，例如“按意思查找最多读取多少条”。
  final Widget? trailing;

  /// 继续读取下一页；为空时直接调用 [SearchState.loadMore]。
  final Future<void> Function()? onLoadMore;

  /// 有条件但没有命中时先不显示空态，等调用方另一步读完成。
  final bool holdEmpty;

  Future<void> _loadMore() => onLoadMore?.call() ?? state.loadMore();

  /// 一条结果上方是否要补一条细线；首条不加，避免列表顶端多一道横线。
  Widget _slice(
    BuildContext context,
    int index,
    Widget child, {
    required Color color,
  }) {
    if (index == 0) return child;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HairlineDivider(color: color),
        child,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    if (preview case final group?) {
      return _preview(context, theme, group);
    }
    return Column(
      children: [
        if (notice != null &&
            !state.isFailed &&
            !state.loadMoreFailed &&
            !state.loadingMore)
          Padding(
            padding: EdgeInsets.fromLTRB(
              theme.space.page,
              theme.space.sm,
              theme.space.page,
              0,
            ),
            child: InlineNotice(message: notice!, onRetry: onRetry),
          ),
        Expanded(
          // 首次结果就地出现，同范围刷新期间保留已有内容。
          child: FadeIn(
            trigger: (
              state.isLoading && state.page == null,
              state.isFailed && !state.refreshFailed,
              state.page == null,
              state.items.isEmpty,
            ),
            playOnInit: false,
            rise: false,
            child: _results(context, theme),
          ),
        ),
      ],
    );
  }

  /// “全部”里的一组：组名与条数、至多三条结果、超过时“查看全部”。
  ///
  /// 没有命中时整组让位，不画空组名；首查失败仍给说明与重试，读取超过等待时间才摆一行骨架。
  Widget _preview(
    BuildContext context,
    ZhixinTheme theme,
    SearchPreview group,
  ) {
    if (state.isFailed && !state.refreshFailed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SearchGroupHeading(title: group.range.label),
          InlineNotice(
            message: notice ?? searchFailureText,
            onRetry: onRetry ?? group.open,
          ),
        ],
      );
    }
    if (state.page == null) {
      if (state.isDebouncing) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: const DelayedListSkeleton(rows: 1),
      );
    }
    final items = state.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final total = state.page?.total;
    final count = total ?? items.length;
    final more = state.hasMore || (total != null && total > items.length);
    final shown = items.length.clamp(0, searchPreviewSize);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SearchGroupHeading(
          title:
              '${group.range.label} · ${more && total == null ? '$count+' : count}',
          action: more
              ? SectionLink(
                  key: ValueKey('search-view-all-${group.range.name}'),
                  label: '查看全部',
                  onPressed: group.open,
                )
              : null,
        ),
        for (var i = 0; i < shown; i++)
          _slice(
            context,
            i,
            itemBuilder(context, items[i], i),
            color: theme.colors.outlineVariant,
          ),
        if (state.refreshFailed)
          InlineNotice(
            message: notice ?? searchFailureText,
            onRetry: onRetry ?? group.open,
          ),
      ],
    );
  }

  Widget _results(BuildContext context, ZhixinTheme theme) {
    if (state.isFailed && !state.refreshFailed) {
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.sm),
        child: InlineNotice(
          message: notice ?? searchFailureText,
          onRetry: onRetry,
        ),
      );
    }
    if (state.page == null) {
      if (state.isDebouncing) return const SizedBox.shrink();
      if (state.isLoading) {
        return SingleChildScrollView(
          padding:
              loadingPadding ?? theme.space.pageInsets(top: theme.space.xs),
          child: const DelayedListSkeleton(rows: 3),
        );
      }
      // 入口提示仍是整块空态卡；列表没有命中时用一句说明，不再套卡片。
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.xs),
        child: entry,
      );
    }
    if (state.items.isEmpty) {
      // 同一条件刷新时等本次读取结束再判断空态。
      if (state.isLoading || holdEmpty) return const SizedBox.shrink();
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.xs),
        child: empty(context),
      );
    }

    final items = state.items;
    // 结果不足一页时不写“已经到最后一条”，免得刚查完就多一行结束语。
    final showEnd = !state.hasMore && items.length >= kSearchPageSize;
    final hasFooter = state.refreshFailed || state.hasMore || showEnd;
    final extras =
        (leading == null ? 0 : 1) +
        (hasFooter ? 1 : 0) +
        (trailing == null ? 0 : 1);
    return AutoLoadMore(
      enabled: state.canLoadMore && !state.loadMoreFailed,
      onLoadMore: _loadMore,
      child: ListView.builder(
        controller: controller,
        dragStartBehavior: pageDragStartBehavior,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: theme.space.pageInsets(
          top: theme.space.xs,
          bottom: theme.space.xl,
        ),
        itemCount: items.length + extras,
        itemBuilder: (context, index) {
          var cursor = index;
          if (leading != null) {
            if (cursor == 0) return leading!;
            cursor -= 1;
          }
          if (cursor < items.length) {
            return _slice(
              context,
              cursor,
              itemBuilder(context, items[cursor], cursor),
              color: theme.colors.outlineVariant,
            );
          }
          cursor -= items.length;
          if (hasFooter && cursor == 0) {
            if (state.refreshFailed) {
              return InlineNotice(
                message: notice ?? searchFailureText,
                onRetry: onRetry,
              );
            }
            if (state.loadMoreFailed) {
              return InlineNotice(
                message: notice ?? searchPageFailureText,
                onRetry: _loadMore,
              );
            }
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
          return trailing!;
        },
      ),
    );
  }
}
