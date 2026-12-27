import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/paged_result.dart';
import '../../application/plan_service.dart';
import '../../domain/models/study.dart';
import '../design/theme.dart';
import '../design/zhixin_sheet.dart';
import '../shared/failure_feedback.dart';
import '../shared/live_view.dart';
import '../shared/workspace_widgets.dart';
import 'navigation.dart';
import 'now_greeting.dart';
import 'now_widgets.dart';
import 'plan_actions.dart';

/// 从首页恢复一项安排。查看原题或材料时，返回仍停在这份列表中。
Future<void> showCompletedTodos(BuildContext context) async {
  final scope = AppScope.of(context);
  final epoch = scope.study.continueLast.dataEpoch;
  final restore = await showZhixinSheet<PlanItem>(
    context: context,
    title: '已完成的待办',
    builder: (_) => _CompletedTodos(plan: scope.study.plan),
  );
  if (restore == null ||
      !context.mounted ||
      AppScope.maybeOf(context) != scope ||
      epoch != scope.study.continueLast.dataEpoch) {
    return;
  }
  await TodoActions(context: context).setStatus(restore, PlanItemStatus.todo);
}

class _CompletedTodos extends StatefulWidget {
  const _CompletedTodos({required this.plan});

  final PlanService plan;

  @override
  State<_CompletedTodos> createState() => _CompletedTodosState();
}

class _CompletedTodosState extends State<_CompletedTodos>
    with FailureReporting<_CompletedTodos> {
  int _limit = kSearchPageSize;
  late Stream<PagedResult<PlanItem>> _stream = widget.plan.watchCompleted(
    limit: _limit,
  );
  PagedResult<PlanItem>? _previous;
  String? _failure;

  void _read({bool more = false}) {
    setState(() {
      if (more) _limit += kSearchPageSize;
      _failure = null;
      _stream = widget.plan.watchCompleted(limit: _limit);
    });
  }

  @override
  Widget build(BuildContext context) {
    return LiveView<PagedResult<PlanItem>>(
      stream: _stream,
      onData: (data) {
        _previous = data;
        clearNotice(_failure, () => _failure = null);
      },
      onError: (error, stack) => reportFailure(
        error,
        stack,
        action: '读取已完成的待办',
        kind: 'completed_todos_read',
        next: retryInline,
        show: (message) => _failure = message,
      ),
      builder: (context, data, _) {
        final page = data ?? _previous;
        if (page == null && _failure == null) {
          return const DelayedListSkeleton(rows: 2, rowHeight: 72);
        }
        final items = page?.items ?? const <PlanItem>[];
        final more = page?.hasMore ?? false;
        final loading = more && items.length < _limit;
        void next() => _read(more: true);
        return AutoLoadMore(
          enabled: more && !loading && _failure == null,
          onLoadMore: next,
          child: ListView.builder(
            primary: false,
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            itemCount: items.length + 1,
            itemBuilder: (context, index) {
              if (index < items.length) {
                return GroupCardSlice(
                  index: index,
                  count: items.length,
                  dividerIndent: context.zhixin.space.lg,
                  child: _row(items[index]),
                );
              }
              if (_failure case final message?) {
                return InlineNotice(message: message, onRetry: _read);
              }
              if (items.isEmpty) return const Text('没有已完成的待办');
              if (!more) return const SizedBox.shrink();
              return LoadMoreFooter(
                label: '查看更多',
                loading: loading,
                onPressed: next,
              );
            },
          ),
        );
      },
    );
  }

  Widget _row(PlanItem item) {
    final detail = [
      if (item.startAt case final date?)
        '开始于 ${todoStartLabel(date, AppScope.of(context).clock())}',
      ?todoLinkLabel(item),
    ].join(' · ');
    return GroupRow(
      key: ValueKey('completed-todo-${item.id}'),
      title: item.title,
      subtitle: detail.isEmpty ? null : detail,
      onPress: () => unawaited(
        item.targets.isEmpty
            ? TodoActions(context: context).openSheet(item)
            : openPlanItem(context, item),
      ),
      suffix: NowTextLink(
        key: ValueKey('restore-todo-${item.id}'),
        label: '恢复',
        semanticsLabel: '恢复待办「${item.title}」',
        onPressed: () => Navigator.pop(context, item),
      ),
    );
  }
}
