import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/answer_draft.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import 'image_input_support.dart';
import 'workspace_support.dart';

/// 分别控制照片入库和草稿首次写入，核对等待期间的操作。
class _HeldDraftService extends LearningService {
  _HeldDraftService(LearningService inner)
    : super(
        questions: inner.questions,
        attempts: inner.attempts,
        conversations: inner.conversations,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        ai: inner.ai,
        context: inner.context,
        runtime: inner.runtime,
        transactions: inner.transactions,
      );

  final release = Completer<void>();
  final imageRelease = Completer<void>();
  final writes = <String>[];

  @override
  Future<List<String>> storeAnswerImages(List<String> paths) async {
    await imageRelease.future;
    return super.storeAnswerImages(paths);
  }

  @override
  Future<AnswerDraft?> saveDraft({
    required String attemptId,
    required String draftText,
    String approach = '',
    List<String> imageHashes = const [],
    AnswerDraft? expectedDraft,
  }) async {
    writes.add(draftText);
    if (writes.length == 1) await release.future;
    return super.saveDraft(
      expectedDraft: expectedDraft,
      attemptId: attemptId,
      draftText: draftText,
      approach: approach,
      imageHashes: imageHashes,
    );
  }
}

/// 题目页在“写草稿”与“订正”两种状态之间的切换，以及草稿里的作答图片。
void main() {
  registerWorkspaceTests();

  Future<void> pushLearning(WidgetTester tester, Widget page) async {
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    await settle(tester);
  }

  Finder draftField() => find
      .descendant(of: find.byType(LearningPage), matching: editableFields())
      .first;

  void expectVisibleCaret(WidgetTester tester) {
    final field = tester.state<EditableTextState>(draftField());
    final render = field.renderEditable;
    final caret = render.getLocalRectForCaret(
      field.widget.controller.selection.extent,
    );
    final header = find.byKey(const ValueKey('zhixin-header-back'));
    final list = find.byKey(const ValueKey('learning-scroll'));
    expect(
      render.localToGlobal(caret.topLeft).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(header).dy),
    );
    expect(
      render.localToGlobal(caret.bottomRight).dy,
      lessThanOrEqualTo(tester.getBottomRight(list).dy),
    );
  }

  /// 进入订正与确认落库都要先读模型配置、再写库；逐帧给真实异步留时间。
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 240; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  Finder questionCard() => find.byKey(const ValueKey('learning-question-card'));

  _HeldDraftService holdWrites() {
    final current = scope!.services;
    final service = _HeldDraftService(current.chat.learning);
    scope!.testing.replaceServices(
      AppServices(
        chat: ChatServices(
          discussion: current.chat.discussion,
          learning: service,
          context: current.chat.context,
        ),
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: current.settings,
        data: current.data,
        account: current.account,
      ),
    );
    return service;
  }

  testWidgets('作答照片自动补入草稿，删掉原图时只移除未修改的识别段', (tester) async {
    await openApp(tester, size: const Size(390, 780));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '核对草稿的识别结果'),
    ))!;
    final photo = File('${directory.path}/written-answer.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 20, height: 12)));
    final ocr = Completer<String>();
    useImageReader(ocr.future);
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        answerImagePicker: (_, _) async => XFile(photo.path),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    await tester.enterText(draftField(), '我的答案');
    await tester.tap(find.byKey(const ValueKey('learning-draft-pick-gallery')));
    await waitFor(tester, find.text('正在识别…'));
    await settle(tester);
    expect(find.text('跳过').hitTestable(), findsOneWidget);
    ocr.complete('纸上算式\n第一步\n第二步\n第三步');
    await waitFor(tester, find.text('我的答案\n纸上算式\n第一步\n第二步\n第三步'));
    await settle(tester);
    final list = find.byKey(const ValueKey('learning-scroll'));
    expect(
      tester.getBottomLeft(draftField()).dy,
      lessThanOrEqualTo(tester.getBottomLeft(list).dy + 1),
    );
    expect(find.text('已自动保存'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('learning-draft-image-remove-0')),
    );
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(tester.widget<EditableText>(draftField()).controller.text, '我的答案');
    expect(tester.takeException(), isNull);
  });

  testWidgets('取图和保存中不重复打开或缺图提交，文字可编辑，重复照片只保留一张', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '拍下纸上的计算过程'),
    ))!;
    final photo = File('${directory.path}/draft-photo.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 20, height: 12)));
    // 每次选图都会给一份新的临时文件，前一次取图副本在保存后就会被清理。
    final duplicatePhoto = photo.copySync(
      '${directory.path}/draft-photo-copy.jpg',
    );
    final picked = Completer<XFile?>();
    final service = holdWrites();
    var picks = 0;
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        answerImagePicker: (_, _) async =>
            ++picks == 1 ? await picked.future : XFile(duplicatePhoto.path),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    final camera = find.byKey(const ValueKey('learning-draft-take-photo'));
    final gallery = find.byKey(const ValueKey('learning-draft-pick-gallery'));
    final submit = find.byKey(const ValueKey('learning-submit-button'));
    await tester.enterText(draftField(), 'B');
    await tester.pump();
    await waitFor(tester, submit);
    await tester.tap(camera);
    await tester.tap(gallery);
    await tester.tap(submit);
    await tester.pump();
    expect(picks, 1);
    expect(find.byKey(const ValueKey('learning-answer-draft')), findsOneWidget);

    picked.complete(XFile(photo.path));
    await tester.pump();
    await tester.enterText(draftField(), 'C');
    await tester.tap(submit);
    await tester.tap(gallery);
    await tester.pump();
    expect(picks, 1);
    expect(find.byKey(const ValueKey('learning-answer-draft')), findsOneWidget);
    service.imageRelease.complete();
    final image = find.byKey(const ValueKey('learning-draft-image-0'));
    await waitFor(tester, image);
    expect(image, findsOneWidget);
    await tester.tap(submit);
    await tester.pump();
    expect(find.byKey(const ValueKey('learning-answer-draft')), findsOneWidget);
    service.release.complete();
    await settle(tester);
    expect(find.text('已自动保存'), findsOneWidget);
    await tester.tap(gallery);
    final duplicate = find.text('这张照片已在作答中。');
    await waitFor(tester, duplicate);
    expect(duplicate, findsOneWidget);
    expect(picks, 2);
    expect(find.byKey(const ValueKey('learning-draft-image-1')), findsNothing);
    await clearToasts(tester);
    await tester.tap(submit);
    await waitFor(tester, find.text('我的作答'));
    await settle(tester);
    expect(
      find.byKey(const ValueKey('learning-answer-image-0')),
      findsOneWidget,
    );
    expect(find.text('C'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自动保存中清空草稿再返回，等清空结果落库才退出', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '清空未完成的草稿'),
    ))!;
    final service = holdWrites();
    await pushLearning(tester, LearningPage(questionId: questionId));
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    await tester.enterText(draftField(), '已经撤回的答案');
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(service.writes, ['已经撤回的答案']);

    await tester.enterText(draftField(), '');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('保存中…'), findsOneWidget);
    expect(service.writes, hasLength(1));

    service.release.complete();
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    expect(service.writes, ['已经撤回的答案', '']);
    final view = await tester.runAsync(() => service.loadQuestion(questionId));
    expect(view!.openAttempt!.answerText, isEmpty);
  });

  testWidgets('平板缩窄时上一次保存尚未完成，接着清空的输入也能保留', (tester) async {
    await openApp(tester, size: const Size(1180, 820));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '计算第一项'),
    ))!;
    final service = holdWrites();
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);
    await tester.tap(find.text(recordsTabQuestions).first);
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('question-row-$id')));
    final toggle = find.byKey(const ValueKey('learning-answer-toggle'));
    await waitFor(tester, toggle);
    await tester.tap(toggle);
    await tester.pump();
    await tester.enterText(draftField(), '写下又清空');
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(service.writes, ['写下又清空']);

    await tester.enterText(draftField(), '');
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    service.release.complete();
    await waitFor(tester, find.byKey(const ValueKey('learning-answer-draft')));
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(tester.widget<EditableText>(draftField()).controller.text, isEmpty);
    expect(service.writes, ['写下又清空', '']);
    expect(find.text('核对两份作答'), findsNothing);
    final view = (await tester.runAsync(() => service.loadQuestion(id)))!;
    expect(view.openAttempt!.answerText, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('平板缩窄时出现同文的另一份草稿，未保存的修改继续写入原作答', (tester) async {
    await openApp(tester, size: const Size(1180, 820));
    final learning = scope!.chat.learning;
    final (id, original) = (await tester.runAsync(() async {
      final id = await learning.capture(stem: '计算首项');
      final draft = await learning.openAttempt(id);
      await learning.saveDraft(attemptId: draft.id, draftText: '首项是 1');
      await scope!.testing.db.execute(
        'UPDATE attempt SET created_at = ?, updated_at = ? WHERE id = ?',
        ['2024-01-01T00:00:00.000Z', '2024-01-01T00:00:00.000Z', draft.id],
      );
      return (id, draft.id);
    }))!;
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);
    await tester.tap(find.text(recordsTabQuestions).first);
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('question-row-$id')));
    await waitFor(tester, find.byKey(const ValueKey('learning-answer-draft')));
    await tester.enterText(draftField(), '首项是 1，公差是 2');
    await tester.runAsync(
      () => insertRow(scope!.testing.db, 'attempt', {
        'id': 'parallel-draft',
        'question_id': id,
        'answer_text': '首项是 1',
        'created_at': '2024-01-02T00:00:00.000Z',
        'updated_at': '2024-01-02T00:00:00.000Z',
      }),
    );
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    await waitFor(tester, find.byKey(const ValueKey('learning-answer-draft')));
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    final view = (await tester.runAsync(() => learning.loadQuestion(id)))!;
    expect(view.openAttempt!.id, original);
    expect(view.openAttempt!.answerText, '首项是 1，公差是 2');
    expect(view.otherDrafts.single.answerText, '首项是 1');
    expect(find.text('核对两份作答'), findsNothing);
  });

  for (final keepLocal in [true, false]) {
    final choice = keepLocal ? '用这里的' : '用已保存的';
    testWidgets('同一草稿并发修改时保留两份图文，明确选择后$choice', (tester) async {
      await openApp(tester, size: const Size(390, 1400));
      final learning = scope!.chat.learning;
      final (id, attemptId, hashes) = (await tester.runAsync(() async {
        final id = await learning.capture(stem: '不同步的两份解法');
        final attempt = await learning.openAttempt(id);
        final photo = File('${directory.path}/local.jpg')
          ..writeAsBytesSync(img.encodeJpg(img.Image(width: 6, height: 8)));
        final hashes = await learning.storeAnswerImages([photo.path]);
        await learning.saveDraft(
          attemptId: attempt.id,
          draftText: '共同的第一步',
          imageHashes: hashes,
        );
        return (id, attempt.id, hashes);
      }))!;
      final service = holdWrites();
      await pushLearning(tester, LearningPage(questionId: id));
      await tester.enterText(draftField(), '这里补充的第二步');
      await tester.pump(const Duration(milliseconds: 700));
      await settle(tester);
      expect(service.writes, ['这里补充的第二步']);

      // 本机仍在等待首次自动保存完成，另一份作答已在同一行写入。
      await tester.runAsync(
        () => learning.saveDraft(attemptId: attemptId, draftText: '另一种做法'),
      );
      service.release.complete();
      final compare = find.text('核对两份作答');
      await waitFor(tester, compare);
      await settle(tester);
      expect(
        tester.widget<EditableText>(draftField()).controller.text,
        '这里补充的第二步',
      );
      final image = find.byKey(const ValueKey('learning-draft-image-0'));
      expect(image, findsOneWidget);
      final current = (await tester.runAsync(() => learning.loadQuestion(id)))!
          .openAttempt!;
      expect(current.answerText, '另一种做法');
      expect(current.imageHashes, isEmpty);

      await tester.ensureVisible(compare);
      await tester.tap(compare);
      await settle(tester);
      expect(find.text('另一种做法'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('learning-answer-image-0')),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await settle(tester);
      expect(
        tester.widget<EditableText>(draftField()).controller.text,
        '这里补充的第二步',
      );
      await tester.tap(compare);
      await settle(tester);
      await tester.tap(find.text(choice));
      await settle(tester);
      await waitFor(tester, find.text('已自动保存'));
      final saved = (await tester.runAsync(() => learning.loadQuestion(id)))!
          .openAttempt!;
      expect(saved.answerText, keepLocal ? '这里补充的第二步' : '另一种做法');
      expect(saved.imageHashes, keepLocal ? hashes : isEmpty);
      expect(
        tester.widget<EditableText>(draftField()).controller.text,
        saved.answerText,
      );
      expect(image, keepLocal ? findsOneWidget : findsNothing);
      expect(compare, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final photoOnly in [true, false]) {
    final change = photoOnly ? '照片' : '答案';
    testWidgets('进入订正后同一作答只更新$change，确认时保留最新内容和未完成待办', (tester) async {
      await openApp(tester, size: const Size(390, 1400));
      final learning = scope!.chat.learning;
      final plan = scope!.study.plan;
      final (id, attemptId) = (await tester.runAsync(() async {
        final id = await learning.capture(stem: '核对订正对象');
        final attempt = await learning.openAttempt(id);
        await learning.saveDraft(attemptId: attempt.id, draftText: '原始答案');
        await plan.addItem(title: '订正以后完成', questionId: id);
        return (id, attempt.id);
      }))!;
      await pushLearning(tester, LearningPage(questionId: id));
      await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
      final confirm = find.byKey(const ValueKey('learning-confirm-button'));
      await waitFor(tester, confirm);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('learning-verdict-correct')));
      await tester.pump();

      final latestText = photoOnly ? '原始答案' : '更新后的答案';
      final hashes = (await tester.runAsync(() async {
        final photo = File('${directory.path}/correction.jpg')
          ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
        final hashes = photoOnly
            ? await learning.storeAnswerImages([photo.path])
            : <String>[];
        await learning.saveDraft(
          attemptId: attemptId,
          draftText: latestText,
          imageHashes: hashes,
        );
        return hashes;
      }))!;
      await settle(tester);
      await tester.tap(confirm);
      await waitFor(
        tester,
        find.byKey(const ValueKey('learning-answer-draft')),
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('learning-receipt')), findsNothing);
      expect(
        tester.widget<EditableText>(draftField()).controller.text,
        latestText,
      );
      expect(
        find.byKey(const ValueKey('learning-draft-image-0')),
        photoOnly ? findsOneWidget : findsNothing,
      );
      final view = (await tester.runAsync(() => learning.loadQuestion(id)))!;
      expect(view.attempts.single.submitted, isFalse);
      expect(view.openAttempt!.id, attemptId);
      expect(view.openAttempt!.answerText, latestText);
      expect(view.openAttempt!.imageHashes, hashes);
      expect(view.openAttempt!.isCorrect, isNull);
      expect(view.question.nextReviewAt, isNull);
      final todo = (await tester.runAsync(() => plan.todoItems()))!.single;
      expect(todo.open, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('空白作答允许直判，输入文字后也能选择记录再订正', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(
        stem: '可以只在纸上作答',
        referenceSolution: '参考：先换元再代回',
      ),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    final submit = find.byKey(const ValueKey('learning-submit-button'));
    expect(find.text('添加作答'), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-answer-draft')), findsNothing);
    expect(submit, findsNothing);
    expect(
      find.byKey(const ValueKey('learning-verdict-correct')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('learning-verdict-wrong')).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    final attempts = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!;
    expect(attempts, hasLength(1));
    expect(attempts.single.submitted, isFalse);
    expect(attempts.single.answerText, isEmpty);

    await tester.enterText(draftField(), '  ');
    await tester.pump();
    expect(submit, findsNothing);
    await tester.enterText(draftField(), '先换元再代回原式');
    await tester.pump();
    await waitFor(tester, find.text('手动订正'));
    await tester.tap(submit);
    await waitFor(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    expect(find.text('我的作答'), findsOneWidget);
    // 订正视图的题卡只留题干与标签，参考解法收进订正内容里，
    // 上次作答摘要不再重复显示。
    expect(find.byType(LearningPage), findsOneWidget);
    expect(
      find.descendant(of: questionCard(), matching: find.text('参考解法')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: questionCard(),
        matching: find.textContaining('上次作答：'),
      ),
      findsNothing,
    );
    expect(find.text('参考解法'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字号下拍照和相册同排，展开不唤起键盘，手动输入后自动保存', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(320, 640));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '计算定积分 ∫0^1 x dx'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    final camera = find.byKey(const ValueKey('learning-draft-take-photo'));
    final gallery = find.byKey(const ValueKey('learning-draft-pick-gallery'));
    for (final button in [camera, gallery]) {
      expect(button.hitTestable(), findsOneWidget);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
    }
    expect(tester.getCenter(camera).dy, tester.getCenter(gallery).dy);
    expect(
      tester.getBottomRight(camera).dy,
      lessThan(tester.getTopLeft(draftField()).dy),
    );
    final explain = find.descendant(
      of: find.byKey(const ValueKey('learning-explain-button')),
      matching: find.textContaining('讲解'),
    );
    expect(
      tester.renderObject<RenderParagraph>(explain).didExceedMaxLines,
      isFalse,
    );
    expect(find.byKey(const ValueKey('learning-submit-button')), findsNothing);
    expect(
      tester.widget<EditableText>(draftField()).focusNode.hasFocus,
      isFalse,
    );
    expect(tester.testTextInput.isVisible, isFalse);
    expect(camera.hitTestable(), findsOneWidget);
    expect(gallery.hitTestable(), findsOneWidget);
    await tester.tap(draftField());
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 285);
    addTearDown(tester.view.resetViewInsets);
    await settle(tester);
    expectVisibleCaret(tester);
    tester.testTextInput.enterText('0.5');
    await tester.pump();
    expect(
      find.byKey(const ValueKey('learning-submit-button')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(find.text('已自动保存'), findsOneWidget);
    expectVisibleCaret(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('横屏长题干展开作答可拍照，点按文字框后光标与提交仍可见', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(710, 350));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(
        stem: List.filled(8, '写出计算定积分的完整过程。').join('\n'),
      ),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    final submit = find.byKey(const ValueKey('learning-submit-button'));
    expect(submit, findsNothing);
    final toggle = find.byKey(const ValueKey('learning-answer-toggle'));
    await tester.ensureVisible(toggle);
    await settle(tester);
    await tester.tap(toggle);
    await settle(tester);
    expect(find.text('拍照').hitTestable(), findsOneWidget);
    expect(find.text('相册').hitTestable(), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.ensureVisible(draftField());
    await settle(tester);
    await tester.tap(draftField());
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 150);
    addTearDown(tester.view.resetViewInsets);
    await settle(tester);
    expectVisibleCaret(tester);
    tester.testTextInput.enterText('0.5');
    await settle(tester);
    expectVisibleCaret(tester);
    expect(submit.hitTestable(), findsOneWidget);
    expect(tester.getBottomRight(submit).dy, lessThanOrEqualTo(350 - 150));
    tester.view.resetViewInsets();
    await settle(tester);
    expect(tester.widget<EditableText>(draftField()).controller.text, '0.5');
    expect(tester.takeException(), isNull);
  });

  testWidgets('只选照片也能手动订正，取消选图不会生成内容', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '用照片作答'),
    ))!;
    final photo = File('${directory.path}/answer.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
    var picks = 0;
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        answerImagePicker: (_, _) async =>
            picks++ == 0 ? null : XFile(photo.path),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    final submit = find.byKey(const ValueKey('learning-submit-button'));
    expect(submit, findsNothing);
    final gallery = find.byKey(const ValueKey('learning-draft-pick-gallery'));
    await tester.tap(gallery);
    await settle(tester);
    expect(submit, findsNothing);
    await tester.tap(gallery);
    final image = find.byKey(const ValueKey('learning-draft-image-0'));
    await waitFor(tester, image);
    expect(image, findsOneWidget);
    await settle(tester);
    expect(submit, findsOneWidget);
    expect(tester.widget<EditableText>(draftField()).controller.text, isEmpty);
    await tester.tap(
      find.byKey(const ValueKey('learning-draft-image-remove-0')),
    );
    await settle(tester);
    expect(submit, findsNothing);
    expect(
      find.byKey(const ValueKey('learning-verdict-wrong')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('继续修改与返回键都先回到草稿，草稿内容不丢', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '订正之后还能改'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    await tester.enterText(draftField(), '写了一半的答案');
    await tester.pump();
    await waitFor(tester, find.text('手动订正'));
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);

    // “继续修改”退出订正：草稿、按钮与写过的内容都回来，作答仍未提交。
    await tester.ensureVisible(
      find.byKey(const ValueKey('learning-continue-editing')),
    );
    await tester.tap(find.byKey(const ValueKey('learning-continue-editing')));
    await settle(tester);
    expect(find.text('收起作答'), findsOneWidget);
    expect(find.text('我的作答'), findsNothing);
    expect(
      find.byKey(const ValueKey('learning-submit-button')),
      findsOneWidget,
    );
    expect(
      tester.widget<EditableText>(draftField()).controller.text,
      '写了一半的答案',
    );
    var view = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(view.openAttempt!.submitted, isFalse);
    expect(view.openAttempt!.answerText, '写了一半的答案');

    // 再进一次订正，用返回键退出：留在学习页的草稿视图，而不是离开页面。
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('收起作答'), findsOneWidget);
    expect(find.text('我的作答'), findsNothing);
    expect(
      tester.widget<EditableText>(draftField()).controller.text,
      '写了一半的答案',
    );

    // 草稿视图里再按一次返回才真的离开，离开前同样先落草稿。
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    view = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(view.openAttempt!.answerText, '写了一半的答案');
    expect(view.openAttempt!.submitted, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('订正视图折叠历次作答，题卡不重复显示参考解法与上次作答', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(
        stem: '第三次才做对',
        referenceSolution: '参考：分部积分',
      );
      final first = await learning.openAttempt(id);
      await learning.submit(
        attemptId: first.id,
        answerText: '第一次写错了',
        isCorrect: false,
      );
      final second = await learning.openAttempt(id);
      await learning.submit(
        attemptId: second.id,
        answerText: '第二次参考了课本',
        isCorrect: true,
      );
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    // 草稿视图的题卡自己带折叠的参考解法与一行上次作答摘要。
    expect(
      find.descendant(of: questionCard(), matching: find.text('参考解法')),
      findsOneWidget,
    );
    expect(find.textContaining('上次作答：答对'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    await tester.enterText(draftField(), '第三次的答案');
    await tester.pump();
    await waitFor(tester, find.text('手动订正'));
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);

    // 订正视图里参考解法的折叠与历次作答都在，但题卡上不再各来一份。
    expect(find.text('历次作答'), findsOneWidget);
    expect(find.text('2 次'), findsOneWidget);
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考：分部积分', findRichText: true), findsNothing);
    expect(
      find.descendant(of: questionCard(), matching: find.text('参考解法')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: questionCard(),
        matching: find.textContaining('上次作答：'),
      ),
      findsNothing,
    );

    // 历次作答只陈述当时记录的事实，保留原文。
    await tester.ensureVisible(find.text('历次作答'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('历次作答'));
    await tester.pumpAndSettle();
    expect(find.text('当时掌握度'), findsNothing);
    expect(find.text('有误'), findsOneWidget);
    expect(find.text('答对'), findsOneWidget);
    expect(find.text('第二次参考了课本'), findsOneWidget);
    expect(find.text('独立完成'), findsNothing);
    expect(find.text('基本掌握'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('作答图片达到上限不再取图，取图失败与读不进来各给一句说明', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final (questionId, attemptId) = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(stem: '作答图片上限');
      final attempt = await learning.openAttempt(id);
      final paths = [
        for (var i = 0; i < 4; i++)
          (File('${directory.path}/draft-$i.jpg')..writeAsBytesSync(
                img.encodeJpg(img.Image(width: 6 + i, height: 6 + i)),
              ))
              .path,
      ];
      final hashes = await learning.storeAnswerImages(paths);
      await learning.saveDraft(
        attemptId: attempt.id,
        draftText: '照片版答案',
        imageHashes: hashes,
      );
      return (id, attempt.id);
    }))!;
    var picks = 0;
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        answerImagePicker: (context, source) async {
          picks++;
          if (picks == 1) throw StateError('模拟相机打不开');
          return XFile('${directory.path}/not-an-image.jpg');
        },
      ),
    );
    expect(
      find.byKey(const ValueKey('learning-draft-image-3')),
      findsOneWidget,
    );

    expect(
      find.byKey(const ValueKey('learning-draft-take-photo')),
      findsNothing,
    );
    expect(find.text('4 / 4'), findsOneWidget);
    expect(picks, 0);

    // 移除一张之后可以继续取图；取图本身失败时说明可以换一张。
    await tester.tap(
      find.byKey(const ValueKey('learning-draft-image-remove-0')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-draft-take-photo')));
    await waitFor(tester, find.text('这张图片没有读取成功，可以换一张再试。'));
    expect(picks, 1);

    // 取到的文件读不进来时只说明，不往草稿里加一张空图。
    await tester.tap(find.byKey(const ValueKey('learning-draft-pick-gallery')));
    await waitFor(tester, find.text('图片读取失败，请换一张'));
    expect(picks, 2);
    // 移除图片之后草稿在停顿 600 毫秒后自动保存，等它落完再读库。
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    final attempt = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attemptId),
    ))!;
    expect(attempt.imageHashes, hasLength(3));
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });
}
