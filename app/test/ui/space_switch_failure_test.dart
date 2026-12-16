import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/platform/app_paths.dart';
import 'package:zhixin/ui/home_shell.dart';
import 'package:zhixin/ui/zhixin_dialog.dart';

import '../support/app_scope_teardown.dart';
import '../support/fake_server.dart';
import '../support/telemetry.dart';
import '../support/ui_harness.dart';

class _ControlledSpaces extends AppSpaces {
  _ControlledSpaces(super.device);

  Completer<void>? pauseNextDelete;
  Completer<void>? deleteEntered;
  bool failNextDelete = false;
  bool failNextOpen = false;

  @override
  Future<void> delete(String id) async {
    final entered = deleteEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    final pause = pauseNextDelete;
    if (pause != null) {
      pauseNextDelete = null;
      await pause.future;
    }
    if (failNextDelete) {
      failNextDelete = false;
      throw const FileSystemException('模拟删除空间目录失败');
    }
    await super.delete(id);
  }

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
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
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
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done, isTrue);
    await tester.pump();
    return state;
  }

  testWidgets('空间切换途中阻止旧弹窗提交与返回，删除失败回到完整原空间，删后打开失败进入恢复页而不新建空库', (tester) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('zhixin_space_switch_fail_'),
    ))!;
    addTearDown(() => closeAppScope(null, root));
    await tester.runAsync(() => disableTelemetryForTests(root.path));

    final fake = FakeServer();
    final spaces = _ControlledSpaces(AppPaths(root.path, cacheDir: root.path));
    await tester.runAsync(() => spaces.open(AppSpaces.local));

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

    var scope = tester.state<AppScopeState>(find.byType(AppScope));
    final originalDir = scope.paths.filesDir;
    await tester.runAsync(() => scope.study.plan.addGoal(title: '原空间目标'));
    await tester.pump();

    // 打开一个旧弹窗，并在触发切换（暂停于删除前）期间尝试点击旧弹窗按钮与返回键。
    var dialogTappedDuringSwitch = false;
    final homeContext = tester.element(find.byType(HomeShell));
    unawaited(
      showZhixinAlert<void>(
        context: homeContext,
        title: '旧弹窗',
        content: const Text('测试旧弹窗提交'),
        actions: [
          forui.FButton(
            onPress: () => dialogTappedDuringSwitch = true,
            child: const Text('旧弹窗确认'),
          ),
        ],
      ),
    );
    await tester.pump();
    expect(find.text('旧弹窗确认'), findsOneWidget);

    final deletePause = Completer<void>();
    final deleteEntered = Completer<void>();
    spaces.pauseNextDelete = deletePause;
    spaces.deleteEntered = deleteEntered;
    spaces.failNextDelete = true;

    final failedDeleteFuture = scope.deleteLocalSpace(AppSpaces.local);
    for (var round = 0; round < 600 && !deleteEntered.isCompleted; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(deleteEntered.isCompleted, isTrue);
    await tester.pump();

    // 切换进行中：点击旧弹窗按钮被挡住，系统返回键也不能弹出旧弹窗。
    await tester.tap(find.text('旧弹窗确认'), warnIfMissed: false);
    await tester.pump();
    expect(dialogTappedDuringSwitch, isFalse, reason: '切换过程中应阻止旧弹窗交互');
    final popped = await tester.binding.handlePopRoute();
    expect(popped, isTrue, reason: '切换过程中应拦截返回手势与返回键');
    expect(find.text('旧弹窗确认'), findsOneWidget);

    // 1. 删除前失败：放行后应回到完整的原空间，数据完好，不丢失记录。
    deletePause.complete();
    Object? deleteErr;
    var deleteDone = false;
    failedDeleteFuture.then<void>(
      (_) {
        deleteDone = true;
      },
      onError: (Object error, StackTrace _) {
        deleteErr = error;
        deleteDone = true;
      },
    );
    for (var round = 0; round < 600 && !deleteDone; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(deleteDone, isTrue);
    expect(deleteErr, isA<FileSystemException>());
    await pumpUntilFinder(tester, find.byType(AppScope));
    scope = await waitReady(
      tester,
      tester.state<AppScopeState>(find.byType(AppScope)),
    );
    final restoredGoals = await tester.runAsync(
      () => scope.testing.tasks.goals(),
    );
    expect(restoredGoals!.map((g) => g.title), contains('原空间目标'));

    // 2. 删除已完成、打开新空间失败：进入恢复页，且绝不在已删目录重建空库。
    spaces.failNextOpen = true;
    Object? openErr;
    var openDone = false;
    scope
        .deleteLocalSpace(AppSpaces.local)
        .then<void>(
          (_) {
            openDone = true;
          },
          onError: (Object error, StackTrace _) {
            openErr = error;
            openDone = true;
          },
        );
    for (var round = 0; round < 600 && !openDone; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(openDone, isTrue);
    expect(openErr, isA<FileSystemException>());
    await tester.pump();

    expect(find.text('本机空间未能打开'), findsOneWidget);
    expect(find.byType(AppScope), findsNothing);
    expect(
      Directory(originalDir).existsSync(),
      isFalse,
      reason: '删除已完成后绝不在已删目录新建空库冒充回滚',
    );

    // 点击重试打开目标空间，可干净恢复进入首页。
    await tester.tap(find.text('重试打开目标空间'));
    await pumpUntilFinder(tester, find.byType(AppScope));
    scope = await waitReady(
      tester,
      tester.state<AppScopeState>(find.byType(AppScope)),
    );
    expect(find.byType(HomeShell), findsOneWidget);
    expect(await tester.runAsync(() => scope.testing.tasks.goals()), isEmpty);

    await tester.pump(const Duration(seconds: 1));
    var closed = false;
    scope.closeSpace().then<void>(
      (_) {
        closed = true;
      },
      onError: (Object _, StackTrace _) {
        closed = true;
      },
    );
    for (var round = 0; round < 200 && !closed; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(closed, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
