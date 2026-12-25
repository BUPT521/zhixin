import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/platform/app_paths.dart';
import 'package:zhixin/platform/theme_preference_store.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';

import '../support/app_scope_teardown.dart';
import '../support/fake_server.dart';
import '../support/telemetry.dart';

void main() {
  testWidgets('已有账号从原空间继续同步，另一个账号与未登录空间独立', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('zhixin-account-spaces'),
    ))!;
    addTearDown(() => closeAppScope(null, root));
    await tester.runAsync(() => disableTelemetryForTests(root.path));
    final spaces = AppSpaces(AppPaths(root.path, cacheDir: root.path));
    final fake = FakeServer();
    final initialTheme = ThemePreferenceController.mode(
      store: ThemePreferenceStore.mode(
        spaces.pathsFor(AppSpaces.local).filesDir,
      ),
    );
    addTearDown(initialTheme.dispose);

    AppScopeState scope() => tester.state<AppScopeState>(find.byType(AppScope));
    Future<AppScopeState> ready() async {
      final state = (await tester.runAsync(() async {
        await tester.pump();
        final opened = scope();
        await opened.ready;
        // 首页会读 sync.json。让文件读取与下一个空间操作在同一真实异步区完成，
        // 避免组件测试暂停微任务时仍持有 Windows 文件句柄。
        await tester.pump();
        return opened;
      }))!;
      return state;
    }

    await tester.runAsync(
      () => tester.pumpWidget(
        ZhixinApp(
          spaces: spaces,
          themeMode: initialTheme,
          serverClientFactory: (base) =>
              ServerClient(baseUrl: base, httpClient: fake.client),
        ),
      ),
    );
    final local = await ready();
    await tester.runAsync(() async {
      await local.themeMode.select(ThemeMode.dark);
      await File('${local.paths.filesDir}/本机.jpg').writeAsString('local');
      await local.accountServices.account.setServerBaseUrl(
        'http://server.test',
      );
      await local.accountServices.account.register(
        identifier: 'a@example.com',
        password: 'password123',
        code: '123456',
      );
    });
    final first = await ready();
    expect(first.spaceId, isNot(AppSpaces.local));
    expect(first.themeMode.value, ThemeMode.dark);
    await tester.runAsync(() async {
      expect(await File('${first.paths.filesDir}/本机.jpg').exists(), isTrue);
      await first.accountServices.sync.syncNow();
      await first.accountServices.account.setAutoSync(false);
      await first.accountServices.account.register(
        identifier: 'other@example.com',
        password: 'password123',
        code: '123456',
      );
    });
    final other = await ready();
    expect(other.spaceId, isNot(first.spaceId));
    await tester.runAsync(() async {
      expect(await File('${other.paths.filesDir}/本机.jpg').exists(), isFalse);
      final account = other.accountServices.account;
      expect((await account.savedAccounts()).single.label, 'a@example.com');
      expect((await account.snapshot()).displayLabel, 'other@example.com');
      await account.switchAccount(first.spaceId);
    });
    final resumed = await ready();
    expect(resumed.spaceId, first.spaceId);
    await tester.runAsync(() async {
      final account = resumed.accountServices.account;
      expect((await account.snapshot()).displayLabel, 'a@example.com');
      expect(await account.autoSync(), isFalse);
      expect(
        (await resumed.accountServices.sync.status()).needsBootstrap,
        isFalse,
      );
      await resumed.deleteLocalSpace(other.spaceId);
      expect(await account.savedAccounts(), isEmpty);
      await account.logout();
    });
    final secondLocal = await ready();
    expect(secondLocal.spaceId, AppSpaces.local);
    expect(secondLocal.themeMode.value, ThemeMode.system);
    await tester.runAsync(() async {
      expect(
        await File('${secondLocal.paths.filesDir}/本机.jpg').exists(),
        isFalse,
      );
      await secondLocal.accountServices.account.register(
        identifier: 'b@example.com',
        password: 'password123',
        code: '123456',
      );
    });
    final second = await ready();
    expect(second.spaceId, isNot(first.spaceId));
    await tester.runAsync(() async {
      expect(await File('${second.paths.filesDir}/本机.jpg').exists(), isFalse);
      await second.accountServices.account.logout(deleteSpace: true);
    });
    final thirdLocal = await ready();
    await tester.runAsync(() async {
      expect(await Directory(second.paths.filesDir).exists(), isFalse);
      await File('${thirdLocal.paths.filesDir}/未登录.jpg').writeAsString('guest');
      await thirdLocal.accountServices.account.login(
        identifier: 'a@example.com',
        password: 'password123',
      );
    });
    final reopened = await ready();
    expect(reopened.spaceId, first.spaceId);
    expect(reopened.themeMode.value, ThemeMode.dark);
    await tester.runAsync(() async {
      expect(
        (await reopened.accountServices.sync.status()).needsBootstrap,
        isFalse,
      );
      expect(
        await File('${reopened.paths.filesDir}/未登录.jpg').exists(),
        isFalse,
      );
      fake.cloudClearConflicts = 1;
      await expectLater(
        reopened.clearAllData(password: 'password123'),
        throwsA(isA<ServerProblem>()),
      );
      expect(await reopened.accountServices.account.autoSync(), isFalse);
      await reopened.clearAllData(password: 'password123');
    });
    final cleared = await ready();
    expect(cleared.spaceId, first.spaceId);
    expect(cleared.themeMode.value, ThemeMode.system);
    await tester.runAsync(() async {
      expect(
        (await cleared.accountServices.account.snapshot()).signedIn,
        isTrue,
      );
      expect(await File('${cleared.paths.filesDir}/本机.jpg').exists(), isFalse);
      await cleared.accountServices.account.deleteAccount(
        password: 'password123',
      );
    });
    final returned = await ready();
    expect(returned.spaceId, AppSpaces.local);
    await tester.runAsync(() async {
      expect(await Directory(first.paths.filesDir).exists(), isFalse);
      expect(await File('${returned.paths.filesDir}/未登录.jpg').exists(), isTrue);
      await returned.closeSpace();
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('登录换空间之后首页自己读到账号空间的内容，不留下未接的异常', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('zhixin-space-reopen'),
    ))!;
    AppScopeState? scope;
    addTearDown(() => closeAppScope(scope, root));
    await tester.runAsync(() => disableTelemetryForTests(root.path));
    final spaces = AppSpaces(AppPaths(root.path, cacheDir: root.path));
    final fake = FakeServer();
    final themeMode = ThemePreferenceController.mode(
      store: ThemePreferenceStore.mode(
        spaces.pathsFor(AppSpaces.local).filesDir,
      ),
    );
    addTearDown(themeMode.dispose);

    Future<AppScopeState> ready() async {
      final state = (await tester.runAsync(() async {
        await tester.pump();
        final opened = tester.state<AppScopeState>(find.byType(AppScope));
        await opened.ready;
        return opened;
      }))!;
      await tester.pump();
      return state;
    }

    await tester.runAsync(
      () => tester.pumpWidget(
        ZhixinApp(
          spaces: spaces,
          themeMode: themeMode,
          serverClientFactory: (base) =>
              ServerClient(baseUrl: base, httpClient: fake.client),
        ),
      ),
    );
    scope = await ready();

    await tester.runAsync(() async {
      await scope!.accountServices.account.setServerBaseUrl(
        'http://server.test',
      );
      await scope!.accountServices.account.register(
        identifier: 'reopen@example.com',
        password: 'password123',
        code: '123456',
      );
    });
    final accountSpace = await ready();
    scope = accountSpace;
    expect(accountSpace.spaceId, isNot(AppSpaces.local));
    await tester.runAsync(
      () => accountSpace.testing.conversations.create(title: '账号空间的讨论'),
    );
    // 退出登录紧跟在开库之后：换空间与启动装配排的那次同步检查会撞在一起，
    // 读到已经关掉的库不能变成没人接的异常。
    await tester.runAsync(() => accountSpace.accountServices.account.logout());
    final backLocal = await ready();
    scope = backLocal;
    expect(backLocal.spaceId, AppSpaces.local);

    await tester.runAsync(
      () => backLocal.accountServices.account.login(
        identifier: 'reopen@example.com',
        password: 'password123',
      ),
    );
    scope = await ready();

    // 不点底栏任何一栏：首页应当在重建之后自己读到账号空间的内容。
    for (var i = 0; i < 300 && find.text('账号空间的讨论').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.text('账号空间的讨论'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
