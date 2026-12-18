import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/encrypted_package.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/platform/data_package_export.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/mine_page.dart';
import 'package:zhixin/ui/features/restore_flow.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';

import 'workspace_support.dart';
import '../support/restore_helpers.dart';

void main() {
  registerWorkspaceTests();

  testWidgets('生产装配的仓库受数据库独占访问协调', (tester) async {
    await openApp(tester);

    await tester.runAsync(() async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final lock = scope!.testing.gate.exclusive(() async {
        entered.complete();
        await release.future;
      });
      await entered.future;

      var writeFinished = false;
      final write = scope!.testing.tasks
          .createGoal(title: '恢复期间的新目标')
          .then((_) => writeFinished = true);
      await Future<void>.delayed(Duration.zero);
      expect(writeFinished, isFalse);

      release.complete();
      await lock;
      await write;
      expect(writeFinished, isTrue);
    });
  });

  testWidgets('手动导出只向平台传临时文件路径，恢复后仓库可以继续读写', (tester) async {
    await openApp(tester);

    await tester.runAsync(() async {
      final beforeId = await scope!.testing.tasks.createGoal(title: '恢复前保留目标');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('com.zhixin.app/data_package');
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final exported = File('${directory.path}/export.zip');
      late File temporary;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'save');
        final arguments = call.arguments as Map;
        expect(arguments.keys, unorderedEquals(['path', 'fileName']));
        expect(arguments['fileName'], 'zhixin-backup.zhixin.zip');
        temporary = File(arguments['path'] as String);
        await temporary.writeAsBytes(await scope!.data.exportPackage());
        await temporary.copy(exported.path);
        return 'content://test/export.zip';
      });
      final uri = await saveDataPackage(
        fileName: 'zhixin-backup.zhixin.zip',
        writePackage: (path) async {
          final bytes = await scope!.data.exportPackage();
          await File(path).writeAsBytes(bytes, flush: true);
        },
      );
      expect(uri, 'content://test/export.zip');
      expect(await temporary.parent.exists(), isFalse);

      final restoredBytes = await restoreFromBytes(
        scope!.data,
        await exported.readAsBytes(),
      );
      expect(restoredBytes.isSuccess, isTrue);

      expect((await scope!.testing.tasks.goalById(beforeId))?.title, '恢复前保留目标');
      final afterId = await scope!.testing.tasks.createGoal(title: '恢复后新增目标');
      expect((await scope!.testing.tasks.goalById(afterId))?.title, '恢复后新增目标');

      // 再次从同一个导出包恢复，回到恢复前的数据。
      final restoredAgain = await restoreFromBytes(
        scope!.data,
        await exported.readAsBytes(),
      );
      expect(restoredAgain.isSuccess, isTrue);
      expect(await scope!.testing.tasks.goalById(afterId), isNull);
      expect((await scope!.testing.tasks.goalById(beforeId))?.title, '恢复前保留目标');
    });
  });

  testWidgets('本机录入图片题，清空图片缓存后从数据包恢复原图与草稿', (tester) async {
    await openApp(tester);
    late Uint8List bytes;
    late String hash;
    late File cached;
    await tester.runAsync(() async {
      final state = scope!;
      bytes = Uint8List.fromList([1, 2, 3, 4]);
      hash = AssetStore.hashBytes(bytes);
      final images = await Directory(state.paths.imagesDir)
          .create(recursive: true);
      final original = await File('${images.path}/capture.jpg')
          .writeAsBytes(bytes);
      final id = await state.chat.learning.capture(
        stem: '',
        imagePaths: ['capture.jpg'],
      );
      final view = await state.chat.learning.loadQuestion(id);
      expect(view.question.imageHashes, [hash]);
      final exportedBytes = await state.data.exportPackage();
      await original.delete();
      cached = File('${images.path}/$hash');
      if (await cached.exists()) await cached.delete();
      await deleteRows(
        state.testing.db,
        'question',
        where: 'id = ?',
        whereArgs: [id],
      );

      final restored = await restoreFromBytes(state.data, exportedBytes);
      expect(restored.isSuccess, isTrue);
      final loaded = await state.chat.learning.loadQuestion(id);
      expect(loaded.openAttempt!.id, view.openAttempt!.id);
      expect(loaded.question.imageHashes, [hash]);
    });
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      if (cached.existsSync()) break;
    }
    expect(await tester.runAsync(cached.readAsBytes), bytes);
  });

  testWidgets('恢复之后迟到的提示不写进恢复后的数据', (tester) async {
    final ai = DelayedHelpAi();
    await openApp(tester, ai: ai, size: const Size(390, 1200));

    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '求条件概率'),
    ))!;
    final bytes = (await tester.runAsync(() => scope!.data.exportPackage()))!;
    final attemptId = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!.id;

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    await tester.tap(find.text('求条件概率'));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);

    await tester.tap(find.text('要提示 L1'));
    for (var i = 0; i < 80 && !ai.entered.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    }
    expect(ai.entered.isCompleted, isTrue);

    await tester.runAsync(() => restoreFromBytes(scope!.data, bytes));
    ai.resume.complete();
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      if (find.textContaining('数据已恢复或清空').evaluate().isNotEmpty) break;
    }

    expect(find.textContaining('数据已恢复或清空'), findsOneWidget);
    expect(find.text('恢复之后才回来的提示'), findsNothing);
    final attempt = await tester.runAsync(
      () => scope!.testing.attempts
          .byId(attemptId)
          .timeout(const Duration(seconds: 10)),
    );
    expect(attempt!.maxHintLevel, 0);
    expect(tester.takeException(), isNull);
    await settle(tester);
  });

  testWidgets('截止时间保存后立即生效，内部设置不留下操作回执', (tester) async {
    await openApp(tester);
    await openMineEntry(tester, '设置');
    final cutoffField = selectField<int>('每天的截止时间');
    await scrollSettingsTo(tester, cutoffField);
    expect(scope!.timePolicy.cutoffHour, 4);

    final receiptsBefore = await tester.runAsync(
      () => scope!.testing.receipts.active(),
    );
    await scrollSettingsTo(tester, cutoffField);
    await tester.tap(cutoffField);
    await settle(tester);
    await tester.tap(find.text('0 点').last);
    await settle(tester);
    await tester.pumpAndSettle();
    expect(scope!.timePolicy.cutoffHour, 0);

    final receiptsAfter = await tester.runAsync(
      () => scope!.testing.receipts.active(),
    );
    expect(receiptsAfter, hasLength(receiptsBefore!.length));
    expect(scope!.timePolicy.cutoffHour, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导出加密备份先设口令：太短或两次不一致都不导出', (tester) async {
    await openApp(tester);
    await openMineEntry(tester, '导出加密备份');
    expect(find.byType(ZhixinDialogLayout), findsOneWidget);
    expect(find.text('口令'), findsOneWidget);
    expect(find.text('确认口令'), findsOneWidget);
    expect(find.byType(EditableText), findsNWidgets(2));

    await tester.enterText(find.byType(EditableText).at(0), 'short');
    await tester.enterText(find.byType(EditableText).at(1), 'short');
    await tester.tap(find.widgetWithText(forui.FButton, '导出'));
    await tester.pumpAndSettle();
    expect(find.text('口令至少 8 位'), findsOneWidget);
    expect(find.byType(ZhixinDialogLayout), findsOneWidget);

    await tester.enterText(find.byType(EditableText).at(0), 'zhixin-password');
    await tester.enterText(find.byType(EditableText).at(1), 'zhixin-passwords');
    await tester.tap(find.widgetWithText(forui.FButton, '导出'));
    await tester.pumpAndSettle();
    expect(find.text('两次输入的口令不一致'), findsOneWidget);
    expect(find.byType(ZhixinDialogLayout), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.byType(ZhixinDialogLayout), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加密备份包先问口令，口令不对可重输，正确后进入确认', (tester) async {
    await openApp(tester);
    const password = 'zhixin-password-8';
    late Directory work;
    final encryptedPath = await tester.runAsync(() async {
      final zip = await scope!.data.exportPackage();
      work = await Directory.systemTemp.createTemp('zhixin_enc_restore_');
      final source = File('${work.path}/source.zip');
      final target = File('${work.path}/source.zhixin.enc');
      await source.writeAsBytes(zip, flush: true);
      await const EncryptedPackage(
        memoryKib: 8,
        iterations: 1,
        parallelism: 1,
        chunkBytes: 4096,
      ).encryptFile(
        sourcePath: source.path,
        targetPath: target.path,
        password: password,
      );
      return target.path;
    });
    addTearDown(() async {
      try {
        if (await work.exists()) await work.delete(recursive: true);
      } on FileSystemException {
        // 临时目录清理失败不影响断言。
      }
    });
    expect(encryptedPath, isNotNull);

    await tester.tap(find.text(tabMine).last);
    await settle(tester);
    final context = tester.element(find.byType(MinePage));
    final future = runPackageRestore(context, presetPath: encryptedPath);
    var completed = false;
    unawaited(future.then<void>((_) => completed = true));

    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 120 && finder.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
    }

    await waitFor(find.text('输入备份包口令'));
    expect(find.text('输入备份包口令'), findsOneWidget);
    await tester.enterText(find.byType(EditableText).last, 'wrong-password-8');
    await tester.tap(find.widgetWithText(forui.FButton, '解密'));

    await waitFor(find.text('无法解开加密备份包'));
    expect(find.text('无法解开加密备份包'), findsOneWidget);
    expect(find.textContaining('密码不正确或数据包已损坏'), findsOneWidget);

    await tester.tap(find.text('重新输入口令'));
    await waitFor(find.text('口令不正确'));
    expect(find.text('口令不正确'), findsOneWidget);
    await tester.enterText(find.byType(EditableText).last, password);
    await tester.tap(find.widgetWithText(forui.FButton, '解密'));

    await waitFor(find.text('确认整库恢复？'));
    expect(find.text('确认整库恢复？'), findsOneWidget);
    expect(find.textContaining('ZHIXIN-ENC-1，口令验证通过'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await tester.pumpAndSettle();
    // 取消后的暂存清理在后台 isolate 进行；真实事件循环完成之后还要 pump，
    // 把完成回调送回测试的 fake async 区域。
    for (var index = 0; index < 100 && !completed; index++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(completed, isTrue, reason: '取消后预检产物应当清理并返回');
    final result = await tester.runAsync(() => future);
    expect(result, isNull);
    expect(tester.takeException(), isNull);
  });
}
