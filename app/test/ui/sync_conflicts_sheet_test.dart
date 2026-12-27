import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/sync_conflict.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/ui/features/sync_conflicts_sheet.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';

/// 同步冲突面板：逐条列出隔离的表、行号、原因与记录时刻，给出重试与忽略两个
/// 动作；本机记录被截断时先说明只保留了多少条。
void main() {
  const rowId = '019b0000-0000-7000-8000-000000000001';
  const recordedAt = '2026-12-21T04:00:00.000Z';

  Widget host(Future<void> Function(BuildContext context) open) => pageHost(
    Builder(
      builder: (context) => Center(
        child: TextButton(
          onPressed: () => unawaited(open(context)),
          child: const Text('打开冲突面板'),
        ),
      ),
    ),
    scaffold: true,
  );

  Future<void> pumpHost(
    WidgetTester tester,
    Future<void> Function(BuildContext context) open,
  ) async {
    tester.view.physicalSize = const Size(420, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(host(open));
    await tester.tap(find.text('打开冲突面板'));
    await tester.pumpAndSettle();
  }

  List<SyncConflict> items() => [
    const SyncConflict(
      tableName: 'material_page',
      rowId: rowId,
      serverSeq: 3,
      reason: '唯一键与本机已有记录重复',
      recordedAt: recordedAt,
    ),
    const SyncConflict(
      tableName: 'plan_item',
      rowId: 'row-2',
      serverSeq: 9,
      reason: '本机缺少必填字段',
      recordedAt: '昨天',
    ),
    const SyncConflict(
      tableName: 'future_table',
      rowId: 'row-3',
      serverSeq: 12,
      reason: '新版本写入的表',
      recordedAt: '2026-12-20T02:00:00.000Z',
    ),
  ];

  testWidgets('面板显示记录类别与原因，未知类别不显示原表名', (tester) async {
    await pumpHost(
      tester,
      (context) => showSyncConflictsSheet(
        context,
        summary: SyncConflictSummary(items: items()),
      ),
    );

    expect(find.text('同步冲突'), findsOneWidget);
    expect(
      find.text('以下云端记录已跳过，其他记录正常同步。'),
      findsOneWidget,
      reason: '面板副标题说明冲突行只是隔离，没有改写本机数据',
    );
    // 表名按界面用的中文名显示，三条记录各占一行。
    expect(find.widgetWithText(GroupRow, '材料页'), findsOneWidget);
    expect(find.widgetWithText(GroupRow, '待办'), findsOneWidget);
    expect(find.widgetWithText(GroupRow, '其他记录'), findsOneWidget);
    expect(find.text('future_table'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Tooltip && widget.message == rowId,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Tooltip && widget.message == 'row-2',
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Tooltip && widget.message == 'row-3',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('本机暂时无法保存'), findsOneWidget);
    expect(find.textContaining('重试会从最早的冲突开始重新下载。'), findsOneWidget);
    expect(find.textContaining('忽略只清空列表，不修改本机记录。'), findsOneWidget);
    expect(find.textContaining('与本机记录重复'), findsOneWidget);
    expect(find.textContaining('缺少必填信息'), findsOneWidget);
    expect(find.text('重试全部'), findsOneWidget);
    expect(find.text('忽略全部'), findsOneWidget);
  });

  testWidgets('非法记录时刻按原串显示，合法时刻换成短时间', (tester) async {
    await pumpHost(
      tester,
      (context) => showSyncConflictsSheet(
        context,
        summary: const SyncConflictSummary(
          items: [
            SyncConflict(
              tableName: 'question',
              rowId: 'row-1',
              serverSeq: 1,
              reason: '唯一键与本机已有记录重复',
              recordedAt: '不是时间',
            ),
            SyncConflict(
              tableName: 'tag',
              rowId: 'row-2',
              serverSeq: 2,
              reason: '引用的记录已不存在',
              recordedAt: recordedAt,
            ),
          ],
        ),
      ),
    );

    expect(find.textContaining('不是时间'), findsOneWidget);
    // 合法时刻写成今天以内的短时间（今天只写时刻），原样的 ISO 串不再出现。
    final label = shortTime(DateTime.parse(recordedAt));
    expect(find.textContaining('关联内容不存在 · $label'), findsOneWidget);
    expect(find.textContaining(recordedAt), findsNothing);
  });

  testWidgets('本机记录被截断时先说明只保留最近多少条', (tester) async {
    await pumpHost(
      tester,
      (context) => showSyncConflictsSheet(
        context,
        summary: SyncConflictSummary(items: [items().first], truncated: true),
      ),
    );

    expect(find.text('仅保留最近 $syncConflictLimit 条。'), findsOneWidget);
  });

  testWidgets('没有截断时不写保留条数的说明', (tester) async {
    await pumpHost(
      tester,
      (context) => showSyncConflictsSheet(
        context,
        summary: SyncConflictSummary(items: [items().first]),
      ),
    );

    expect(find.textContaining('仅保留最近'), findsNothing);
  });

  testWidgets('点重试全部交回重试动作', (tester) async {
    SyncConflictsAction? action;
    await pumpHost(tester, (context) async {
      action = await showSyncConflictsSheet(
        context,
        summary: SyncConflictSummary(items: [items().first]),
      );
    });

    await tester.tap(find.byKey(const ValueKey('sync-conflicts-retry')));
    await tester.pumpAndSettle();
    expect(action, SyncConflictsAction.retry);
    expect(find.text('重试全部'), findsNothing, reason: '动作选定之后面板收起');
  });

  testWidgets('点忽略全部交回忽略动作', (tester) async {
    SyncConflictsAction? action;
    await pumpHost(tester, (context) async {
      action = await showSyncConflictsSheet(
        context,
        summary: SyncConflictSummary(items: [items().first]),
      );
    });

    await tester.tap(find.byKey(const ValueKey('sync-conflicts-ignore')));
    await tester.pumpAndSettle();
    expect(action, SyncConflictsAction.ignore);
  });

  testWidgets('返回上一页时交回空，不替用户选一个动作', (tester) async {
    SyncConflictsAction? action = SyncConflictsAction.ignore;
    var called = false;
    await pumpHost(tester, (context) async {
      action = await showSyncConflictsSheet(
        context,
        summary: SyncConflictSummary(items: [items().first]),
      );
      called = true;
    });

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(called, isTrue);
    expect(action, isNull);
  });
}
