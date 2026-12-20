import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/plan_search.dart';
import '../../application/plan_service.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/plan_due.dart';
import '../shared/failure_feedback.dart';
import '../shared/goal_picker.dart';
import '../shared/live_view.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';
import 'navigation.dart';
import 'plan_actions.dart';
import 'plan_rows.dart';
import 'question_capture_button.dart';

/// 事项详情入口：按编号找到一条事项，立即打开它的操作面板。
///
/// 目标与事项已并入学习库与“全部事项”，这一页不再承担底栏栏目或列表；它只保留
/// 从今天、讨论、查找与学习统计推入一条事项时的详情行为：先读当前概览，在已读
/// 数据里找这条事项，找不到再按编号补读；查不到与读失败分开处理，后者就地说明
/// 并给出重试。面板收起之后留在本页，可再次打开操作面板或返回。
class PlanPage extends StatefulWidget {
  const PlanPage.detail({
    super.key,
    required String itemId,
    this.watchOverview,
    this.itemById,
  }) : initialItemId = itemId;

  /// 详情页要展开的事项。
  final String? initialItemId;

  final Stream<PlanOverview> Function(PlanFilter filter)? watchOverview;

  /// 按编号补读一条事项；为空时走应用根里的安排服务，测试可以换一份。
  final Future<PlanItem?> Function(String id)? itemById;

  @override
  State<PlanPage> createState() => _PlanPageState();
}

class _PlanPageState extends State<PlanPage> with FailureReporting<PlanPage> {
  Stream<PlanOverview>? _stream;
  String? _error;

  /// 当前这条事项；查不到时为空，[_resolved] 为真表示已经找过。
  PlanItem? _item;
  bool _resolved = false;

  /// 详情入口补读事项失败时的说明；为空表示没有失败。
  String? _openFailure;
  bool _openedInitial = false;
  bool _refreshingItem = false;
  bool _telemetryRecorded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_telemetryRecorded) {
      _telemetryRecorded = true;
      AppScope.of(context).recordTelemetryFeature('review_plan');
    }
    _stream ??= _watchOverview();
  }

  Stream<PlanOverview> _watchOverview() {
    final watch = widget.watchOverview;
    if (watch != null) return watch(PlanFilter.none);
    return AppScope.of(context).study.plan
        .watchOverview(filter: PlanFilter.none);
  }

  /// 首读失败后的重试：换一条订阅，说明先收起。
  void _reload() {
    if (!mounted) return;
    setState(() {
      _stream = _watchOverview();
      _error = null;
    });
  }

  void _onOverview(PlanOverview overview) {
    _error = null;
    // 事项编辑之后概览会带来新的标题、截止与状态，这里跟着换掉。
    final found = _itemIn(overview, widget.initialItemId);
    if (found != null) {
      _item = found;
    } else if (_resolved && widget.initialItemId != null) {
      // 完成、暂缓或删除之后事项可能离开未完成概览；按编号补读一次，
      // 让详情显示新状态而不是继续停在旧对象上。
      unawaited(_refreshItem(overview));
    }
    unawaited(_openInitial(overview));
  }

  Future<void> _refreshItem(PlanOverview overview) async {
    if (_refreshingItem) return;
    _refreshingItem = true;
    try {
      final item = await _itemById(overview, widget.initialItemId!);
      if (!mounted) return;
      setState(() {
        _item = item;
        _resolved = true;
      });
    } catch (_) {
      // 补读失败时保留已经显示的详情，下一次概览到达再试。
    } finally {
      _refreshingItem = false;
    }
  }

  void _onReadError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取事项',
    kind: 'plan_read',
    next: '可以在页面内重试',
    show: (message) => _error = message,
  );

  PlanItem? _itemIn(PlanOverview overview, String? id) {
    if (id == null) return null;
    for (final item in overview.items) {
      if (item.id == id) return item;
    }
    return null;
  }

  /// 详情入口：先在这一份数据里找，找不到再补读一条。
  ///
  /// 查不到与读失败分开处理：查不到（例如已完成列表里的旧编号）保持现状、不打开
  /// 任何操作面板；读失败时记下说明，在详情页里就地显示，不再静默。
  Future<void> _openInitial(PlanOverview overview) async {
    final itemId = widget.initialItemId;
    if (itemId == null || _openedInitial) return;
    _openedInitial = true;
    final PlanItem? item;
    try {
      item = await _itemById(overview, itemId);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '读取事项详情',
        kind: 'plan_item_detail_read',
        kept: '事项与学习记录没有改动',
        next: retryNext,
      );
      setState(() => _openFailure = message);
      return;
    }
    if (!mounted) return;
    setState(() {
      _item = item;
      _resolved = true;
    });
    if (item == null) return;
    await _actions(overview).openItem(item);
  }

  /// 补读失败之后重试：重新走一遍详情入口，已经读到的说明先收起。
  void _retryOpenInitial(PlanOverview overview) {
    setState(() {
      _openedInitial = false;
      _openFailure = null;
    });
    unawaited(_openInitial(overview));
  }

  /// 已完成列表里可能读到的事项目前不在这一份数据里：先查已读到的，再补读。
  ///
  /// 补读的失败向上抛给 [_openInitial]，由它转成说明；这里不把失败吞成“查不到”。
  Future<PlanItem?> _itemById(PlanOverview overview, String id) async {
    final found = _itemIn(overview, id);
    if (found != null) return found;
    return (widget.itemById ?? AppScope.of(context).study.plan.itemById)(id);
  }

  /// 页面的写入动作；每次重建换一份，面板按需调用。
  PlanActions _actions(PlanOverview overview) => PlanActions(
    context: context,
    week: overview,
    goalName: (goalId) => goalNameOf(overview.goals, goalId),
    openStudy: openPlanItem,
    redo: (context, item) {
      final questionId = item.questionId;
      if (questionId == null) return Future.value();
      return openLearning(
        context,
        questionId,
        planItemId: item.id,
        reviewMode: true,
        startRedo: true,
      );
    },
    captureForItem: (context, item) => captureQuestion(
      context,
      planItemId: item.id,
      onOpenLearning: (id) => openLearning(context, id, planItemId: item.id),
    ),
    openDiscussion: openDiscussion,
    startReview: (goal) async {
      final ids = await AppScope.of(context).chat.learning
          .activeReviewIds(goalId: goal.id);
      if (!mounted) return;
      if (ids.isEmpty) {
        showToast(context, '这个目标下还没有可抽查的题目。');
        return;
      }
      await openReviewRound(context, ids);
    },
  );

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      header: const ZhixinHeader(title: Text('事项'), showBack: true),
      child: _stream == null
          ? _loading(theme)
          : LiveView<PlanOverview>(
              stream: _stream,
              onData: _onOverview,
              onError: _onReadError,
              builder: (context, overview, loading) {
                return FadeIn(
                  trigger: (loading, overview != null),
                  playOnInit: false,
                  rise: false,
                  child: overview != null
                      ? _loaded(context, theme, overview)
                      : _error == null && loading
                      ? _loading(theme)
                      : _errorNotice(theme),
                );
              },
            ),
    );
  }

  Widget _loading(ZhixinTheme theme) => Builder(
    builder: (context) => ListView(
      padding: theme.space.scrollInsets(context, top: theme.space.xs),
      children: const [ListSkeleton(rows: 3)],
    ),
  );

  Widget _errorNotice(ZhixinTheme theme) => Builder(
    builder: (context) => ListView(
      padding: theme.space.scrollInsets(context, top: theme.space.xs),
      children: [
        InlineNotice(message: _error ?? '事项读取失败，请刷新本机数据后重试。', onRetry: _reload),
      ],
    ),
  );

  Widget _loaded(
    BuildContext context,
    ZhixinTheme theme,
    PlanOverview overview,
  ) {
    final actions = _actions(overview);
    final now = AppScope.of(context).timePolicy.now;
    return ListView(
      padding: theme.space.scrollInsets(
        context,
        top: theme.space.xs,
        bottom: theme.space.section,
      ),
      children: [
        if (_openFailure case final message?) ...[
          InlineNotice(
            message: message,
            onRetry: () => _retryOpenInitial(overview),
          ),
          SizedBox(height: theme.space.md),
        ],
        if (_error case final message?) ...[
          InlineNotice(message: message, onRetry: _reload),
          SizedBox(height: theme.space.md),
        ],
        if (_item case final item?)
          _itemDetail(theme, item, actions, now)
        else if (_resolved)
          const EmptyCard(
            icon: FLucideIcons.listChecks,
            title: '没有找到这项事项',
            description: '它可能已经被删除，返回上一页查看其他事项。',
          )
        else
          const ListSkeleton(rows: 2),
      ],
    );
  }

  /// 事项摘要：标题、状态、目标、截止与说明；面板收起之后从这里再次打开。
  Widget _itemDetail(
    ZhixinTheme theme,
    PlanItem item,
    PlanActions actions,
    DateTime now,
  ) {
    final overdue = item.open && planItemOverdue(item.dueAt, now);
    final due = planDueText(item.dueAt, now);
    final meta = [
      item.status.label,
      if (item.goalId != null) actions.goalName(item.goalId),
      if (item.estimatedMinutes != null) '预计 ${item.estimatedMinutes} 分钟',
      if (due.label.isNotEmpty) '截止 ${due.label}${overdue ? '（已过期）' : ''}',
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          item.title,
          style: theme.text.headlineSmall.copyWith(
            fontSize: 22,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(meta, style: planMetaStyle(theme)),
        if (item.note.trim().isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(item.note.trim(), style: theme.text.bodyLarge),
        ],
        const SizedBox(height: 24),
        forui.FButton(
          key: const ValueKey('plan-detail-actions'),
          variant: forui.FButtonVariant.secondary,
          mainAxisSize: MainAxisSize.min,
          onPress: () => actions.openItem(item),
          prefix: const Icon(FLucideIcons.ellipsis),
          child: const Text('更多操作'),
        ),
      ],
    );
  }
}
