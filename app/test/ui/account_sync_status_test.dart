// 账号页与“我的”页在不同同步状态下的界面表现。

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/mine_page.dart';
import 'package:zhixin/ui/features/study_surface.dart';
import 'package:zhixin/ui/features/sync_progress.dart';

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

  testWidgets('账号页可以打开传输管理，查看本机下载策略和计费网络用量', (tester) async {
    await pumpApp(tester);
    await signInThisDevice(tester);
    await openAccountPage(tester);
    final entry = find.text('传输管理');
    await waitFor(tester, entry, rounds: 150);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await waitFor(tester, find.text('按需下载原件'), rounds: 150);
    expect(find.text('仅在非计费网络传输'), findsOneWidget);
    expect(find.text('计费网络每日限额'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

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

    await tester.runAsync(() async {
      server.putSyncedTag(
        (await scope!.accountServices.account.snapshot()).session!.userId,
      );
    });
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

    // 从页面外重试成功，两张卡都应清除上次失败的状态，原页不再显示旧的重试提示。
    await tester.runAsync(() => scope!.accountServices.sync.syncNow());
    await waitFor(tester, find.text('空闲'), rounds: 150);
    expect(find.text('上次失败'), findsNothing);
    navigator.currentState!.pop();
    await settle(tester);
    await waitFor(tester, find.text('已同步'), rounds: 150);
    expect(find.textContaining('已接收的记录仍可使用'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('附件显示本轮累计传输进度，未知长度不估算百分比', () {
    const half = SyncProgress(
      SyncPhase.downloading,
      completed: 1,
      total: 2,
      bytes: 42 << 20,
      size: 84 << 20,
    );
    expect(half.label, '附件下载 · 已完成 1/2 · 42.0 MB / 84.0 MB（50%）');
    expect(half.percent, 50);
    expect(half.remainingText, isNull);
    const timed = SyncProgress(
      SyncPhase.downloading,
      total: 1,
      bytes: 10 << 20,
      size: 30 << 20,
      bytesPerSecond: 2 << 20,
    );
    expect(timed.label, contains('约剩 10 秒'));
    const unknown = SyncProgress(
      SyncPhase.uploading,
      total: 1,
      bytes: 4096,
      size: -1,
    );
    expect(unknown.percent, isNull);
    expect(unknown.label, '附件上传 · 已完成 0/1 · 4 KB');
  });

  testWidgets('长同步显示进度，失败后账号页和通知同时结束', (tester) async {
    await pumpApp(tester);
    await signInThisDevice(tester);
    await tester.runAsync(
      () => scope!.accountServices.sync.syncNow(confirmBaseline: true),
    );

    late Completer<void> gate;
    late Future<SyncResult> running;
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(StudySurface.channel, (call) async {
      calls.add(call);
      return null;
    });
    final surface = StudySurface(navigator.currentContext!, scope!, () {})
      ..attach();
    addTearDown(() {
      surface.dispose();
      messenger.setMockMethodCallHandler(StudySurface.channel, null);
    });
    await tester.runAsync(() async {
      await scope!.memory.edit.add(content: '触发长同步');
      gate = Completer<void>.sync();
      server.putSyncedTag(
        (await scope!.accountServices.account.snapshot()).session!.userId,
      );
      server.onPull = () => gate.future;
      running = scope!.accountServices.sync.syncNow();
    });

    try {
      await openAccountPage(tester);
      await waitFor(tester, find.text('同步中'), rounds: 150);
      expect(find.text('同步中'), findsOneWidget);
      expect(find.text('正在获取云端记录'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(calls.lastWhere((c) => c.method == 'syncProgress').arguments, {
        'label': '正在获取云端记录',
        'percent': null,
      });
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
    await waitFor(tester, find.text('上次失败'), rounds: 150);
    expect(find.text('同步中'), findsNothing);
    expect(calls.where((c) => c.method == 'clearSync'), hasLength(1));
  });

  testWidgets('SyncProgressLine 按阶段与 attachmentsOnly 显示字节进度', (tester) async {
    final controller = StreamController<SyncProgress?>.broadcast(sync: true);
    addTearDown(controller.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: SyncProgressLine(
              attachmentsOnly: true,
              events: controller.stream,
            ),
          ),
        ),
      ),
    );
    expect(find.byType(FractionallySizedBox), findsNothing);

    // attachmentsOnly 下忽略非附件阶段。
    controller.add(const SyncProgress(SyncPhase.pulling, records: 3));
    await tester.pump();
    expect(find.text('已接收 3 条记录'), findsNothing);

    // 下载带总大小时渲染进度条与记录计数。
    controller.add(
      const SyncProgress(
        SyncPhase.downloading,
        completed: 1,
        total: 2,
        records: 5,
        bytes: 512,
        size: 1024,
      ),
    );
    await tester.pump();
    expect(find.text('已接收 5 条记录'), findsOneWidget);
    expect(find.textContaining('50%'), findsOneWidget);
    expect(
      tester
          .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
          .widthFactor,
      0.5,
    );

    // 未知总大小时不显示进度条。
    controller.add(
      const SyncProgress(SyncPhase.uploading, total: 1, bytes: 2048, size: -1),
    );
    await tester.pump();
    expect(find.text('已接收 5 条记录'), findsNothing);
    expect(find.byType(FractionallySizedBox), findsNothing);

    // 结束清空。
    controller.add(null);
    await tester.pump();
    expect(find.textContaining('附件上传'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
