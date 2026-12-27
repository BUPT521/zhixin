// 账号页在没有登录时给出的两种入口与已登录但未同意时的那一张卡：本机模式
// （同意状态还没写进设备文件）只给同意入口、不给登录表单；联网时登录卡底部
// 可以打开《用户须知》与《隐私政策》；已登录但未同意时账号页说明现在是只在本机
// 使用，并给同一个同意入口。另外核对“云端备份”入口真的打开云备份页。

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/account_models.dart';
import 'package:zhixin/domain/models/server_models.dart' show ServerTokens;
import 'package:zhixin/platform/secure_secret_store.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/cloud_backup_page.dart';
import 'package:zhixin/ui/features/legal_document.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  const email = 'local-mode@example.com';

  late FakeServer server;
  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    // 会话写在安全存储里：已登录的用例要从这里读回登录状态。
    useFakeSecureStorage();
    server = FakeServer();
    navigator = GlobalKey<NavigatorState>();
  });

  /// 在假服务端建好账号，再把会话写进安全存储；这台设备的服务地址仍是默认值，
  /// 会话的来源按默认地址记，账号页因此把它当作当前实例的登录状态。
  Future<void> seedSession(WidgetTester tester) async {
    await tester.runAsync(() async {
      final origin = ServerClient.originOf(defaultServerBaseUrl);
      final client = ServerClient(
        baseUrl: defaultServerBaseUrl,
        httpClient: server.client,
      );
      final ServerTokens tokens = await client.register(
        identifier: email,
        password: 'password123',
        code: '123456',
      );
      client.dispose();
      await AccountStore(SecureSecretStore()).save(
        AccountSession(
          userId: tokens.userId,
          serverOrigin: origin,
          accessToken: tokens.accessToken,
          refreshToken: tokens.refreshToken,
          accessExpiresAt: tokens.accessExpiresAt,
          refreshExpiresAt: tokens.refreshExpiresAt,
        ),
      );
    });
  }

  Future<void> pumpApp(
    WidgetTester tester, {
    ValueNotifier<bool>? networkAllowed,
  }) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 2600),
      networkAllowed: networkAllowed,
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
  }

  Future<void> openAccountPage(WidgetTester tester, String waitForText) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AccountPage()),
    );
    await waitFor(tester, find.text(waitForText), rounds: 150);
  }

  testWidgets('本机模式下账号页只给同意入口，不显示登录表单', (tester) async {
    final allowed = ValueNotifier(false);
    addTearDown(allowed.dispose);
    await pumpApp(tester, networkAllowed: allowed);
    await openAccountPage(tester, '查看并同意用户须知');

    expect(find.textContaining('同意《用户须知》和《隐私政策》后可登录'), findsOneWidget);
    expect(
      find.textContaining('现在仍可查看本机记录、导出和恢复备份'),
      findsOneWidget,
      reason: '本机模式可继续使用已有记录',
    );
    expect(
      find.widgetWithText(forui.FButton, '登录'),
      findsNothing,
      reason: '未同意时不提供登录',
    );
    expect(find.text('忘记密码'), findsNothing);

    await tester.tap(find.widgetWithText(forui.FButton, '查看并同意用户须知'));
    await tester.pumpAndSettle();
    expect(
      find.byType(LegalDocumentPage),
      findsOneWidget,
      reason: '同意入口打开用户须知',
    );

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(AccountPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('联网时登录卡底部可以打开用户须知与隐私政策', (tester) async {
    await pumpApp(tester);
    await openAccountPage(tester, '忘记密码');

    final terms = find.text('《用户须知》');
    await tester.ensureVisible(terms);
    await tester.pump();
    await tester.tap(terms);
    await tester.pumpAndSettle();
    expect(find.byType(LegalDocumentPage), findsOneWidget);
    // 正文读回来之后页底有跳到隐私政策的文字链；正文较长，先滚到底再点。
    await waitFor(tester, find.byType(MarkdownText), rounds: 150);
    final policyLink = find.text('查看《隐私政策》');
    await tester.scrollUntilVisible(
      policyLink,
      400,
      scrollable: find
          .descendant(
            of: find.byType(LegalDocumentPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(policyLink);
    await tester.pumpAndSettle();
    expect(find.text('隐私政策'), findsWidgets, reason: '正文页页底可以跳到隐私政策');

    // 退回账号页，再走登录卡底部《隐私政策》那条入口。
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(AccountPage), findsOneWidget);
    final privacy = find.text('《隐私政策》');
    await tester.ensureVisible(privacy);
    await tester.pump();
    await tester.tap(privacy);
    await tester.pumpAndSettle();
    expect(find.byType(LegalDocumentPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已登录但未同意时账号页说明只在本机使用并给同意入口', (tester) async {
    await seedSession(tester);
    final allowed = ValueNotifier(false);
    addTearDown(allowed.dispose);
    await pumpApp(tester, networkAllowed: allowed);
    await openAccountPage(tester, '查看并同意用户须知');

    expect(find.text('已登录'), findsOneWidget);
    expect(
      find.textContaining('当前仅使用本机功能。同意《用户须知》和《隐私政策》后，可恢复同步'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<forui.FButton>(find.widgetWithText(forui.FButton, '云端备份'))
          .onPress,
      isNull,
      reason: '未同意时不同步，云端备份入口停用',
    );

    await tester.tap(find.widgetWithText(forui.FButton, '查看并同意用户须知'));
    await tester.pumpAndSettle();
    expect(find.byType(LegalDocumentPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已登录时的云端备份入口打开云备份页', (tester) async {
    await seedSession(tester);
    await pumpApp(tester);
    await openAccountPage(tester, '云端备份');

    await tester.ensureVisible(find.widgetWithText(forui.FButton, '云端备份'));
    await tester.pump();
    await tester.tap(find.widgetWithText(forui.FButton, '云端备份'));
    await tester.pumpAndSettle();
    expect(find.byType(CloudBackupPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
