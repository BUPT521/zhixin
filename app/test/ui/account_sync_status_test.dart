// 账号页与“我的”页在不同同步状态下的界面表现。

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/mine_page.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  const email = 'sync-ui@example.com';

  late FakeServer server;
  late GlobalKey<NavigatorState> navigator;

  setUp(() async {
    useFakeSecureStorage();
    server = FakeServer();
    navigator = GlobalKey<NavigatorState>();
  });

  Future<void> pumpApp(WidgetTester tester) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
  }

  Future<void> signInThisDevice(WidgetTester tester) async {
    await tester.runAsync(() async {
      await scope!.accountServices.account.register(
        identifier: email,
        password: 'password123',
        code: '123456',
      );
      await scope!.accountServices.account.setAutoSync(false);
    });
  }

  Future<void> openAccountPage(WidgetTester tester) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AccountPage()),
    );
    await waitFor(tester, find.text('同步'), rounds: 150);
  }

  Future<void> openMinePage(WidgetTester tester) async {
    final active = ValueNotifier<int>(3);
    addTearDown(active.dispose);
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => MinePage(activeTab: active)),
    );
    await waitFor(tester, find.byType(MinePage), rounds: 150);
  }

  testWidgets('恢复后的云端替换需要确认时优先显示恢复状态', (tester) async {
    await pumpApp(tester);
    await signInThisDevice(tester);
    await tester.runAsync(() async {
      await scope!.testing.db.execute(
        "INSERT OR REPLACE INTO app_meta(key, value, updated_at) VALUES "
        "('sync_restore_pending', '1', '2026-12-21T00:00:00.000Z')",
      );
    });
    await openMinePage(tester);
    await waitFor(tester, find.text('恢复后待对齐'), rounds: 150);
    expect(find.text('待首次同步'), findsNothing);
    expect(find.text('还没有同步过'), findsNothing);
    expect(find.textContaining('需另行确认才能替换云端记录'), findsOneWidget);
  });

  testWidgets('首次同步前我的页显示待首次同步，首次同步完成后回到已同步', (tester) async {
    await pumpApp(tester);
    await signInThisDevice(tester);

    await openMinePage(tester);
    await waitFor(tester, find.text('待首次同步'), rounds: 150);
    expect(find.text('待首次同步'), findsOneWidget);

    await tester.runAsync(() => scope!.memory.edit.add(content: '喜欢先看例子'));
    await tester.runAsync(
      () => scope!.accountServices.sync.syncNow(confirmBaseline: true),
    );
    await settle(tester);

    await openMinePage(tester);
    await waitFor(tester, find.text('已同步'), rounds: 150);
    expect(find.text('已同步'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('基线建立后新增本地修改时，我的页显示待同步条数', (tester) async {
    await pumpApp(tester);
    await signInThisDevice(tester);
    await tester.runAsync(
      () => scope!.accountServices.sync.syncNow(confirmBaseline: true),
    );
    await tester.runAsync(() => scope!.memory.edit.add(content: '晚上效率低'));

    await openMinePage(tester);
    await waitFor(tester, find.text('待同步 1 条'), rounds: 150);
    expect(find.text('待同步 1 条'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同步失败后我的页显示同步失败，账号页显示上次失败', (tester) async {
    await pumpApp(tester);
    await signInThisDevice(tester);
    await tester.runAsync(
      () => scope!.accountServices.sync.syncNow(confirmBaseline: true),
    );

    server.onPull = () => Future<void>.error(Exception('网络中断'));
    await openMinePage(tester);
    await waitFor(tester, find.text('立即同步'), rounds: 150);
    await tester.tap(find.widgetWithText(forui.FButton, '立即同步'));
    await waitFor(tester, find.text('同步失败'), rounds: 150);
    server.onPull = null;

    expect(find.text('同步失败'), findsOneWidget);
    await openAccountPage(tester);
    await waitFor(tester, find.text('上次失败'), rounds: 150);
    expect(find.text('上次失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同步中账号页的状态标显示同步中', (tester) async {
    await pumpApp(tester);
    await signInThisDevice(tester);
    await tester.runAsync(
      () => scope!.accountServices.sync.syncNow(confirmBaseline: true),
    );

    late Completer<void> gate;
    late Future<SyncResult> running;
    await tester.runAsync(() async {
      gate = Completer<void>.sync();
      server.onPull = () => gate.future;
      running = scope!.accountServices.sync.syncNow();
    });

    try {
      await openAccountPage(tester);
      await waitFor(tester, find.text('同步中'), rounds: 150);
      expect(find.text('同步中'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      server.onPull = null;
      await tester.runAsync(() async {
        final stopped = expectLater(
          running,
          throwsA(isA<SyncIdentityChanged>()),
        );
        gate.completeError(const SyncIdentityChanged());
        await stopped;
      });
    }
  });
}
