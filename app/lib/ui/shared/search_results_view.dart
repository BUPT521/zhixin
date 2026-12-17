import 'package:flutter/widgets.dart';

import '../../application/paged_result.dart';
import '../design/theme.dart';
import 'search_state.dart';
import 'search_page_frame.dart';
import 'workspace_widgets.dart';

/// 查找结果区：把共用的 [SearchState] 画成骨架、失败说明、入口提示、空态与分页列表。
///
/// 记录、安排与记忆三个查找页原先各写一遍这段状态分支：首查摆骨架，第一页失败
/// 把说明放在结果区，没有条件时给入口提示，有条件但没命中给出空态，结果按一页
/// 卡片排下来，底部是继续读取与“已经到最后一条”。规则相同，只有说明文字、行与
/// 列表首尾的附加说明不一样，因此把这些交给调用方，其余留在这里。
///
/// 结果区上方的翻页失败说明与整块内容的淡入也在这里：三页原先各写一份同样的
/// 说明条与 `FadeIn` 触发组合，[notice] 与 [onRetry] 是它们唯一要给的输入。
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
    this.dividerIndent = 0,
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

  /// 一条结果的渲染；外面由这里套上同一张卡片的切片与分隔线。
  final Widget Function(BuildContext context, T item, int index) itemBuilder;

  /// 这一次读取失败时的说明；第一页失败时放进结果区，翻页失败时留在列表上方。
  ///
  /// 为空时第一页失败只写一句通用说明，翻页失败不另外提示。
  final String? notice;

  /// 读取失败时的重试入口：第一页失败与翻页失败两处说明都用它；为空时只显示
  /// 说明。
  final VoidCallback? onRetry;

  /// 首查骨架的留白；为空时用页面级的左右留白。
  final EdgeInsetsGeometry? loadingPadding;

  /// 结果列表的首行附加说明，例如记忆查找的总数或默认条件说明。
  final Widget? leading;

  /// 结果列表末尾的附加说明，例如“按意思查找最多读取多少条”。
  final Widget? trailing;

  /// 行间分隔线的缩进；记录与安排的行前面有图标，记忆行没有。
  final double dividerIndent;

  /// 继续读取下一页；为空时直接调用 [SearchState.loadMore]。
  final Future<void> Function()? onLoadMore;

  /// 有条件但没有命中时先不显示空态，等调用方另一步读完成。
  final bool holdEmpty;

  Future<void> _loadMore() => onLoadMore?.call() ?? state.loadMore();

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    if (preview case final group?) {
      final count = state.items.length.clamp(0, searchPreviewSize);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeading(
            first: group.range == SearchRange.records,
            title: group.range.label,
            action: state.hasMore
                ? SectionLink(label: '查看全部', onPressed: group.open)
                : null,
          ),
          if (state.isFailed)
            InlineNotice(
              message: notice ?? '搜索失败',
              onRetry: onRetry ?? group.open,
            )
          else if (state.page == null)
            const ListSkeleton(rows: 1)
          else if (count == 0)
            Text(
              '没有匹配的${group.range.label}',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            )
          else
            for (var i = 0; i < count; i++)
              GroupCardSlice(
                index: i,
                count: count,
                dividerIndent: dividerIndent,
                child: itemBuilder(context, state.items[i], i),
              ),
        ],
      );
    }
    return Column(
      children: [
        // 翻页失败时结果仍在屏幕上，说明放在列表上方；第一页失败的说明进结果区，
        // 避免整页只剩一条说明和一个空列表。重试入口按调用方给的那一个，记忆
        // 查找页翻页失败时也能直接重查一次。
        if (notice != null && !state.isFailed)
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
          // 骨架、入口提示、空态与结果之间换内容时按高度展开并淡入；沿用的触发
          // 组合与三页原先各写的那一份一致。
          child: FadeIn(
            trigger: (
              state.isLoading && state.page == null,
              state.isFailed,
              state.page == null,
              state.items.isEmpty,
            ),
            playOnInit: false,
            child: _results(context, theme),
          ),
        ),
      ],
    );
  }

  Widget _results(BuildContext context, ZhixinTheme theme) {
    if (state.isFailed) {
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.sm),
        child: InlineNotice(
          message: notice ?? '查找没有完成，可以再试一次。',
          onRetry: onRetry,
        ),
      );
    }
    if (state.page == null) {
      if (state.isLoading) {
        return SingleChildScrollView(
          padding:
              loadingPadding ?? theme.space.pageInsets(top: theme.space.xs),
          child: const ListSkeleton(rows: 3),
        );
      }
      // 入口提示与“没有命中”都是整块空态卡，边距与列表里的空态卡一致：左右取
      // 页面留白，卡片本身再由 [EmptyCard] 套上列表项的圆角与底色。
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.xs),
        child: entry,
      );
    }
    if (state.items.isEmpty) {
      // 新的条件还在读时保留上一份结果，空态等这次读完再判断。
      if (state.isLoading || holdEmpty) return const SizedBox.shrink();
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.xs),
        child: empty(context),
      );
    }

    final items = state.items;
    // 结果不足一页时不写“已经到最后一条”，免得刚查完就多一行结束语。
    final showEnd = !state.hasMore && items.length >= kSearchPageSize;
    final hasFooter = state.hasMore || showEnd;
    final extras =
        (leading == null ? 0 : 1) +
        (hasFooter ? 1 : 0) +
        (trailing == null ? 0 : 1);
    return AutoLoadMore(
      enabled: state.canLoadMore,
      onLoadMore: _loadMore,
      child: ListView.builder(
        controller: controller,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: theme.space.pageInsets(top: theme.space.xs),
        itemCount: items.length + extras,
        itemBuilder: (context, index) {
          var cursor = index;
          if (leading != null) {
            if (cursor == 0) return leading!;
            cursor -= 1;
          }
          if (cursor < items.length) {
            return GroupCardSlice(
              index: cursor,
              count: items.length,
              dividerIndent: dividerIndent,
              child: itemBuilder(context, items[cursor], cursor),
            );
          }
          cursor -= items.length;
          if (hasFooter && cursor == 0) {
            // 自动读下一页由 AutoLoadMore 负责，这一行留给读取失败或不想等时点。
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
