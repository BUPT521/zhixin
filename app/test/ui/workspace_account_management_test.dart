// 账号页上会改数据的几组入口：本机空间的列表与删除、开启自动同步前的确认、
// 清除全部数据与删除账号之前的密码确认，以及退出登录时的两个选项。
//
// 这些操作都要“登录之后才出现”，而登录之后整棵界面按账号空间重建，所以这里按
// 生产的装配来：先在假服务端建好账号并把会话写进安全存储，再带上本机空间的
// 装配打开账号空间，页面推入当前导航。换空间的入口换成记录而不是真的重建：
// 用例核对的是页面在换空间之前提出的是哪一种请求（保留还是连数据一起删）。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/sync_service.dart' show syncScopeFor;
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/account_models.dart';
import 'package:zhixin/domain/models/server_models.dart' show ServerTokens;
import 'package:zhixin/platform/app_paths.dart';
import 'package:zhixin/platform/secure_secret_store.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';
import 'package:zhixin/ui/design/zhixin_switch.dart';
import 'package:zhixin/ui/features/account_page.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 一次换空间请求：退出、删号与清云之后回到本机空间，参数说明是否连数据一起删。
typedef _SpaceChange = ({String id, bool deleteCurrent});

class _SpaceListWithReadFailure extends AppSpaces {
  _SpaceListWithReadFailure(super.device);

  bool failRead = false;

  @override
  Future<List<LocalSpace>> list() async {
    if (failRead) throw const FileSystemException('无法重新统计本机空间');
    return super.list();
  }
}

void main() {
  registerWorkspaceTests();

  const email = 'manage@example.com';
  const serverUrl = 'http://server.test';

  late FakeServer server;
  late GlobalKey<NavigatorState> navigator;
  late AppSpaces spaces;
  late String accountSpaceId;
  late List<_SpaceChange> changes;

  setUp(() {
    // 会话写在安全存储里：登录态与退出登录都要读得回来。
    useFakeSecureStorage();
    server = FakeServer();
    navigator = GlobalKey<NavigatorState>();
    spaces = AppSpaces(AppPaths(directory.path, cacheDir: directory.path));
    changes = [];
  });

  /// 在假服务端建好账号，再把会话写进安全存储与本机空间：账号页要在自己的
  /// 空间里打开，空间标识由用户标识与服务地址共同决定（与真实登录之后相同）。
  Future<void> seedSignedIn(WidgetTester tester) async {
    await tester.runAsync(() async {
      final client = ServerClient(
        baseUrl: serverUrl,
        httpClient: server.client,
      );
      final ServerTokens tokens = await client.register(
        identifier: email,
        password: 'password123',
        code: '123456',
      );
      client.dispose();
      accountSpaceId = syncScopeFor(tokens.userId, serverUrl);
      final store = AccountStore(SecureSecretStore());
      await store.save(
        AccountSession(
          userId: tokens.userId,
          serverOrigin: serverUrl,
          accessToken: tokens.accessToken,
          refreshToken: tokens.refreshToken,
          accessExpiresAt: tokens.accessExpiresAt,
          refreshExpiresAt: tokens.refreshExpiresAt,
        ),
      );
      await DevicePreferencesStore(filesDir: spaces.device.filesDir)
          .setServerBaseUrl(serverUrl);
      await spaces.open(accountSpaceId);
    });
  }

  /// 装上应用根：外观控制器与短提示宿主照生产的装配，服务端换成假服务端。
  Future<void> pumpAccountApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 3600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final themeMode = ThemePreferenceController.mode();
    final themeAccent = ThemePreferenceController.accent();
    addTearDown(themeMode.dispose);
    addTearDown(themeAccent.dispose);
    late AppScopeState appScope;
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: zhixinTheme,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          builder: (context, child) => forui.FTheme(
            data: zhixinForuiTheme,
            child: forui.FToaster(
              child: AppScope(
                themeMode: themeMode,
                themeAccent: themeAccent,
                spaces: spaces,
                spaceId: accountSpaceId,
                changeSpace:
                    (
                      id, {
                      adoptLocal = false,
                      deleteCurrent = false,
                      String? label,
                    }) async {
                      changes.add((id: id, deleteCurrent: deleteCurrent));
                    },
                serverClientFactory: (baseUrl) =>
                    ServerClient(baseUrl: baseUrl, httpClient: server.client),
                child: child!,
              ),
            ),
          ),
          home: const SizedBox.shrink(),
        ),
      );
      appScope = tester.state<AppScopeState>(find.byType(AppScope));
      await appScope.ready;
    });
    scope = appScope;
    await tester.pump();
  }

  Future<void> openAccountPage(WidgetTester tester) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AccountPage()),
    );
    await waitFor(tester, find.text('退出登录'), rounds: 150);
    await waitFor(tester, find.text('本机空间'), rounds: 150);
  }

  /// 点一行分组入口；行在长页面的下面，先滚到可点位置。
  Future<void> tapRow(WidgetTester tester, String title) async {
    final row = find.text(title);
    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  /// 等某一份空间的换空间请求出现。
  Future<_SpaceChange> waitForSpaceChange(
    WidgetTester tester, {
    required String id,
    required bool deleteCurrent,
  }) async {
    for (var round = 0; round < 200; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      for (final change in changes) {
        if (change.id == id && change.deleteCurrent == deleteCurrent) {
          return change;
        }
      }
    }
    fail('等待换空间请求（$id，删除数据 $deleteCurrent）超时');
  }

  /// 等开关落到某一档；开关的值要等服务返回之后才变。
  Future<void> waitForAutoSync(
    WidgetTester tester, {
    required bool value,
  }) async {
    bool current() =>
        tester.widget<ZhixinSwitch>(find.byType(ZhixinSwitch)).value;
    for (var round = 0; round < 200 && current() != value; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(current(), value, reason: '自动同步开关要落到 $value');
  }

  testWidgets('添加账号可以取消，选择已保存账号时直接请求打开对应空间', (tester) async {
    await seedSignedIn(tester);
    final other = await tester.runAsync(() async {
      final store = AccountStore(SecureSecretStore());
      final all = await store.accounts();
      final session = AccountSession(
        userId: 'other',
        serverOrigin: serverUrl,
        accessToken: 'other-access',
        refreshToken: 'other-refresh',
        accessExpiresAt: DateTime.now().add(const Duration(hours: 1)),
        refreshExpiresAt: DateTime.now().add(const Duration(days: 1)),
      );
      all.others[session.spaceId] = StoredAccount(
        session,
        null,
        'other@example.com',
      );
      await store.writeAccounts(all);
      return session.spaceId;
    });
    await pumpAccountApp(tester);
    await openAccountPage(tester);
    await tapRow(tester, '添加账号');
    expect(find.text('忘记密码'), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    await tapRow(tester, 'other@example.com');
    await waitForSpaceChange(tester, id: other!, deleteCurrent: false);
    expect(changes, hasLength(1));
  });

  testWidgets('删除其他空间后即使无法重新统计容量也立即撤下已删除的入口', (tester) async {
    final storage = _SpaceListWithReadFailure(spaces.device);
    spaces = storage;
    const id = '0123456789abcdef0123456789abcdef';
    await seedSignedIn(tester);
    await tester.runAsync(() => storage.open(id, label: '旧空间'));
    await pumpAccountApp(tester);
    await openAccountPage(tester);
    await tapRow(tester, '旧空间');
    storage.failRead = true;
    await tester.tap(find.widgetWithText(forui.FButton, '删除本机空间'));
    await waitFor(tester, find.text('已删除本机空间“旧空间”'));
    expect(find.text('旧空间'), findsNothing);
    expect(find.textContaining('（当前）'), findsOneWidget);
    expect(changes, isEmpty);
    expect(
      await tester.runAsync(
        () => Directory(storage.pathsFor(id).filesDir).exists(),
      ),
      isFalse,
    );
    await clearToasts(tester);
  });

  testWidgets('本机空间可删，自动同步先关后开要确认，清云与删号要先输密码', (tester) async {
    const otherSpaceId = '0123456789abcdef0123456789abcdef';
    await seedSignedIn(tester);
    await tester.runAsync(() => spaces.open(otherSpaceId, label: '旧空间'));
    await pumpAccountApp(tester);
    await openAccountPage(tester);

    // 本机空间一节：当前空间带标记，每一行都给出大小与删除入口。
    expect(find.text('本机空间'), findsOneWidget);
    expect(find.textContaining('（当前）'), findsOneWidget);
    expect(find.text('旧空间'), findsOneWidget);
    await tapRow(tester, '旧空间');
    expect(find.textContaining('删除“旧空间”在这台设备上的'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await tester.pumpAndSettle();
    expect(
      await tester.runAsync(
        () => Directory(spaces.pathsFor(otherSpaceId).filesDir).exists(),
      ),
      isTrue,
      reason: '取消之后不删除',
    );
    await tapRow(tester, '旧空间');
    await tester.tap(find.widgetWithText(forui.FButton, '删除本机空间'));
    await tester.pumpAndSettle();
    for (var round = 0; round < 100; round++) {
      final exists = await tester.runAsync(
        () => Directory(spaces.pathsFor(otherSpaceId).filesDir).exists(),
      );
      if (exists == false) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      await tester.runAsync(
        () => Directory(spaces.pathsFor(otherSpaceId).filesDir).exists(),
      ),
      isFalse,
      reason: '确认之后这一份本机空间被删掉',
    );
    expect(changes, isEmpty, reason: '删的不是当前空间，不需要换库');

    // 新账号默认开着自动同步：关掉不问，重新打开要确认。
    await waitForAutoSync(tester, value: true);
    await tapRow(tester, '自动同步');
    await waitForAutoSync(tester, value: false);
    await tapRow(tester, '自动同步');
    expect(find.text('开启自动同步'), findsOneWidget);
    expect(find.text('开启后将自动向 $email 同步改动；若本机已有记录，首次会先请你确认。'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await tester.pumpAndSettle();
    await waitForAutoSync(tester, value: false);
    await tapRow(tester, '自动同步');
    await tester.tap(find.widgetWithText(forui.FButton, '开启'));
    await waitForAutoSync(tester, value: true);
    // 打开之后排了一期一秒后的后台同步，让它跑完再做后面的操作。
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();

    // 清除全部数据：密码留空时留在对话框里，填对之后清云端并重建当前空间。
    await tapRow(tester, '清除全部数据');
    expect(find.textContaining('会清空当前本机空间的记录'), findsOneWidget);
    expect(find.textContaining('全部云端备份'), findsOneWidget);
    expect(find.textContaining('账号与登录状态保留'), findsOneWidget);
    expect(find.textContaining('其他设备上的本地记录会保留'), findsOneWidget);
    expect(find.textContaining('暂停自动同步'), findsOneWidget);
    expect(find.textContaining('重新上传它们的记录'), findsNothing);
    expect(server.cloudClearRequests, 0);
    await tester.tap(find.widgetWithText(forui.FButton, '清除'));
    await tester.pumpAndSettle();
    expect(find.text('请输入当前密码'), findsOneWidget);
    await tester.enterText(find.byType(EditableText).last, 'password123');
    await tester.pump();
    await tester.tap(find.widgetWithText(forui.FButton, '清除'));
    await waitForSpaceChange(tester, id: accountSpaceId, deleteCurrent: true);
    expect(server.cloudClearRequests, 1);
    expect(find.text('清除全部数据'), findsOneWidget, reason: '还在账号页上');

    // 删除账号：同样先输密码，成功之后回到本机空间并删掉账号空间。
    await tapRow(tester, '删除账号');
    // 对话框要等删除之前读一次积分余额，读到或读不到都会弹，等它出现再填密码。
    await waitFor(tester, find.textContaining('将永久删除该账号的云端备份'), rounds: 150);
    await tester.enterText(find.byType(EditableText).last, 'password123');
    await tester.pump();
    await tester.tap(find.widgetWithText(forui.FButton, '删除账号'));
    await waitForSpaceChange(tester, id: AppSpaces.local, deleteCurrent: true);
    final snapshot = await tester.runAsync(
      () => scope!.accountServices.account.snapshot(),
    );
    expect(snapshot!.signedIn, isFalse, reason: '删号之后退出登录');
    expect(tester.takeException(), isNull);
  });

  testWidgets('退出登录先说清保留还是删除，取消之后登录状态不动', (tester) async {
    await seedSignedIn(tester);
    await pumpAccountApp(tester);
    await openAccountPage(tester);

    await tapRow(tester, '退出登录');
    expect(find.text('默认保留当前账号的本机记录。'), findsOneWidget);
    final cancel = find.widgetWithText(forui.FButton, '取消');
    final confirm = find.widgetWithText(forui.FButton, '确认退出');
    expect(tester.getSize(cancel), tester.getSize(confirm));
    expect(tester.getCenter(cancel).dy, tester.getCenter(confirm).dy);
    await tester.tap(find.text('同时删除本机数据'));
    await tester.pumpAndSettle();
    expect(find.text('未同步的记录将永久丢失。'), findsOneWidget);
    expect(find.text('退出并删除'), findsOneWidget);
    expect(changes, isEmpty);

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await tester.pumpAndSettle();
    expect(changes, isEmpty, reason: '取消之后不退出');
    expect(
      (await tester.runAsync(() => scope!.accountServices.account.snapshot()))!
          .signedIn,
      isTrue,
      reason: '取消之后仍是登录状态',
    );

    // 取消后重新打开，默认保留本机数据。
    await tapRow(tester, '退出登录');
    await tester.tap(confirm);
    final kept = await waitForSpaceChange(
      tester,
      id: AppSpaces.local,
      deleteCurrent: false,
    );
    expect(kept.deleteCurrent, isFalse, reason: '保留数据时不删空间');
    expect(
      (await tester.runAsync(() => scope!.accountServices.account.snapshot()))!
          .signedIn,
      isFalse,
      reason: '确认之后退出登录',
    );

    // 再走另一项：换空间的入口在用例里只记录、不重建，页面还留着上一次读到的
    // 登录状态，所以直接在同一页上再点一次这项操作。
    await tapRow(tester, '退出登录');
    await tester.tap(find.text('同时删除本机数据'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(forui.FButton, '退出并删除'));
    await waitForSpaceChange(tester, id: AppSpaces.local, deleteCurrent: true);
    expect(tester.takeException(), isNull);
  });
}
