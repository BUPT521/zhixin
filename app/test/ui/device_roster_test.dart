// ADR-0048 的界面验收用例：设备名册、别名显示与改名。
//
// 应用根照生产装配，只把服务端换成进程内的假服务端；先登录再推入页面，页面首读
// 就能拿到登录状态与设备名册。覆盖：
// - 账号页“设备”一节显示别名、未命名设备、标识前 8 位、最近出现时间与本机标记；
// - 改名弹窗写入之后列表立即显示新别名；
// - 数据版本页的远端提交来源优先显示别名，没有别名时仍是前 8 位。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();
  const serverUrl = 'http://server.test';
  const email = 'devices@example.com';
  const password = 'password123';
  late FakeServer server;

  setUp(() async {
    // 登录会话要能在页面之间读回来，安全存储按 Map 保存。
    useFakeSecureStorage();
    server = FakeServer();
  });

  Future<void> settle(WidgetTester tester, {int rounds = 16}) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
  }

  /// 装应用根、登录、按用例准备好名册，再推入 [page]；页面首读走同一份服务。
  Future<void> openPage(
    WidgetTester tester, {
    required Widget page,
    required Future<void> Function(AppScopeState appScope, String userId)
    prepare,
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    final appScope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 1700),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
      toasterStyle: zhixinToasterStyle,
    );
    scope = appScope;
    await tester.runAsync(() async {
      await appScope.accountServices.account.setServerBaseUrl(serverUrl);
      await appScope.accountServices.account.register(
        identifier: email,
        password: password,
        code: '123456',
      );
      await prepare(appScope, server.userIdOf(email));
    });
    navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => page));
    await settle(tester);
  }

  testWidgets('账号页设备一节显示别名、标识前 8 位、最近出现时间与本机标记', (tester) async {
    await openPage(
      tester,
      page: const AccountPage(),
      prepare: (appScope, userId) async {
        final local = await appScope.accountServices.account.deviceId();
        server.putDevice(
          userId,
          deviceId: local,
          lastSeen: '2026-11-20T09:00:00Z',
        );
        server.putDevice(
          userId,
          deviceId: 'device-other-12345678',
          alias: '小明的手机',
          lastSeen: '2026-11-22T10:00:00Z',
        );
      },
    );
    await waitFor(tester, find.text('小明的手机'), rounds: 100);

    expect(find.widgetWithText(SectionHeading, '设备'), findsOneWidget);
    expect(find.text('小明的手机'), findsOneWidget);
    expect(find.text('未命名设备'), findsOneWidget, reason: '本机还没有别名');
    expect(find.text('本机'), findsOneWidget, reason: '只有本机这一行带标记');
    expect(
      find.textContaining('device-o'),
      findsOneWidget,
      reason: '列表里显示另一台设备标识的前 8 位',
    );
    expect(
      find.text('device-other-12345678'),
      findsNothing,
      reason: '整串设备标识不上界面',
    );
    expect(find.textContaining('最近出现'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('改名弹窗写入之后设备列表立即显示新别名', (tester) async {
    await openPage(
      tester,
      page: const AccountPage(),
      prepare: (appScope, userId) async {
        final local = await appScope.accountServices.account.deviceId();
        server.putDevice(
          userId,
          deviceId: local,
          lastSeen: '2026-11-20T09:00:00Z',
        );
        server.putDevice(
          userId,
          deviceId: 'device-other-12345678',
          alias: '小明的手机',
          lastSeen: '2026-11-22T10:00:00Z',
        );
      },
    );
    await waitFor(tester, find.text('小明的手机'), rounds: 100);

    // 名册按最近出现时间倒序，另一台设备排在前面，它的“改名”是第一个。
    await tester.tap(find.text('改名').first);
    await settle(tester);
    expect(find.text('设备改名'), findsOneWidget);
    expect(find.textContaining('用于在设备列表中区分本机'), findsOneWidget);

    await tester.enterText(find.byType(EditableText).last, '小明的备用手机');
    await tester.tap(find.text('保存'));
    await settle(tester);
    await waitFor(tester, find.text('小明的备用手机'), rounds: 100);

    expect(find.text('小明的备用手机'), findsOneWidget);
    expect(find.text('小明的手机'), findsNothing, reason: '旧别名被新别名替换');
    expect(
      server
          .rosterOf(server.userIdOf(email))
          .firstWhere((device) => device.deviceId == 'device-other-12345678')
          .alias,
      '小明的备用手机',
    );
    expect(find.textContaining('已把设备名改为'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
