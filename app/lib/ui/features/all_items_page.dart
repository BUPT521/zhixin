import 'dart:async';

import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/plan_search.dart';
import '../../application/plan_service.dart';
import '../../domain/models/study.dart';
import '../design/theme.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import '../shared/goal_picker.dart';
import '../shared/live_view.dart';
import '../shared/workspace_widgets.dart';
import 'navigation.dart';
import 'plan_actions.dart';
import 'plan_items_tab.dart';
import 'question_capture_button.dart';

/// 全部事项页：从今天的“快到期的事项”右侧进入，按截止日期分五组列出。
///
/// 数据是两份订阅合起来的一份：`watchOverview` 给未完成/已暂缓事项与目标，
/// `watchDoneItems` 给已完成事项（[PlanItemsTab] 只留最近 7 天完成的）。完成、
/// 恢复、编辑、删除与新建都走 [PlanActions]，确认与回执沿用同一条路径。
class AllItemsPage extends StatefulWidget {
  const AllItemsPage({super.key});

  @override
  State<AllItemsPage> createState() => _AllItemsPageState();
}

class _AllItemsData {
  const _AllItemsData({required this.overview, required this.doneItems});

  final PlanOverview overview;

  /// 已完成事项，按完成时间从近到远；只取最近一屏，最近 7 天都在里面。
  final List<PlanItem> doneItems;
}

class _AllItemsPageState extends State<AllItemsPage>
    with FailureReporting<AllItemsPage> {
  /// 已完成事项一次读这么多；最近 7 天的都在最前面。
  static const int _doneLimit = 200;

  Stream<_AllItemsData>? _stream;
  _AllItemsData? _data;
  String? _error;
  final ScrollController _scroll = ScrollController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _stream ??= _watch();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 把未完成与已完成两份订阅合成一条流；任意一份出错都交给 LiveView。
  Stream<_AllItemsData> _watch() {
    final plan = AppScope.of(context).study.plan;
    PlanOverview? overview;
    List<PlanItem>? doneItems;
    final subscriptions = <StreamSubscription<Object?>>[];
    late final StreamController<_AllItemsData> controller;
    var closed = false;

    void fail(Object error, StackTrace stack) {
      if (!closed) controller.addError(error, stack);
    }

    void emit() {
      if (closed || overview == null || doneItems == null) return;
      controller.add(_AllItemsData(overview: overview!, doneItems: doneItems!));
    }

    controller = StreamController<_AllItemsData>(
      onListen: () {
        subscriptions.add(
          plan.watchOverview(filter: PlanFilter.none).listen((data) {
            overview = data;
            emit();
          }, onError: fail),
        );
        subscriptions.add(
          plan
              .watchDoneItems(limit: _doneLimit, filter: PlanFilter.none)
              .listen((data) {
                doneItems = data;
                emit();
              }, onError: fail),
        );
      },
      onCancel: () async {
        closed = true;
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        subscriptions.clear();
      },
    );
    return controller.stream;
  }

  void _onData(_AllItemsData data) {
    _data = data;
    _error = null;
  }

  void _onReadError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取全部事项',
    kind: 'all_items_read',
    kept: '已经读出的事项保持不变',
    next: '可以在页面内重试',
    show: (message) => _error = message,
  );

  void _reload() {
    if (!mounted) return;
    setState(() {
      _error = null;
      _stream = _watch();
    });
  }

  /// 页面写入动作；操作面板、完成与恢复都走这一份。
  PlanActions _actions(PlanOverview overview) {
    final goals = overview.goals;
    return PlanActions(
      context: context,
      week: overview,
      goalName: (goalId) => goalNameOf(goals, goalId),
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
  }

  Future<void> _addItem() async {
    final data = _data;
    if (data == null) return;
    await _actions(data.overview).addItem();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(
        title: const Text('全部事项'),
        showBack: true,
        actions: [
          ZhixinHeaderAction(
            key: const ValueKey('all-items-add-entry'),
            icon: FLucideIcons.plus,
            tooltip: '新建事项',
            onPressed: _addItem,
          ),
        ],
      ),
      child: LiveView<_AllItemsData>(
        stream: _stream,
        onData: _onData,
        onError: _onReadError,
        builder: (context, data, loading) {
          if (data == null) {
            return loading && _error == null
                ? _loading(context)
                : _errorView(context);
          }
          final overview = data.overview;
          final actions = _actions(overview);
          final now = AppScope.of(context).timePolicy.now;
          return Column(
            children: [
              if (_error case final message?)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    theme.space.page,
                    theme.space.xs + MediaQuery.paddingOf(context).top,
                    theme.space.page,
                    theme.space.xs,
                  ),
                  child: InlineNotice(message: message, onRetry: _reload),
                ),
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: _error != null,
                  child: PlanItemsTab(
                    overview: overview,
                    doneItems: data.doneItems,
                    actions: actions,
                    now: now,
                    controller: _scroll,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _loading(BuildContext context) {
    final theme = context.zhixin;
    return ListView(
      padding: theme.space.scrollInsets(context, top: theme.space.xs),
      children: const [ListSkeleton(rows: 4)],
    );
  }

  Widget _errorView(BuildContext context) {
    final theme = context.zhixin;
    return ListView(
      padding: theme.space.scrollInsets(context, top: theme.space.xs),
      children: [
        InlineNotice(message: _error ?? '全部事项读取失败，请重试。', onRetry: _reload),
      ],
    );
  }
}
