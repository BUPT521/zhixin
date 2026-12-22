import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/platform/app_paths.dart';
import 'package:zhixin/ui/features/home_shell.dart';

import '../support/app_scope_teardown.dart';
import '../support/fake_server.dart';
import '../support/telemetry.dart';
import '../support/ui_harness.dart';

/// 空间恢复页：删除当前空间之后打不开目标空间时，可以改用本机空间或设备上的
/// 其它可用空间，重试再次失败时留在恢复页并给出原因。
class _RecoverableSpaces extends AppSpaces {
  _RecoverableSpaces(super.device);

  bool failNextOpen = false;

  @override
  Future<void> open(String id, {bool adoptLocal = false, String? label}) async {
    if (failNextOpen) {
      failNextOpen = false;
      throw const FileSystemException('模拟打开目标空间失败');
    }
    await super.open(id, adoptLocal: adoptLocal, label: label);
  }
}

void main() {
  setUp(useFakeSecureStorage);

  Future<void> pumpUntilFinder(WidgetTester tester, Finder finder) async {
    for (var round = 0; round < 600 && finder.evaluate().isEmpty; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(finder, findsOneWidget);
  }

  Future<AppScopeState> waitReady(
    WidgetTester tester,
    AppScopeState state,
  ) async {
    var done = false;
    state.ready.whenComplete(() => done = true);
    for (var round = 0; round < 600 && !done; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done, isTrue);
    await tester.pump();
    return state;
  }

  Future<AppScopeState> idleAppScope(WidgetTester tester) async {
    await pumpUntilFinder(tester, find.byType(AppScope));
    return waitReady(
      tester,
      tester.state<AppScopeState>(find.byType(AppScope)),
    );
  }

  testWidgets(
    '空间恢复页可以改用本机空间与设备上的其它空间，重试仍失败时留在恢复页',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('zhixin_space_recovery_'),
      ))!;
      addTearDown(() => closeAppScope(null, root));
      await tester.runAsync(() => disableTelemetryForTests(root.path));

      final fake = FakeServer();
      final spaces = _RecoverableSpaces(
        AppPaths(root.path, cacheDir: root.path),
      );
      await tester.runAsync(() => spaces.open(AppSpaces.local));
      final extraSpace = List.filled(32, 'c').join();
      await tester.runAsync(() => spaces.open(extraSpace, label: '账号空间丙'));
      final targetSpace = List.filled(32, 'b').join();

      await tester.runAsync(() async {
        await tester.pumpWidget(
          ZhixinApp(
            spaces: spaces,
            spaceId: AppSpaces.local,
            serverClientFactory: (base) =>
                ServerClient(baseUrl: base, httpClient: fake.client),
          ),
        );
        final initial = tester.state<AppScopeState>(find.byType(AppScope));
        await initial.ready;
      });
      await tester.pump();
      expect(find.byType(HomeShell), findsOneWidget);

      Future<void> failIntoRecovery() async {
        final scope = tester.state<AppScopeState>(find.byType(AppScope));
        spaces.failNextOpen = true;
        Object? error;
        var done = false;
        scope
            .widget
            .changeSpace!(targetSpace, adoptLocal: false, deleteCurrent: true)
            .then<void>(
              (_) {
                done = true;
              },
              onError: (Object e, StackTrace _) {
                error = e;
                done = true;
              },
            );
        for (var round = 0; round < 600 && !done; round++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(done, isTrue);
        expect(error, isA<FileSystemException>());
        await tester.pump();
        expect(find.text('本机空间未能打开'), findsOneWidget);
        expect(find.byType(AppScope), findsNothing);
      }

      // 1. 删除本机空间后打不开目标空间：恢复页列出设备上的其它账号空间。
      await failIntoRecovery();
      expect(find.text('重试打开目标空间'), findsOneWidget);
      expect(find.text('使用本机空间'), findsOneWidget);
      // 可用空间是从设备目录里异步读出来的，多推进几轮等它列出来。
      await pumpUntilFinder(tester, find.text('打开「账号空间丙」'));

      // 2. 重试打开目标空间仍然失败：留在恢复页，按钮恢复可点，不新建空库。
      spaces.failNextOpen = true;
      await tester.tap(find.text('重试打开目标空间'));
      await tester.pump();
      await tester.pump();
      expect(find.text('本机空间未能打开'), findsOneWidget);
      expect(find.text('重试打开目标空间'), findsOneWidget);
      expect(find.text('正在打开…'), findsNothing);
      expect(find.byType(AppScope), findsNothing);
      expect(
        Directory(spaces.pathsFor(targetSpace).filesDir).existsSync(),
        isFalse,
        reason: '打开失败不应在目标空间新建空目录',
      );

      // 3. 改用本机空间：重开一个空的本机空间并进入首页。
      await tester.tap(find.text('使用本机空间'));
      await pumpUntilFinder(tester, find.byType(AppScope));
      expect(find.text('本机空间未能打开'), findsNothing);
      expect(
        tester.state<AppScopeState>(find.byType(AppScope)).widget.spaceId,
        AppSpaces.local,
      );

      // 4. 再次删除当前空间失败进入恢复页，这一次改选设备上的其它空间。
      await failIntoRecovery();
      await pumpUntilFinder(tester, find.text('打开「账号空间丙」'));
      await tester.tap(find.text('打开「账号空间丙」'));
      final extraScope = await idleAppScope(tester);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(extraScope.widget.spaceId, extraSpace);
      expect(
        await tester.runAsync(() => extraScope.testing.tasks.goals()),
        isEmpty,
      );

      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => extraScope.closeSpace());
      await tester.pumpWidget(const SizedBox.shrink());
    },
    // 整页流程要开三次库；并行跑其它用例时放宽这个用例的等待上限。
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
