// 云端备份页的整库快照：未登录的入口、下载恢复与两种删除。
//
// 下载恢复与本机恢复走同一条预检、确认与换库流程，差别只在包的来源；删除是本机
// 操作里唯一会直接改服务端记录的一处。快照由用例直接放进假服务端，省掉上传那
// 一段，页面看到的列表与真实服务端一致。

import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/cloud_backup_page.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  const email = 'cloud-backup-actions@example.com';

  late FakeServer server;
  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    useFakeSecureStorage();
    server = FakeServer();
    navigator = GlobalKey<NavigatorState>();
  });

  String userId() => server.userIdOf(email);

  Map<String, Object?> backupMeta({
    required String id,
    required Uint8List bytes,
  }) => {
    'id': id,
    'sha256': sha256.convert(bytes).toString(),
    'size': bytes.length,
    'schema_version': zhixinSchemaVersion,
    'device_name': '测试设备',
    'created_at': '2026-12-20T10:00:00Z',
  };

  /// 登录并放进 [count] 份字节相同的快照；页面按服务端返回的列表渲染。
  Future<void> seedBackups(WidgetTester tester, {int count = 1}) async {
    await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: email,
        password: 'password123',
        code: '123456',
      );
      final bytes = await scope!.data.exportPackage();
      server.backups[userId()] = [
        for (var index = 0; index < count; index++)
          FakeBackup(
            meta: backupMeta(id: 'seed-$index', bytes: bytes),
            bytes: bytes,
          ),
      ];
    });
  }

  Future<void> pumpApp(WidgetTester tester) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 1400),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
  }

  /// 从应用根推入云端备份页：列表在页面第一次进入时读取。
  Future<void> pushBackups(WidgetTester tester) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const CloudBackupPage()),
    );
    // 页面推入有自己的过渡：等它停稳再点页面上的控件。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> openBackups(
    WidgetTester tester, {
    bool signedIn = true,
    int backupCount = 1,
  }) async {
    await pumpApp(tester);
    if (signedIn) await seedBackups(tester, count: backupCount);
    await pushBackups(tester);
  }

  Future<void> openMoreMenu(WidgetTester tester) async {
    final trigger = find.byWidgetPredicate(
      (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
    );
    await waitFor(tester, trigger);
    await tester.tap(trigger.first);
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('未登录时不显示上传入口，去登录后返回自动读取该账号的备份', (tester) async {
    await openBackups(tester, signedIn: false);
    await waitFor(tester, find.text('需要登录'));

    expect(find.text('登录后可使用云端备份与同步。'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '去登录'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget, reason: '未登录说明旁边也给一次重新读取');
    expect(find.textContaining('登录后可上传整库备份，换机时下载恢复。'), findsOneWidget);
    expect(find.text('上传当前数据'), findsNothing, reason: '未登录不显示上传入口');

    await tester.tap(find.widgetWithText(forui.FButton, '去登录'));
    await waitFor(tester, find.byType(AccountPage));
    expect(find.byType(AccountPage), findsOneWidget, reason: '未登录时从这里去账号页登录');

    await waitFor(tester, find.text('忘记密码'));
    await seedBackups(tester);
    navigator.currentState!.pop();
    await waitFor(
      tester,
      find.byKey(const ValueKey('cloud-backup-row-seed-0')),
    );
    expect(find.text('需要登录'), findsNothing);
    expect(find.text('再上传一份备份'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('下载并恢复云端备份之后页面提示已恢复，本机换成包里的数据', (tester) async {
    await pumpApp(tester);
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '导出前已有的材料');
    });
    await seedBackups(tester);
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '导出之后新增的材料');
    });
    await pushBackups(tester);
    await waitFor(
      tester,
      find.byKey(const ValueKey('cloud-backup-row-seed-0')),
    );

    final row = find.byKey(const ValueKey('cloud-backup-row-seed-0'));
    await tester.drag(row, const Offset(-180, 0));
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsNothing);
    await tester.drag(row, const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(find.text('确认整库恢复？'), findsNothing);
    await tester.tap(row);
    await waitFor(tester, find.text('确认整库恢复？'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('来源：云端备份（'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '恢复'));
    await waitFor(tester, find.textContaining('已恢复：'));

    final titles = await tester.runAsync(
      () async => [
        for (final material in await scope!.library.material.list())
          material.title,
      ],
    );
    expect(titles, ['导出前已有的材料'], reason: '云端包里没有导出之后新增的那份，恢复之后本机也就不再有');
    expect(server.backups[userId()], hasLength(1), reason: '恢复到本机不删云端那一份');
  });

  testWidgets('删除一份失败时说明云端备份还在，全部删除之后列表与服务端一起清空', (tester) async {
    await openBackups(tester, backupCount: 2);
    await waitFor(tester, find.textContaining('共 2 份'));
    server.backupDeleteFailures = 1;

    await openMoreMenu(tester);
    await tester.tap(find.text('删除这份备份'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(EditableText), 'password123');
    await tester.tap(find.widgetWithText(forui.FButton, '删除'));
    await waitFor(tester, find.textContaining('服务端暂时不可用'));
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(server.backups[userId()], hasLength(2), reason: '删除失败时两份都还在');

    await waitFor(tester, find.text('重试').hitTestable());
    await tester.tap(find.text('重试'));
    await waitFor(tester, find.text('删除云端备份'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
    expect(server.backups[userId()], hasLength(2));
    await tester.tap(find.text('取消'));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.text('全部删除'));
    await waitFor(tester, find.text('删除全部云端备份'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(EditableText), 'password123');
    await tester.tap(find.widgetWithText(forui.FButton, '全部删除').last);
    await waitFor(tester, find.textContaining('已删除全部云端备份'));
    await waitFor(tester, find.text('还没有云端备份'));

    expect(server.backups[userId()] ?? const <FakeBackup>[], isEmpty);
  });
}
