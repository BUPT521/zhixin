// 账号页对迁移 0023 的 legacy_baseline 的展示与入口：状态标、说明文字和
// “重建云端”按钮，取消时不动数据，确认之后走既有 rebaseline 流程并恢复同步。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 在假服务端外面按需返回 409 `legacy_baseline`，重建成功之后清掉标记。
class _LegacyServer extends http.BaseClient {
  _LegacyServer(this._inner);

  final http.Client _inner;
  bool legacy = false;
  int rebaselineRequests = 0;

  static const String _body =
      '{"code":"conflict","detail":"replace legacy baseline from upgraded device first",'
      '"extra":{"reason":"legacy_baseline","resource":"sync"}}';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    final method = request.method;
    if (legacy &&
        ((method == 'POST' && path == '/v2/sync/push') ||
            (method == 'GET' && path == '/v2/sync/pull'))) {
      return http.StreamedResponse(
        Stream.value(utf8.encode(_body)),
        409,
        headers: {'content-type': 'application/problem+json'},
        request: request,
      );
    }
    final response = await _inner.send(request);
    if (method == 'POST' && path == '/v2/sync/rebaseline') {
      rebaselineRequests++;
      if (response.statusCode == 200) legacy = false;
    }
    return response;
  }

  @override
  void close() => _inner.close();
}

void main() {
  registerWorkspaceTests();

  const email = 'legacy-ui@example.com';
  late FakeServer server;
  late _LegacyServer proxy;
  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    useFakeSecureStorage();
    server = FakeServer();
    proxy = _LegacyServer(server.client);
    navigator = GlobalKey<NavigatorState>();
  });

  Future<void> pumpApp(WidgetTester tester) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: proxy),
    );
  }

  /// 登录并建立一次已同步的基线：本机有一条记录、云端 head 为 1、游标世代 1。
  Future<String> signInWithBaseline(WidgetTester tester) async {
    late String userId;
    await tester.runAsync(() async {
      await scope!.accountServices.account.register(
        identifier: email,
        password: 'password123',
        code: '123456',
      );
      await scope!.accountServices.account.setAutoSync(false);
      await scope!.memory.edit.add(content: '第一次同步的记住的内容');
      await scope!.accountServices.sync.syncNow(confirmBaseline: true);
      userId =
          (await scope!.accountServices.account.snapshot()).session!.userId;
    });
    return userId;
  }

  /// 服务端部署迁移 0023：已有云端行的账号被标记，之后的推送与拉取返回 409。
  Future<void> markLegacy(WidgetTester tester) async {
    proxy.legacy = true;
    await tester.runAsync(() => scope!.memory.edit.add(content: '迁移之后写入的内容'));
  }

  Future<void> openAccountPage(WidgetTester tester) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AccountPage()),
    );
    await waitFor(tester, find.text('同步'), rounds: 150);
  }

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() done, {
    int rounds = 60,
  }) async {
    for (var round = 0; round < rounds; round++) {
      if (done()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    throw TestFailure('等待超时');
  }

  testWidgets('账号区块显示待重建云端，取消不重建，确认之后恢复同步', (tester) async {
    await pumpApp(tester);
    final userId = await signInWithBaseline(tester);
    await markLegacy(tester);
    // 先在后台触发一次 409，账号页读到状态之后给出入口。
    await tester.runAsync(() async {
      try {
        await scope!.accountServices.sync.syncNow();
      } on SyncLegacyBaseline {
        // 预期：服务端要求先确认重建云端。
      }
    });

    await openAccountPage(tester);
    await waitFor(tester, find.text('待重建云端'), rounds: 150);
    expect(find.textContaining('升级前已有云端数据'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '重建云端'), findsOneWidget);

    // 取消：不发重建请求，云端与本机都不动。
    await tester.tap(find.widgetWithText(forui.FButton, '重建云端'));
    await waitFor(tester, find.text('以本机记录重建云端'), rounds: 150);
    expect(find.textContaining('本机记录不会被删除'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await tester.pumpAndSettle();
    expect(proxy.rebaselineRequests, 0);
    expect(server.v2GenOf(userId), 1);
    expect(server.v2HeadOf(userId), 1);
    // 数据库读写要放进真异步区，页面的假时钟不会推进 drift 的 Future。
    final afterCancel = await tester.runAsync(() async {
      final status = await scope!.accountServices.sync.status();
      final pending = await scope!.accountServices.sync.repo.pendingCount();
      return (legacy: status.legacyBaseline, pending: pending);
    });
    expect(afterCancel!.legacy, isTrue);
    expect(afterCancel.pending, greaterThan(0), reason: '取消不会丢掉待推记录');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ZhixinDialogLayout), findsNothing);

    // 再点一次并确认：服务端在同一事务里清掉标记并换代。
    await tester.tap(find.widgetWithText(forui.FButton, '重建云端'));
    await waitFor(tester, find.text('以本机记录重建云端'), rounds: 150);
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinDialogLayout),
        matching: find.widgetWithText(forui.FButton, '重建云端'),
      ),
    );
    await waitUntil(
      tester,
      () => proxy.rebaselineRequests == 1 && server.v2GenOf(userId) == 2,
    );
    expect(server.v2HeadOf(userId), 2);
    final afterRebuild = await tester.runAsync(() async {
      final status = await scope!.accountServices.sync.status();
      final cursor = await scope!.accountServices.sync.repo.cursor();
      return (legacy: status.legacyBaseline, generation: cursor.generation);
    });
    expect(afterRebuild!.legacy, isFalse);
    expect(afterRebuild.generation, 2, reason: '重建成功后游标跟到新世代');
    await waitForGone(tester, find.text('待重建云端'), rounds: 150);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点立即同步收到 409 时就地问重建云端，确认后可以继续同步', (tester) async {
    await pumpApp(tester);
    final userId = await signInWithBaseline(tester);
    await markLegacy(tester);
    await openAccountPage(tester);

    // 状态还没有在页面上出现：点“立即同步”由同步服务发现 409，当场问。
    expect(find.text('待重建云端'), findsNothing);
    await tester.tap(find.widgetWithText(forui.FButton, '立即同步'));
    await waitFor(tester, find.text('以本机记录重建云端'), rounds: 150);
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinDialogLayout),
        matching: find.widgetWithText(forui.FButton, '重建云端'),
      ),
    );
    await waitUntil(
      tester,
      () => proxy.rebaselineRequests == 1 && server.v2GenOf(userId) == 2,
    );
    await settle(tester);
    expect(find.text('待重建云端'), findsNothing);

    // 重建之后新写入的记录照常推送。
    await tester.runAsync(() async {
      await scope!.memory.edit.add(content: '重建之后写入的内容');
      await scope!.accountServices.sync.syncNow();
    });
    expect(server.v2GenOf(userId), 2);
    expect(
      (server.v2Rows[userId] ?? const {}).values.any(
        (row) => '${row['payload']}'.contains('重建之后写入的内容'),
      ),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });
}
