import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/feedback_page.dart';
import 'package:zhixin/ui/features/mine_page.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// “我的”页的次级入口与导出备份：入口把对应页面推上去，回来之后重读账号状态；
/// 导出本地备份分保存成功、取消与失败三种结果。
void main() {
  registerWorkspaceTests();

  const exportChannel = MethodChannel('com.zhixin.app/data_package');

  /// 导出要写压缩包再等系统保存，真实异步比一帧长；这里按轮推进到提示出现。
  /// 短提示几秒就自动收起，等它就停在出现的那一轮，不能一直推到底。
  Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
    for (var round = 0; round < 80; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待提示超时：$finder');
  }

  /// 导出结束的判据是那一行的小转圈消失；提示不一定出现。
  Future<void> pumpUntilExportDone(WidgetTester tester) async {
    for (var round = 0; round < 80; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      if (round > 3 &&
          find.byType(forui.FCircularProgress).evaluate().isEmpty) {
        return;
      }
    }
    fail('等待导出结束超时');
  }

  Finder mineRow(String title) => find.descendant(
    of: find.byType(MinePage),
    matching: find.widgetWithText(GroupRow, title),
  );

  testWidgets('导出本地备份：保存成功给一句提示，取消不提示，失败说明本机数据没动', (tester) async {
    String? savedPath = '/tmp/zhixin-backup.zhixin.zip';
    Object? saveError;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(exportChannel, (call) async {
      if (call.method != 'save') return null;
      if (saveError case final error?) throw error;
      return savedPath;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(exportChannel, null));

    await openApp(tester, size: const Size(390, 1600));
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text(tabMine),
      ),
    );
    await settle(tester);
    expect(find.byType(MinePage), findsOneWidget);

    await tester.tap(mineRow('导出本地备份'));
    await pumpUntil(tester, find.text('已导出本地备份包'));
    expect(find.text('已导出本地备份包'), findsOneWidget);
    await settle(tester);

    // 用户在系统保存对话框里取消：没有保存位置，也不给“已导出”。
    savedPath = null;
    await tester.tap(mineRow('导出本地备份'));
    await pumpUntilExportDone(tester);
    expect(find.text('已导出本地备份包'), findsNothing);
    await settle(tester);

    // 保存这一步报错：说明本机学习数据没有改动。
    saveError = PlatformException(code: 'save_failed', message: '磁盘已满');
    await tester.tap(mineRow('导出本地备份'));
    await pumpUntil(tester, find.textContaining('导出本地备份包没有完成'));
    expect(find.textContaining('导出本地备份包没有完成'), findsOneWidget);
    expect(find.textContaining('本机学习数据没有改动'), findsOneWidget);
    expect(find.textContaining('磁盘已满'), findsNothing);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('另存阅读副本经系统保存，缺少附件可先取消，返回保留已有数据', (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final saves = <String>[];
    String? document;
    messenger.setMockMethodCallHandler(exportChannel, (call) async {
      if (call.method != 'save') return null;
      final path = call.arguments['path'] as String;
      final bytes = File(path).readAsBytesSync();
      final package = ZipDecoder().decodeBytes(bytes);
      document = utf8.decode(package.findFile('index.html')!.readBytes()!);
      expect(package.findFile('zhixin.db'), isNull);
      expect(call.arguments['fileName'], 'zhixin-reading.zip');
      saves.add(path);
      return 'content://test/reading';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(exportChannel, null));
    await openApp(tester, size: const Size(390, 1600));
    const title = '独立与互斥';
    await tester.runAsync(() => scope!.testing.questions.create(stem: title));
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text(tabMine),
      ),
    );
    await settle(tester);
    final export = mineRow('另存阅读副本');
    await tester.ensureVisible(export);
    await settle(tester);
    await tester.tap(export);
    await pumpUntil(tester, find.text('已另存阅读副本，解压后打开 index.html'));
    expect(saves, hasLength(1));
    expect(document, contains(title));
    expect(File(saves.single).existsSync(), isFalse);
    await settle(tester);
    final qid = await tester.runAsync(
      () => scope!.testing.questions.create(
        stem: '尚未下载的题图',
        imageHashes: ['a' * 64],
      ),
    );
    await tester.tap(export);
    await pumpUntil(tester, find.textContaining('有 1 个附件不在本机'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(saves, hasLength(1));
    await tester.tap(export);
    await pumpUntil(tester, find.text('只保存已有内容'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('只保存已有内容'));
    await pumpUntil(tester, find.text('已另存阅读副本，解压后打开 index.html'));
    expect(saves, hasLength(2));
    expect(document, contains('本机缺少这张图片'));
    expect(document, contains('尚未下载的题图'));
    expect(File(saves.last).existsSync(), isFalse);
    final q = await tester.runAsync(() => scope!.testing.questions.byId(qid!));
    expect(q!.imageHashes, ['a' * 64]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('阅读副本确认期间切换空间，不再调起系统保存器', (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(exportChannel, (call) async {
      calls++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(exportChannel, null));
    await openApp(tester, size: const Size(340, 780));
    await tester.runAsync(
      () =>
          scope!.testing.questions.create(stem: '原空间', imageHashes: ['b' * 64]),
    );
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text(tabMine),
      ),
    );
    await settle(tester);
    final export = mineRow('另存阅读副本');
    await tester.ensureVisible(export);
    await settle(tester);
    await preview(tester, 'reading-entry');
    await tester.tap(export);
    await pumpUntil(tester, find.text('只保存已有内容'));
    await tester.pump(const Duration(milliseconds: 600));
    await preview(tester, 'reading-missing');
    await tester.runAsync(() => scope!.closeSpace());
    await tester.pump();
    if (find.text('只保存已有内容').evaluate().isNotEmpty) {
      await tester.tap(find.text('只保存已有内容'));
    }
    await settle(tester);
    expect(calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('反馈入口打开反馈页，返回之后仍在我的页', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await openMineEntry(tester, '反馈');

    expect(find.byType(FeedbackPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(FeedbackPage), findsNothing);
    expect(find.byType(MinePage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('登录之后账号管理打开账号页，不再重复显示账号与同步管理入口', (tester) async {
    useFakeSecureStorage();
    final server = FakeServer();
    final navigator = GlobalKey<NavigatorState>();
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 2000),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    await tester.runAsync(() async {
      await scope!.accountServices.account.register(
        identifier: 'mine-entries@example.com',
        password: 'password123',
        code: '123456',
      );
      await scope!.accountServices.account.setAutoSync(false);
    });
    final active = ValueNotifier<int>(3);
    addTearDown(active.dispose);
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => MinePage(activeTab: active)),
    );
    await waitFor(tester, find.text('账号管理'), rounds: 300);
    await settle(tester);

    expect(mineRow('账号与同步管理'), findsNothing);
    await tester.tap(find.widgetWithText(forui.FButton, '账号管理'));
    await settle(tester);
    expect(find.byType(AccountPage), findsOneWidget);
    navigator.currentState!.pop();
    await settle(tester);
    expect(find.byType(AccountPage), findsNothing);
    // 从账号页回来之后账号卡照常在，读的是登录与同步状态的最新值。
    expect(find.text('立即同步'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
