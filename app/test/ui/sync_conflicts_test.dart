// “我的”账号卡上的同步冲突入口：显示条数，面板列出表、行号、原因与时间，
// 重试回退游标并清空记录，忽略只清记录。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/repository/sync_repository.dart';
import 'package:zhixin/ui/features/mine_page.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  const email = 'sync-conflicts-ui@example.com';
  const rowId = '019b0000-0000-7000-8000-000000000001';
  const recordedAt = '2026-12-21T04:00:00.000Z';

  late FakeServer server;
  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    useFakeSecureStorage();
    server = FakeServer();
    navigator = GlobalKey<NavigatorState>();
  });

  String conflictsJson({bool truncated = false}) => jsonEncode({
    'truncated': truncated,
    'items': [
      {
        'table_name': 'material_page',
        'row_id': rowId,
        'server_seq': 3,
        'reason': '唯一键与本机已有记录重复',
        'recorded_at': recordedAt,
      },
    ],
  });

  Future<void> openMineWithConflict(
    WidgetTester tester, {
    bool truncated = false,
  }) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 1200),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    await tester.runAsync(() async {
      await scope!.accountServices.account.register(
        identifier: email,
        password: 'password123',
        code: '123456',
      );
      await scope!.accountServices.account.setAutoSync(false);
      await scope!.testing.db.execute(
        "INSERT OR REPLACE INTO app_meta (key, value, updated_at) VALUES "
        "('sync_generation', '1', '$recordedAt'), "
        "('sync_last_seq', '5', '$recordedAt'), "
        "('sync_conflicts', ?, '$recordedAt')",
        [conflictsJson(truncated: truncated)],
      );
    });
    final active = ValueNotifier<int>(3);
    addTearDown(active.dispose);
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => MinePage(activeTab: active)),
    );
    await waitFor(tester, find.text('1 条同步冲突待处理'), rounds: 300);
  }

  testWidgets('账号卡显示冲突条数，面板列出记录并可用忽略清空', (tester) async {
    await openMineWithConflict(tester, truncated: true);
    expect(find.text('已同步'), findsNothing);
    expect(find.text('有冲突'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mine-sync-conflicts')));
    await waitFor(tester, find.text('重试全部'), rounds: 150);
    await settle(tester);
    expect(find.text('同步冲突'), findsOneWidget);
    expect(find.textContaining('材料页'), findsOneWidget);
    expect(find.textContaining('与本机记录重复'), findsOneWidget);
    expect(find.text('仅保留最近 50 条。'), findsOneWidget);
    expect(find.text('忽略全部'), findsOneWidget);

    await tester.ensureVisible(find.text('忽略全部'));
    await tester.tap(find.text('忽略全部'));
    await waitForGone(tester, find.text('1 条同步冲突待处理'), rounds: 300);
    await settle(tester);
    expect(find.text('已同步'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final summary = await tester.runAsync(
      () => SyncRepository(scope!.testing.db).conflicts(),
    );
    expect(summary!.count, 0);
    final cursor = await tester.runAsync(
      () => SyncRepository(scope!.testing.db).cursor(),
    );
    expect(cursor, (lastSeq: 5, generation: 1));
  });

  testWidgets('重试回退到最早冲突之前并清空记录', (tester) async {
    await openMineWithConflict(tester);

    await tester.tap(find.byKey(const ValueKey('mine-sync-conflicts')));
    await waitFor(tester, find.text('重试全部'), rounds: 150);
    await settle(tester);
    await tester.ensureVisible(find.text('重试全部'));
    await tester.tap(find.text('重试全部'));
    await waitFor(tester, find.textContaining('重新下载冲突记录'), rounds: 300);
    await waitForGone(tester, find.text('1 条同步冲突待处理'), rounds: 300);
    await settle(tester);
    expect(tester.takeException(), isNull);

    final cursor = await tester.runAsync(
      () => SyncRepository(scope!.testing.db).cursor(),
    );
    expect(cursor, (lastSeq: 2, generation: 1));
    final summary = await tester.runAsync(
      () => SyncRepository(scope!.testing.db).conflicts(),
    );
    expect(summary!.count, 0);
  });
}
