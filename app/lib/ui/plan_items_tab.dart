import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../app_scope.dart';
import '../application/plan_search.dart';
import '../application/plan_service.dart';
import '../domain/models/study.dart';
import '../domain/rules/plan_due.dart';
import 'copy.dart';
import 'format.dart';
import 'live_view.dart';
import 'plan_actions.dart';
import 'workspace_widgets.dart';
import 'zhixin_list_actions.dart';
import 'zhixin_menu.dart';

/// 骨架卡的四周留白取 space.md。
const _skeletonPadding = 12.0;

/// 安排页的事项页签：未完成的事项与按页展开的已完成事项。
class PlanItemsTab extends StatefulWidget {
  const PlanItemsTab({
    super.key,
    required this.week,
    required this.actions,
    required this.visible,
    this.controller,
    this.filter = PlanFilter.none,
    this.onClearFilter,
  });

  final PlanOverview week;

  final PlanActions actions;

  /// 这个页签是不是当前页签；不可见时不续读下一页。
  final bool visible;

  /// 这个页签自己的滚动控制器；页面把它交给 `TabScaffold`，状态栏点击回顶因此
  /// 只作用于当前页签。
  final ScrollController? controller;

  /// 目标归属、状态与截止日期；未完成的列表已由服务按这份条件读回，已完成
  /// 事项的分页与总数也按同一份条件算。
  final PlanFilter filter;

  /// 清除筛选；筛选之后一条都没有时，空态里给出这个出口。
  final VoidCallback? onClearFilter;

  @override
  State<PlanItemsTab> createState() => _PlanItemsTabState();
}

class _PlanItemsTabState extends State<PlanItemsTab> {
  /// 已完成事项第一页的订阅；收起时置空，`LiveView` 随之退订。
  Stream<List<PlanItem>>? _doneStream;

  /// 第一页；订阅每带回一页就换掉这一份，界面由 `LiveView` 的 builder 重建。
  List<PlanItem> _doneFirst = const [];

  /// 继续读取的页：按完成时间接着往后，去重之后接在第一页后面。
  List<PlanItem> _doneOlder = const [];

  bool _doneExpanded = false;

  /// 正在读下一页；第一页的读取状态由 `LiveView` 的 loading 给出。
  bool _loadingDone = false;

  /// 列表底部有重试入口：第一页读取失败，或续读下一页失败。
  bool _doneLoadFailed = false;

  /// 失败的是第一页：重试要换一条订阅重读，而不是接着往下翻。
  bool _doneFirstFailed = false;

  bool _doneLoadScheduled = false;
  static const int _donePageSize = 30;

  /// 已完成事项第一页之外的续读请求序号：重读与继续读取共用，晚到的结果按它丢弃。
  int _doneOlderRequest = 0;

  /// 屏幕上已经读到的已完成事项：第一页在前，继续读取的页去重之后接在后面。
  List<PlanItem> get _doneItems {
    if (_doneOlder.isEmpty) return _doneFirst;
    final seen = {for (final item in _doneFirst) item.id};
    return [
      ..._doneFirst,
      for (final item in _doneOlder)
        if (seen.add(item.id)) item,
    ];
  }

  /// 还没读到的已完成事项数量由安排页的总数决定，写入之后跟着一起更新。
  bool get _hasMoreDone => _doneItems.length < widget.week.doneItemCount;

  bool get _canLoadMoreDone =>
      widget.visible &&
      _doneExpanded &&
      _hasMoreDone &&
      !_loadingDone &&
      !_doneLoadFailed;

  /// 展开或收起已完成事项；展开时给出订阅，收起时撤掉，已经读出的内容留着。
  void _toggleDone() {
    if (_loadingDone) return;
    if (_doneExpanded) {
      // 已经读出的内容留到收起动画结束，下次展开再重新订阅第一页。
      setState(() {
        _doneExpanded = false;
        _doneStream = null;
        _doneOlder = const [];
        _doneLoadFailed = false;
        _doneFirstFailed = false;
      });
      return;
    }
    setState(() {
      _doneExpanded = true;
      _doneOlder = const [];
      _doneLoadFailed = false;
      _doneFirstFailed = false;
      _doneStream = _watchDone();
    });
  }

  /// 按当前筛选读已完成事项的第一页。
  Stream<List<PlanItem>> _watchDone() =>
      AppScope.of(context).study.plan
          .watchDoneItems(limit: _donePageSize, filter: widget.filter);

  /// 筛选变了：已完成事项按新条件重读。
  ///
  /// 筛到“已完成”时这一页要看的就是已完成列表，直接展开；别的条件下已经展开
  /// 的，按新条件重读当前这一页，收起的保持收起。
  @override
  void didUpdateWidget(covariant PlanItemsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter == widget.filter) return;
    final showDone = widget.filter.status == PlanItemStatus.done;
    if (!showDone && !_doneExpanded) return;
    setState(() {
      if (showDone) _doneExpanded = true;
      _doneOlder = const [];
      _doneLoadFailed = false;
      _doneFirstFailed = false;
      _doneStream = _watchDone();
    });
  }

  /// 第一页回来了：换掉屏幕上的一屏，写入之后的重读也走这里。
  ///
  /// 已经读过下一页时，续读页也要跟着重读：第一页之外的边界随完成状态变化而
  /// 移动，只换第一页会让已经恢复的事项留在已完成列表里。
  void _onDoneFirst(List<PlanItem> page) {
    _doneFirst = page;
    _doneLoadFailed = false;
    _doneFirstFailed = false;
    if (_doneOlder.isNotEmpty) unawaited(_reloadDoneOlder());
  }

  /// 按当前第一页重读已经读过的下一页，条数与之前读到的相同。
  Future<void> _reloadDoneOlder() async {
    final count = _doneOlder.length;
    if (count == 0) return;
    final request = ++_doneOlderRequest;
    final offset = _doneFirst.length;
    try {
      final page = await AppScope.of(context).study.plan
          .doneItems(limit: count, offset: offset, filter: widget.filter);
      if (!mounted || request != _doneOlderRequest) return;
      setState(() {
        _doneOlder = page;
        _loadingDone = false;
      });
    } catch (_) {
      // 续读页重读失败不打扰已经显示的第一页；下一次写入或用户点读取更多时再试。
    }
  }

  /// 第一页读取失败：已经读出的内容保持不变，列表底部留重试入口。
  void _onDoneError(Object error, StackTrace stack) {
    if (!mounted) return;
    setState(() {
      _doneLoadFailed = true;
      _doneFirstFailed = true;
    });
    _reportFailure(
      error,
      stack,
      action: '读取已完成事项',
      kind: 'plan_done_read',
      kept: '已经读出的内容保持不变',
      next: '可以在列表底部重试',
    );
  }

  /// 继续读取已完成的下一页；已经读到的内容保持不变，失败时留下重试入口。
  Future<void> _loadMoreDone() async {
    if (_loadingDone || !_hasMoreDone) return;
    // 起点按已经读到的行数算，不用屏幕上去重后的条数：去重会让起点偏小。
    final offset = _doneFirst.length + _doneOlder.length;
    final request = ++_doneOlderRequest;
    setState(() {
      _loadingDone = true;
      _doneLoadFailed = false;
    });
    try {
      final page = await AppScope.of(context).study.plan.doneItems(
        limit: _donePageSize,
        offset: offset,
        filter: widget.filter,
      );
      if (!mounted) return;
      if (request != _doneOlderRequest) {
        // 期间第一页被写入触发了续读页重读，这一页的结果已经过时。
        setState(() => _loadingDone = false);
        return;
      }
      setState(() {
        _doneOlder = [..._doneOlder, ...page];
        _loadingDone = false;
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _loadingDone = false;
        _doneLoadFailed = true;
        _doneFirstFailed = false;
      });
      _reportFailure(
        error,
        stack,
        action: '读取已完成事项',
        kind: 'plan_done_read',
        kept: '已经读出的内容保持不变',
        next: '可以在列表底部重试',
      );
    }
  }

  /// 读取失败之后重试：第一页失败时换一条订阅，否则继续读下一页。
  void _retryDone() {
    if (_doneFirstFailed) {
      setState(() {
        _doneLoadFailed = false;
        _doneFirstFailed = false;
        _doneStream = _watchDone();
      });
    } else {
      _loadMoreDone();
    }
  }

  /// 事项页签滚到距底部一屏以内时续读，收起列表或刷新后丢弃已排队的请求。
  bool _onItemsScroll(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (notification.depth != 0 ||
        (notification is! ScrollUpdateNotification &&
            notification is! OverscrollNotification) ||
        metrics.extentAfter > metrics.viewportDimension ||
        _doneLoadScheduled ||
        !_canLoadMoreDone) {
      return false;
    }
    final loaded = _doneItems.length;
    _doneLoadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _doneLoadScheduled = false;
      if (mounted && _canLoadMoreDone && loaded == _doneItems.length) {
        _loadMoreDone();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
    return false;
  }

  /// 本地写入失败交给页面统一提示；异常本身进本机诊断记录。
  void _reportFailure(
    Object error,
    StackTrace stack, {
    required String action,
    required String kind,
    String? kept,
    String? next,
  }) {
    widget.actions.onReportFailure(
      error,
      stack,
      action: action,
      kind: kind,
      kept: kept,
      next: next,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return LiveView<List<PlanItem>>(
      stream: _doneStream,
      onData: _onDoneFirst,
      onError: _onDoneError,
      builder: (context, _, firstLoading) => AutoLoadMore(
        // 展开已完成之后，列表不够长、滚不到底时也接着读下一页；第一页还在读时
        // 先不排续读，读取失败之后也不再自动重试，交给卡外的重试入口。
        enabled: _canLoadMoreDone && !firstLoading,
        onLoadMore: _loadMoreDone,
        child: NotificationListener<ScrollNotification>(
          onNotification: _onItemsScroll,
          child: CustomScrollView(
            key: const PageStorageKey<String>('plan-tab-1'),
            controller: widget.controller,
            slivers: [
              SliverPadding(
                // 左右边距由页面在每一页的外层给出，页签整幅滑进滑出；这里只留上下的间隔。
                padding: EdgeInsets.only(
                  top: theme.space.xs,
                  bottom:
                      theme.space.section +
                      MediaQuery.paddingOf(context).bottom,
                ),
                sliver: SliverMainAxisGroup(
                  slivers: _slivers(theme, firstLoading: firstLoading),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _slivers(ZhixinTheme theme, {required bool firstLoading}) {
    final week = widget.week;
    final filtered = widget.filter.isActive;
    final dividerIndent = theme.space.lg + 36 + theme.space.md;
    final header = <Widget>[
      SectionHeading(
        first: true,
        title: planItemName,
        subtitle: filtered ? '只列出符合筛选的事项，已完成的同样适用' : '默认列出未完成的事项，已完成的按页查看',
        action: SectionLink(
          label: '新建',
          icon: FLucideIcons.plus,
          onPressed: () => widget.actions.addItem(),
        ),
      ),
      if (week.items.isEmpty && week.doneItemCount == 0)
        filtered
            ? EmptyCard(
                icon: FLucideIcons.filterX,
                title: '没有符合筛选的事项',
                description: '可以调整筛选条件，或清除筛选。',
                action: forui.FButton(
                  variant: forui.FButtonVariant.outline,
                  mainAxisSize: MainAxisSize.min,
                  onPress: widget.onClearFilter,
                  child: const Text('清除筛选'),
                ),
              )
            : const EmptyCard(
                icon: FLucideIcons.listChecks,
                title: emptyPlanItems,
                description: '接受讨论中的下一步建议，或直接新建一项。',
              ),
      if (week.items.isEmpty && week.doneItemCount > 0 && !filtered)
        EmptyCard(
          icon: FLucideIcons.circleCheck,
          title: emptyPlanItemsNoneOpen,
          description: '已完成的 ${week.doneItemCount} 项可以展开查看。',
        ),
    ];
    return [
      SliverList.builder(
        itemCount: header.length,
        itemBuilder: (context, index) => header[index],
      ),
      if (week.items.isNotEmpty)
        SliverGroupCard(
          itemCount: week.items.length,
          dividerIndent: dividerIndent,
          itemBuilder: (context, index) => _itemRow(theme, week.items[index]),
        ),
      if (week.doneItemCount > 0)
        ..._doneSection(theme, firstLoading: firstLoading),
    ];
  }

  /// 已完成事项：一个展开入口，展开之后按页追加。
  ///
  /// 筛到“已完成”时这一页要看的正是它，不再摆展开入口，直接列出。
  List<Widget> _doneSection(ZhixinTheme theme, {required bool firstLoading}) {
    final week = widget.week;
    final forced = widget.filter.status == PlanItemStatus.done;
    final items = _doneItems;
    final loadingFooter = firstLoading || _loadingDone;
    final dividerIndent = theme.space.lg + 36 + theme.space.md;
    return [
      if (!forced)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(top: theme.space.sm),
            child: Center(
              child: forui.FButton(
                variant: forui.FButtonVariant.ghost,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: _loadingDone ? null : _toggleDone,
                suffix: AnimatedRotation(
                  turns: _doneExpanded ? 0.5 : 0,
                  duration: context.motionOf(theme.motion.fast),
                  curve: theme.motion.move,
                  child: const Icon(FLucideIcons.chevronDown),
                ),
                child: Text(
                  _doneExpanded ? '收起已完成' : '显示已完成（${week.doneItemCount}）',
                ),
              ),
            ),
          ),
        ),
      ExpandReveal.sliver(
        key: const ValueKey('done-items'),
        visible: forced || _doneExpanded,
        child: SliverMainAxisGroup(
          slivers: [
            const SliverToBoxAdapter(
              child: SectionHeading(title: '已完成', subtitle: '按完成时间从近到远'),
            ),
            if (items.isNotEmpty)
              SliverGroupCard(
                itemCount: items.length,
                dividerIndent: dividerIndent,
                itemBuilder: (context, index) => _itemRow(theme, items[index]),
              ),
            if (loadingFooter)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(_skeletonPadding),
                  child: ListSkeleton(rows: 1, rowHeight: 64),
                ),
              ),
            // 读取下一页失败时已经读出的内容保持不变，这里留一个卡外的重试入口。
            if (_doneLoadFailed)
              SliverToBoxAdapter(
                child: LoadMoreFooter(
                  label: _doneFirstFailed ? '重试读取已完成事项' : '重试读取更早的已完成事项',
                  loading: false,
                  onPressed: _retryDone,
                ),
              ),
          ],
        ),
      ),
    ];
  }

  Widget _itemRow(ZhixinTheme theme, PlanItem item) {
    final note = item.note?.trim();
    final overdue =
        item.open &&
        planItemOverdue(item.dueAt, AppScope.of(context).timePolicy.now);
    return ZhixinInteractiveRow(
      rowKey: ValueKey('plan-item-row-${item.id}'),
      clipRadius: BorderRadius.zero,
      previewTitle: item.title,
      previewSubtitle: note != null && note.isNotEmpty
          ? note
          : (item.isStudyStep
                ? '系统学习第 ${item.seq ?? 1} 步'
                : widget.actions.goalName(item.goalId)),
      leadingSwipe: ZhixinSwipeAction(
        label: item.done ? '恢复待办' : (item.isStudyStep ? '完成这一步' : '完成'),
        icon: item.done ? FLucideIcons.rotateCcw : FLucideIcons.circleCheck,
        onTriggered: () => widget.actions.setStatus(
          item,
          item.done ? PlanItemStatus.todo : PlanItemStatus.done,
        ),
      ),
      trailingSwipe: item.isStudyStep
          ? ZhixinSwipeAction(
              label: item.status == PlanItemStatus.deferred ? '恢复待办' : '暂缓',
              icon: FLucideIcons.clock,
              backgroundColor: theme.colors.onSurfaceVariant,
              onTriggered: () => widget.actions.setStatus(
                item,
                item.status == PlanItemStatus.deferred
                    ? PlanItemStatus.todo
                    : PlanItemStatus.deferred,
              ),
            )
          : ZhixinSwipeAction(
              label: '删除',
              icon: FLucideIcons.trash2,
              destructive: true,
              onTriggered: () => widget.actions.deleteItem(item),
            ),
      contextActions: [
        if (!item.done)
          ZhixinContextAction(
            label: item.isStudyStep ? '完成这一步' : '完成事项',
            icon: FLucideIcons.circleCheck,
            onSelected: () =>
                widget.actions.setStatus(item, PlanItemStatus.done),
          ),
        if (item.status != PlanItemStatus.todo)
          ZhixinContextAction(
            label: '恢复待办',
            icon: FLucideIcons.rotateCcw,
            onSelected: () =>
                widget.actions.setStatus(item, PlanItemStatus.todo),
          ),
        if (item.status != PlanItemStatus.deferred)
          ZhixinContextAction(
            label: '暂缓',
            icon: FLucideIcons.clock,
            onSelected: () =>
                widget.actions.setStatus(item, PlanItemStatus.deferred),
          ),
        if (!item.isStudyStep)
          ZhixinContextAction(
            label: '编辑事项',
            icon: FLucideIcons.pencil,
            onSelected: () => widget.actions.editItem(item),
          ),
        if (!item.isStudyStep)
          ZhixinContextAction(
            label: '删除事项',
            icon: FLucideIcons.trash2,
            destructive: true,
            onSelected: () => widget.actions.deleteItem(item),
          ),
      ],
      child: GroupRow(
        leading: LeadingIcon(
          item.done
              ? FLucideIcons.circleCheck
              : item.isStudyStep
              ? FLucideIcons.route
              : FLucideIcons.circlePlay,
          tone: item.done || item.status == PlanItemStatus.deferred
              ? TagTone.muted
              : item.priority > 0
              ? TagTone.attention
              : TagTone.accent,
        ),
        title: item.title,
        titleWidget: Text(item.title),
        subtitleWidget: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TagRow(
              children: [
                StatusTag(
                  item.status.label,
                  tone: item.open ? TagTone.accent : TagTone.muted,
                ),
                if (item.priority == 2)
                  const StatusTag('最高优先', tone: TagTone.attention)
                else if (item.priority == 1)
                  const StatusTag('优先', tone: TagTone.attention),
                if (item.dueAt != null)
                  StatusTag(
                    '截止 ${dateText(item.dueAt)}',
                    icon: FLucideIcons.calendar,
                    tone: overdue ? TagTone.attention : TagTone.neutral,
                  ),
                if (item.estMinutes != null)
                  StatusTag('约 ${item.estMinutes} 分钟', tone: TagTone.muted),
              ],
            ),
            SizedBox(height: theme.space.xs),
            Text(
              [
                item.isStudyStep
                    ? '系统学习第 ${item.seq ?? 1} 步'
                    : widget.actions.goalName(item.goalId),
                if (item.pageLabel.isNotEmpty) item.pageLabel,
              ].join('，'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (note != null && note.isNotEmpty)
              Text(
                note,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
          ],
        ),
        onPress: () => widget.actions.openItem(item),
        suffix: moreMenu(
          itemsBuilder: () => [
            if (!item.done)
              ZhixinMenuItem(
                label: item.isStudyStep ? '完成这一步' : '完成事项',
                onSelected: () =>
                    widget.actions.setStatus(item, PlanItemStatus.done),
              ),
            if (item.status != PlanItemStatus.todo)
              ZhixinMenuItem(
                label: '恢复待办',
                onSelected: () =>
                    widget.actions.setStatus(item, PlanItemStatus.todo),
              ),
            if (item.status != PlanItemStatus.deferred)
              ZhixinMenuItem(
                label: '暂缓',
                onSelected: () =>
                    widget.actions.setStatus(item, PlanItemStatus.deferred),
              ),
            if (item.priority != 1)
              ZhixinMenuItem(
                label: '设为优先',
                onSelected: () => widget.actions.setPriority(item, 1),
              ),
            if (item.priority != 2)
              ZhixinMenuItem(
                label: '设为最高优先',
                onSelected: () => widget.actions.setPriority(item, 2),
              ),
            if (item.priority != 0)
              ZhixinMenuItem(
                label: '取消优先',
                onSelected: () => widget.actions.setPriority(item, 0),
              ),
            if (!item.isStudyStep)
              ZhixinMenuItem(
                label: '编辑事项',
                onSelected: () => widget.actions.editItem(item),
              ),
            if (!item.isStudyStep)
              ZhixinMenuItem(
                label: '删除事项',
                onSelected: () => widget.actions.deleteItem(item),
              ),
          ],
        ),
      ),
    );
  }
}
