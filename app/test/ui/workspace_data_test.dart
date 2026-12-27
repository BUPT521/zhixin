import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/platform/data_package_export.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/mine_page.dart';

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

    await tester.tap(find.text('要提示'));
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
    expect(find.byKey(const ValueKey('learning-stop-help')), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(find.text('要提示'), findsNothing);
    final restoredView = await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    );
    expect(restoredView!.recentMessages, isEmpty);
    final attempt = await tester.runAsync(
      () => scope!.testing.attempts
          .byId(attemptId)
          .timeout(const Duration(seconds: 10)),
    );
    expect(attempt!.usedHint, isFalse);
    expect(tester.takeException(), isNull);
    await settle(tester);
  });

  testWidgets('备份区只列出导出与恢复，保管提示和阅读方法不常驻', (tester) async {
    await openApp(tester);
    await tester.tap(find.text(tabMine).last);
    await settle(tester);

    final restoreEntry = find.text('从本地备份恢复');
    await tester.scrollUntilVisible(
      restoreEntry,
      200,
      scrollable: find
          .descendant(
            of: find.byType(MinePage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('未加密'), findsNothing);
    expect(find.text('导出本地备份'), findsOneWidget);
    expect(find.textContaining('index.html'), findsNothing);
    expect(find.text('另存阅读副本'), findsNothing);
    expect(find.text('导出加密备份'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
