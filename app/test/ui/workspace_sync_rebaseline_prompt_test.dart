// 整库恢复之后的同步入口：先问要不要用恢复后的数据重建云端，取消就什么都不改。
//
// 恢复会把本机同步标记成“仅本机已恢复”，下一次同步必须先经过这一次确认。这里
// 预置恢复标记，从账号页点“立即同步”走一遍：确认框说明清楚、取消之后云端没有
// 被替换、自动同步保持暂停。

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/features/account_page.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  const email = 'sync-restore-prompt@example.com';

  late FakeServer server;
  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    useFakeSecureStorage();
    server = FakeServer();
    navigator = GlobalKey<NavigatorState>();
  });

  testWidgets('恢复之后点立即同步先问是否重建云端，取消之后云端与本机都不变', (tester) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 1400),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: email,
        password: 'password123',
        code: '123456',
      );
      await account.setAutoSync(false);
      // 恢复入口在换库提交之后写这个标记：预置它的效果与真的恢复一次相同。
      await scope!.testing.db.execute(
        "INSERT OR REPLACE INTO app_meta(key, value, updated_at) VALUES "
        "('sync_restore_pending', '1', '2026-12-21T00:00:00.000Z')",
      );
      await scope!.testing.tasks.createGoal(title: '恢复后本机新增的标签');
    });

    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AccountPage()),
    );
    await waitFor(tester, find.text('立即同步'), rounds: 400);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('立即同步'));
    await waitFor(tester, find.text('以恢复后的数据重建云端'), rounds: 400);
    await tester.pump(const Duration(milliseconds: 400));

    expect(
      find.textContaining('云端现有记录将被本机全部学习记录替换'),
      findsOneWidget,
      reason: '确认框要说明重建会替换云端',
    );
    expect(
      find.textContaining('取消后本机记录仍会保留'),
      findsOneWidget,
      reason: '确认框要说明取消的后果',
    );

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await waitFor(tester, find.text('已取消同步'), rounds: 400);

    final userId = server.userIdOf(email);
    expect(server.v2Rows[userId] ?? const {}, isEmpty, reason: '取消之后没有重建云端');
    expect(
      await tester.runAsync(() => scope!.accountServices.account.autoSync()),
      isFalse,
      reason: '取消之后自动同步保持暂停，下一次点同步会再问',
    );
  });
}
