// 录入一道题的流程：只填文字、空内容校验，以及题干重复时选原题继续作答
// 或放弃这次录入。表单与写入都走真实的应用作用域与临时库。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/capture_entry.dart';
import 'package:zhixin/ui/features/question_capture_button.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  late List<String> opened;

  setUp(() async {
    useFakeSecureStorage();
    opened = [];
  });

  /// 相册取图 → 框选 → 确认，走的是对话框里“相册”按钮的完整一轮。
  Future<void> addPhotoFromGallery(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('capture-pick-gallery')));
    await tester.pump();
    await waitFor(tester, find.text('框选题目'));
    // 取图副本读完之前底栏确认是空的，解析完才裁得动。
    await waitForGone(tester, find.byType(PageLoading));
    await waitForGone(tester, find.byType(forui.FCircularProgress));
    await tester.tap(find.byKey(const ValueKey('question-crop-confirm')));
    await waitForGone(tester, find.text('框选题目'));
    await tester.pumpAndSettle();
  }

  /// 推进到条件成立：录入要过表单、临时库与学习页回调，只有真实时间放行才走完。
  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() done, {
    String? reason,
  }) async {
    for (var round = 0; round < 400 && !done(); round++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(done(), isTrue, reason: reason);
  }

  /// 起一个应用根，从按钮打开“贴一道题”；保存成功的题目编号在这里收到。
  Future<void> openCapture(WidgetTester tester, {String? planItemId}) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 844),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => captureQuestion(
                context,
                planItemId: planItemId,
                onOpenLearning: (id) async => opened.add(id),
              ),
              child: const Text('贴一道题'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('贴一道题'));
    await tester.pumpAndSettle();
    expect(find.byType(forui.FDialog), findsOneWidget);
  }

  /// 题目内容、标题和参考解法，出处由材料选择器提供。
  Finder fields() => find.descendant(
    of: find.byType(forui.FDialog),
    matching: find.byType(EditableText),
  );

  /// 填好题目内容和可选的参考解法，等待表单展开。
  Future<void> fill(
    WidgetTester tester, {
    String? stem,
    String? solution,
  }) async {
    if (stem != null) {
      await tester.enterText(fields().first, stem);
      await tester.pumpAndSettle();
    }
    if (solution != null) {
      await tester.enterText(fields().last, solution);
      await tester.pump();
    }
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(forui.FButton, '保存'));
    await tester.pump();
  }

  Future<List<Question>> storedQuestions(WidgetTester tester) async =>
      await tester.runAsync(() => scope!.testing.questions.list()) ?? const [];

  testWidgets('录题时分别保存材料页出处与参考解法，保存之后打开学习页', (tester) async {
    await openCapture(tester);
    final materialId = await tester.runAsync(() async {
      final id = await scope!.testing.materials.create(title: '概率论讲义');
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 1,
        content: '条件概率的定义与乘法公式。',
      );
      return id;
    });
    await fill(tester, stem: '求条件概率', solution: '使用乘法公式');
    await tester.enterText(fields().at(1), '条件概率的计算');
    await tester.pump();
    await tester.tap(find.text('选择材料页'));
    await waitFor(tester, find.text('查找材料'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('概率论讲义'));
    await waitFor(tester, find.text('《概率论讲义》的哪一页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 1 页'));
    await waitFor(tester, find.text('《概率论讲义》第 1 页'));
    await tester.pumpAndSettle();
    await submit(tester);

    await pumpUntil(tester, () => opened.isNotEmpty, reason: '保存成功之后应当打开学习页');
    // 录入对话框收起要走一段退场动画，等它结束再核对界面。
    await tester.pumpAndSettle();
    final questions = await storedQuestions(tester);
    expect(questions, hasLength(1));
    expect(questions.single.stem, '求条件概率');
    expect(questions.single.title, '条件概率的计算');
    expect(questions.single.materialId, materialId);
    expect(questions.single.pageNo, 1);
    expect(questions.single.referenceSolution, '使用乘法公式');
    expect(questions.single.imageHashes, isEmpty);
    expect(opened.single, questions.single.id);
    expect(find.byType(forui.FDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('录题期间材料页被删除，保留题干与参考解法，不挂到整份材料', (tester) async {
    await openCapture(tester);
    final id = await tester.runAsync(() async {
      final book = await scope!.testing.materials.create(title: '课堂笔记');
      await scope!.testing.materials.addPage(
        materialId: book,
        pageNo: 1,
        content: '计算方法',
      );
      return book;
    });
    await fill(tester, stem: '求交集的概率', solution: '先判断是否独立');
    await tester.tap(find.text('选择材料页'));
    await waitFor(tester, find.text('查找材料'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('课堂笔记'));
    await waitFor(tester, find.text('《课堂笔记》的哪一页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 1 页'));
    await waitFor(tester, find.text('《课堂笔记》第 1 页'));
    await tester.pumpAndSettle();
    final deletion = await tester.runAsync(
      () => scope!.testing.materials.delete(id!),
    );
    await submit(tester);
    await waitFor(tester, find.textContaining('所选材料页已失效'));
    await tester.runAsync(
      () => scope!.testing.materials.restore(id!, deletionId: deletion),
    );
    final question = (await storedQuestions(tester)).single;
    expect(question.stem, '求交集的概率');
    expect(question.referenceSolution, '先判断是否独立');
    expect(question.materialId, isNull);
    expect(opened.single, question.id);
    await clearToasts(tester);
  });

  testWidgets('待办已经移除时说明题目仍在题库中，不提示重复录入', (tester) async {
    await openCapture(tester, planItemId: 'removed');
    await fill(tester, stem: '求三角形面积');
    await submit(tester);
    await waitFor(tester, find.textContaining('这条待办已不存在'));
    expect(find.textContaining('题目已保存'), findsOneWidget);
    expect(find.textContaining('可以从学习库打开这道题'), findsOneWidget);
    expect(find.textContaining('还没有写入题目'), findsNothing);
    expect((await storedQuestions(tester)).single.stem, '求三角形面积');
    expect(opened, isEmpty);
    await clearToasts(tester);
  });

  testWidgets('录题期间待办关联了另一题，保留新题和原关联', (tester) async {
    const id = 'concurrent';
    await openCapture(tester, planItemId: id);
    await fill(tester, stem: '求三角形面积');
    final other = await tester.runAsync(() async {
      final source = await scope!.testing.questions.create(stem: '求梯形面积');
      await scope!.testing.tasks.createItem(
        id: id,
        title: '求面积',
        questionId: source,
      );
      return source;
    });
    await submit(tester);
    await waitFor(tester, find.textContaining('原来的关联已保留'));
    expect(find.textContaining('题目已保存'), findsOneWidget);
    expect(
      (await storedQuestions(tester)).map((q) => q.stem),
      unorderedEquals(['求三角形面积', '求梯形面积']),
    );
    expect(
      (await tester.runAsync(() => scope!.testing.tasks.byId(id)))!.questionId,
      other,
    );
    expect(opened, isEmpty);
    await clearToasts(tester);
  });

  testWidgets('既没有文字也没有图片时对话框不关闭，输入题目内容后说明消失', (tester) async {
    await openCapture(tester);

    await submit(tester);
    await tester.pumpAndSettle();
    expect(find.text('填写题目文字或添加图片后保存。'), findsOneWidget);
    expect(find.byType(forui.FDialog), findsOneWidget);

    await fill(tester, stem: '求条件概率');
    expect(find.text('填写题目文字或添加图片后保存。'), findsNothing);
    expect(find.text('出处（可选）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('题干与已有题目相同时选原题，不新建题目', (tester) async {
    await openCapture(tester);
    final existingId = await tester.runAsync(
      () => scope!.chat.learning.capture(
        stem: '求条件概率',
        referenceSolution: '原题解法',
      ),
    );
    await fill(tester, stem: '求条件概率');
    await submit(tester);

    await waitFor(tester, find.text('发现可能重复的题目'));
    // 面板从底部滑上来，等它停住列表行才点得中。
    await tester.pumpAndSettle();
    expect(find.text('另存为新题'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('question-picker-$existingId')).first);
    await pumpUntil(tester, () => opened.isNotEmpty);

    expect(opened.single, existingId);
    final questions = await storedQuestions(tester);
    expect(questions, hasLength(1));
    expect(questions.single.referenceSolution, '原题解法');
    expect(tester.takeException(), isNull);
  });

  testWidgets('发现重复时返回上一页等于放弃这次录入，题目数不变', (tester) async {
    await openCapture(tester);
    await tester.runAsync(() => scope!.chat.learning.capture(stem: '求条件概率'));
    await fill(tester, stem: '求条件概率');
    await submit(tester);
    await waitFor(tester, find.text('发现可能重复的题目'));

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('发现可能重复的题目'), findsNothing);
    expect(opened, isEmpty);
    final questions = await storedQuestions(tester);
    expect(questions, hasLength(1));
    expect(find.byType(forui.FDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('题目没有写成时清掉已经存进图片目录的副本', (tester) async {
    scope = await pumpAppScope(tester, home: const SizedBox.shrink());
    final imagesDir = Directory(scope!.paths.imagesDir);
    await tester.runAsync(() async {
      await imagesDir.create(recursive: true);
      await File(p.join(imagesDir.path, 'q-orphan.jpg'))
          .writeAsBytes(const [1, 2, 3]);
      // 名字对不上任何文件、路径为空的两条都只是跳过，不抛错。
      await discardCapturedImages(scope!, [
        'q-orphan.jpg',
        'q-missing.jpg',
        '',
      ]);
    });

    expect(File(p.join(imagesDir.path, 'q-orphan.jpg')).existsSync(), isFalse);
    expect(tester.takeException(), isNull);
  });

  void mockGallery() {
    const imagePickerChannel = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // 每次取图给一张新的缓存副本：确认框选之后取图入口会删掉上一张原图。
    final jpeg = img.encodeJpg(img.Image(width: 64, height: 48), quality: 95);
    var next = 0;
    messenger.setMockMethodCallHandler(imagePickerChannel, (call) async {
      final file = File(p.join(directory.path, 'gallery-${next++}.jpg'))
        ..writeAsBytesSync(jpeg);
      return file.path;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(imagePickerChannel, null),
    );
  }

  testWidgets('只用图片保存时等待写入完成再移除框选副本', (tester) async {
    mockGallery();
    await openCapture(tester);
    await addPhotoFromGallery(tester);
    final strip = tester.widget<CapturePhotoStrip>(
      find.byType(CapturePhotoStrip),
    );
    final copy = File(strip.photos.single.path);
    expect(copy.existsSync(), isTrue);
    await submit(tester);
    await pumpUntil(tester, () => opened.isNotEmpty);
    // 缩略图在对话框退场后才释放，等待文件系统可观察到删除结果。
    await pumpUntil(tester, () => !copy.existsSync(), reason: '保存后应删除框选副本');
    expect((await storedQuestions(tester)).single.imageHashes, hasLength(1));
    await tester.pumpAndSettle();
  });

  testWidgets('相册选到两张图之后达到上限，移除一张才能再选', (tester) async {
    final handle = tester.ensureSemantics();
    mockGallery();

    await openCapture(tester);
    await addPhotoFromGallery(tester);
    expect(find.text('已添加 1/2 张图片'), findsOneWidget);
    await addPhotoFromGallery(tester);
    expect(find.text('已添加 2/2 张图片'), findsOneWidget);
    expect(find.bySemanticsLabel('移除图片'), findsNWidgets(2));

    // 已经两张时不再打开选择器，先说明要移除一张。
    await tester.tap(find.byKey(const ValueKey('capture-pick-gallery')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('最多添加 2 张图片，请先移除一张'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));

    final copies = tester
        .widget<CapturePhotoStrip>(find.byType(CapturePhotoStrip))
        .photos
        .map((photo) => File(photo.path))
        .toList();
    expect(copies.every((file) => file.existsSync()), isTrue);
    await tester.tap(find.bySemanticsLabel('移除图片').first);
    await tester.pumpAndSettle();
    expect(find.text('已添加 1/2 张图片'), findsOneWidget);
    await pumpUntil(
      tester,
      () => !copies.first.existsSync(),
      reason: '移除后应删除框选副本',
    );
    expect(copies.last.existsSync(), isTrue);

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await tester.pumpAndSettle();
    await pumpUntil(
      tester,
      () => !copies.last.existsSync(),
      reason: '退出时应删除剩余副本',
    );
    expect(find.byType(forui.FDialog), findsNothing);
    expect(opened, isEmpty);
    expect(tester.takeException(), isNull);
    handle.dispose();
  });
}
