// 云端备份页：上传、下载恢复与删除的失败说明与列表状态。
//
// 页面的上传、下载、删除都直接改服务端状态，失败之后最容易留下“界面说失败、
// 实际已经改了一半”的印象。这里用假服务端在页面层走一遍：失败时说明里要有
// 保留状态与下一步，列表与服务端都没有多出或少掉记录，本机数据不动。

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/features/cloud_backup_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';

import '../support/app_settle.dart';
import '../support/fake_server.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  const email = 'cloud-backup-ui@example.com';

  late FakeServer server;
  late Map<String, String> secrets;

  setUp(() async {
    secrets = {};
    server = FakeServer();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final args = (call.arguments as Map?)?.cast<String, Object?>() ?? {};
        final key = args['key'] as String?;
        switch (call.method) {
          case 'write':
            secrets[key!] = args['value']! as String;
            return null;
          case 'read':
            return secrets[key];
          case 'delete':
            secrets.remove(key);
            return null;
          case 'containsKey':
            return secrets.containsKey(key);
          case 'readAll':
            return secrets;
          case 'deleteAll':
            secrets.clear();
            return null;
        }
        return null;
      },
    );
  });

  /// 应用根照生产装配，页面作为根页；换了根页之后应用根的状态保留。
  Widget host(Widget home) => MaterialApp(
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
          themeAccent: ThemePreferenceController.accent(),
          themeMode: ThemePreferenceController.mode(),
          serverClientFactory: (baseUrl) =>
              ServerClient(baseUrl: baseUrl, httpClient: server.client),
          child: child!,
        ),
      ),
    ),
    home: home,
  );

  /// 推进帧与真异步，直到 [finder] 出现在树上；页面里的读写都在真异步区。
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 120,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待 $finder 出现超时');
  }

  /// 反过来的等待：推进到 [finder] 从树上消失，用来核对旧说明是否已经收起。
  Future<void> pumpUntilGone(
    WidgetTester tester,
    Finder finder, {
    int rounds = 120,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isEmpty) return;
    }
    fail('等待 $finder 消失超时');
  }

  /// 打开应用根并登录：先挂一个空白根页，登录之后再把云端备份页换上去。
  ///
  /// 页面只在第一次进入时读列表，先显示未登录状态时不能自己恢复成登录状态，
  /// 所以登录必须发生在页面挂上去之前。
  Future<void> openPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(host(const SizedBox.shrink()));
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: email,
        password: 'password123',
        code: '123456',
      );
    });
    await tester.runAsync(() async {
      await tester.pumpWidget(host(const CloudBackupPage()));
    });
    await settleFrames(tester, scope);
    await pumpUntil(tester, find.textContaining('整库快照'));
  }

  Future<void> openMoreMenu(WidgetTester tester) async {
    final trigger = find.byWidgetPredicate(
      (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
    );
    await pumpUntil(tester, trigger);
    expect(trigger, findsOneWidget, reason: '每份备份一个“更多”入口');
    await tester.tap(trigger);
    await settleFrames(tester, scope);
  }

  testWidgets('列表读取失败后重试成功，旧的失败说明收起', (tester) async {
    server.backupListFailures = 1;
    await openPage(tester);
    await pumpUntil(tester, find.textContaining('点“重试”重新读取备份列表'));
    expect(find.textContaining('服务端暂时不可用'), findsOneWidget);
    expect(find.text('暂时无法显示备份列表。'), findsOneWidget);
    expect(find.text('还没有云端备份'), findsNothing);
    expect(find.text('服务端还没有这个账号的备份。'), findsNothing);

    await pumpUntil(tester, find.text('重试').hitTestable());
    await tester.tap(find.text('重试'));
    await pumpUntilGone(tester, find.textContaining('点“重试”重新读取备份列表'));

    expect(
      find.textContaining('点“重试”重新读取备份列表'),
      findsNothing,
      reason: '重试成功之后旧的失败说明不再留在页面上',
    );
    expect(find.text('还没有云端备份'), findsOneWidget);
  });

  testWidgets('上传成功后列表读取失败，重试只刷新列表，不会重复上传', (tester) async {
    await openPage(tester);
    server.backupListFailures = 1;
    await tester.tap(find.text('上传当前数据'));
    await pumpUntil(tester, find.textContaining('备份已上传，无需重复上传'));
    expect(find.text('还没有云端备份'), findsNothing);
    expect(server.backups[server.userIdOf(email)], hasLength(1));

    await pumpUntil(tester, find.text('重试').hitTestable());
    await tester.tap(find.text('重试'));
    await pumpUntil(tester, find.textContaining('共 1 份'));
    expect(find.text('暂时无法显示备份列表。'), findsNothing);
    expect(server.backups[server.userIdOf(email)], hasLength(1));
  });

  testWidgets('上传失败时页面说明本机数据与已有备份没有改动，列表仍为空', (tester) async {
    await openPage(tester);
    expect(find.text('上传当前数据'), findsOneWidget);
    server.backupUploadFailures = 1;

    await tester.tap(find.text('上传当前数据'));
    await pumpUntil(tester, find.textContaining('本机数据与已有备份没有改动'));

    expect(find.textContaining('服务端暂时不可用'), findsOneWidget);
    expect(find.textContaining('点“重试”重新上传当前数据'), findsOneWidget);
    expect(find.text('还没有云端备份'), findsOneWidget);
    expect(
      server.backups[server.userIdOf(email)] ?? const <FakeBackup>[],
      isEmpty,
      reason: '上传失败不能在服务端留下半份备份',
    );

    await pumpUntil(tester, find.text('重试').hitTestable());
    await tester.tap(find.text('重试'));
    await pumpUntil(tester, find.textContaining('已上传备份'));
    expect(server.backups[server.userIdOf(email)], hasLength(1));
    expect(find.textContaining('本机数据与已有备份没有改动'), findsNothing);
  });

  testWidgets('删除成功后页面与服务端一起清空', (tester) async {
    await openPage(tester);
    await tester.tap(find.text('上传当前数据'));
    await pumpUntil(tester, find.textContaining('已上传备份'));
    final userId = server.userIdOf(email);
    expect(server.backups[userId], hasLength(1));

    await openMoreMenu(tester);
    await tester.tap(find.text('删除这份备份'));
    await settleFrames(tester, scope);
    expect(find.text('删除云端备份'), findsOneWidget, reason: '删除之前要先确认');
    await tester.enterText(find.byType(EditableText), 'password123');
    await tester.tap(find.widgetWithText(forui.FButton, '删除'));
    await pumpUntil(tester, find.textContaining('已删除这份云端备份'));
    await pumpUntil(tester, find.text('还没有云端备份'));

    expect(server.backups[userId] ?? const <FakeBackup>[], isEmpty);
  });

  testWidgets('下载失败时页面说明当前数据保留，服务端备份还在', (tester) async {
    await openPage(tester);
    await tester.tap(find.text('上传当前数据'));
    await pumpUntil(tester, find.textContaining('已上传备份'));
    final userId = server.userIdOf(email);
    expect(server.backups[userId], hasLength(1));
    server.backupDownloadFailures = 1;

    await openMoreMenu(tester);
    await tester.tap(find.text('下载并恢复'));
    await pumpUntil(tester, find.textContaining('当前数据保留'));

    expect(find.textContaining('服务端暂时不可用'), findsOneWidget);
    expect(find.textContaining('可以重试下载或选择另一份备份'), findsOneWidget);
    expect(server.backups[userId], hasLength(1), reason: '下载失败不能误删服务端那份备份');
    // 失败之后列表仍然列出这份备份，用户可以再试一次。
    expect(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
      ),
      findsOneWidget,
    );

    await pumpUntil(tester, find.text('重试').hitTestable());
    await tester.tap(find.text('重试'));
    await pumpUntil(tester, find.text('确认整库恢复？'));
    expect(find.textContaining('当前数据保留'), findsNothing);
    expect(server.backups[userId], hasLength(1));
  });
}
