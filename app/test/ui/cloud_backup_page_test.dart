// 用假服务端核对上传、另存、恢复与删除。另存原包不得启动恢复或修改云端备份。

import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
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
  Future<void> openPage(
    WidgetTester tester, {
    int? initialSchema,
    Size size = const Size(390, 900),
  }) async {
    tester.view.physicalSize = size;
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
      if (initialSchema != null) {
        await scope!.accountServices.backups.upload();
        server.backups[server.userIdOf(email)]!.single.meta
          ..['schema_version'] = initialSchema
          ..['app_version'] = '0.0.1';
      }
    });
    await tester.runAsync(() async {
      await tester.pumpWidget(host(const CloudBackupPage()));
    });
    await settleFrames(tester, scope);
    await pumpUntil(tester, find.textContaining('整库快照'));
  }

  void mockSave(String? Function(File source, String name) save) {
    const channel = MethodChannel('com.zhixin.app/data_package');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'save');
      final args = (call.arguments as Map).cast<String, String>();
      return save(File(args['path']!), args['fileName']!);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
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
    await pumpUntil(tester, find.textContaining('点“重试”重新读取'));
    expect(find.textContaining('服务端暂时不可用'), findsOneWidget);
    expect(find.text('暂时无法显示备份列表。'), findsOneWidget);
    expect(find.text('还没有云端备份'), findsNothing);
    expect(find.text('服务端还没有这个账号的备份。'), findsNothing);

    await pumpUntil(tester, find.text('重试').hitTestable());
    await tester.tap(find.text('重试'));
    await pumpUntilGone(tester, find.textContaining('点“重试”重新读取'));

    expect(
      find.textContaining('点“重试”重新读取'),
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
    await pumpUntil(tester, find.textContaining('点“重试”重新上传'));

    expect(find.textContaining('服务端暂时不可用'), findsOneWidget);
    expect(find.text('服务端暂时不可用，请稍后再试，点“重试”重新上传。'), findsOneWidget);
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
    expect(find.textContaining('点“重试”重新上传'), findsNothing);
  });

  testWidgets('应用版本不同但结构相同时可选另存或恢复，另存只交付原包', (tester) async {
    await openPage(tester, initialSchema: zhixinSchemaVersion);
    final record = server.backups[server.userIdOf(email)]!.single;
    File? temporary;
    List<int>? saved;
    mockSave((source, name) {
      temporary = source;
      saved = source.readAsBytesSync();
      expect(
        name,
        matches(r'^zhixin-backup-\d{4}-\d\d-\d\d-\d{6}\.zhixin\.zip$'),
      );
      return 'content://test/backup';
    });

    expect(find.textContaining('未加密'), findsOneWidget);
    expect(find.textContaining('下载会使用网络流量'), findsOneWidget);
    await openMoreMenu(tester);
    expect(find.text('下载并恢复'), findsOneWidget);
    await tester.tap(find.text('另存到设备'));
    await pumpUntil(tester, find.textContaining('已另存备份包'));

    expect(saved, record.bytes);
    expect(temporary!.existsSync(), isFalse);
    expect(find.text('确认整库恢复？'), findsNothing);
    expect(server.backups[server.userIdOf(email)]!.single, same(record));
  });

  testWidgets('旧结构备份点按只另存，取消后保留原包并清理临时文件', (tester) async {
    await openPage(tester, initialSchema: zhixinSchemaVersion - 1);
    final record = server.backups[server.userIdOf(email)]!.single;
    File? temporary;
    mockSave((source, name) {
      temporary = source;
      expect(source.readAsBytesSync(), record.bytes);
      return null;
    });

    await tester.tap(find.textContaining('数据版本不同，仅可另存'));
    await pumpUntil(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            temporary != null &&
            widget is ZhixinIconButton &&
            widget.tooltip == '更多',
      ),
    );
    expect(temporary!.existsSync(), isFalse);
    expect(find.textContaining('已另存备份包'), findsNothing);
    expect(find.text('确认整库恢复？'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(server.backups[server.userIdOf(email)]!.single, same(record));
    await openMoreMenu(tester);
    expect(find.text('下载并恢复'), findsNothing);
    expect(find.text('另存到设备'), findsOneWidget);
  });

  testWidgets('小屏大字时长按旧版备份也能另存原包', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openPage(
      tester,
      initialSchema: zhixinSchemaVersion - 1,
      size: const Size(320, 640),
    );
    final record = server.backups[server.userIdOf(email)]!.single;
    List<int>? saved;
    mockSave((source, name) {
      saved = source.readAsBytesSync();
      return 'content://test/old-backup';
    });
    final row = find.textContaining('数据版本不同，仅可另存');
    await tester.scrollUntilVisible(
      row,
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await settleFrames(tester, scope);
    await tester.longPress(row);
    await settleFrames(tester, scope);

    expect(find.text('下载并恢复'), findsNothing);
    await tester.tap(find.text('另存到设备'));
    await pumpUntil(tester, find.textContaining('已另存备份包'));
    expect(saved, record.bytes);
    expect(find.text('确认整库恢复？'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统写入失败后重试仍然只另存，失败与成功都清理临时原包', (tester) async {
    await openPage(tester, initialSchema: zhixinSchemaVersion);
    final temporaries = <File>[];
    mockSave((source, name) {
      temporaries.add(source);
      if (temporaries.length == 1) {
        throw PlatformException(code: 'export_write_failed');
      }
      return 'content://test/backup';
    });
    await openMoreMenu(tester);
    await tester.tap(find.text('另存到设备'));
    await pumpUntil(tester, find.textContaining('本机数据和云端备份没有改动'));
    expect(temporaries.single.existsSync(), isFalse);
    await pumpUntil(tester, find.text('重试').hitTestable());
    await tester.tap(find.text('重试'));
    await pumpUntil(tester, find.textContaining('已另存备份包'));

    expect(temporaries, hasLength(2));
    expect(temporaries.last.existsSync(), isFalse);
    expect(find.text('确认整库恢复？'), findsNothing);
    expect(server.backups[server.userIdOf(email)]!, hasLength(1));
  });

  testWidgets('菜单打开后退出登录，旧列表不能再另存', (tester) async {
    await openPage(tester, initialSchema: zhixinSchemaVersion);
    mockSave((_, _) => fail('退出账号后不应打开系统保存器'));
    await openMoreMenu(tester);
    await tester.runAsync(() => scope!.accountServices.account.logout());
    await tester.tap(find.text('另存到设备'));
    await pumpUntil(tester, find.text('去登录'));
    expect(find.textContaining('共 1 份'), findsNothing);
    expect(server.backups[server.userIdOf(email)]!, hasLength(1));
  });

  testWidgets('没有 Android 系统保存器的平台不显示另存操作', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await openPage(tester, initialSchema: zhixinSchemaVersion);
      await openMoreMenu(tester);
      expect(find.text('另存到设备'), findsNothing);
      expect(find.text('下载并恢复'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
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
    await pumpUntil(tester, find.textContaining('可重试或换一份备份'));

    expect(find.textContaining('服务端暂时不可用'), findsOneWidget);
    expect(find.text('服务端暂时不可用，请稍后再试，可重试或换一份备份。'), findsOneWidget);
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
    expect(find.textContaining('可重试或换一份备份'), findsNothing);
    expect(server.backups[userId], hasLength(1));
  });
}
