import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import 'workspace_support.dart';

/// 等用户第二次编辑后再放行第一次写入。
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
  final writes = <String>[];

  @override
  Future<void> saveDraft({
    required String attemptId,
    required String draftText,
    String approach = '',
    List<String> imageHashes = const [],
  }) async {
    writes.add(draftText);
    if (writes.length == 1) await release.future;
    await super.saveDraft(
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

  testWidgets('自动保存中清空草稿再返回，等清空结果落库才退出', (tester) async {
    await openApp(tester);
    final current = scope!.services;
    final questionId = (await tester.runAsync(
      () => current.chat.learning.capture(stem: '清空未完成的草稿'),
    ))!;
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
    await pushLearning(tester, LearningPage(questionId: questionId));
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

  testWidgets('没写答案也没有图片时提交被拦下，补上答案才进入订正', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(
        stem: '空作答先拦下',
        referenceSolution: '参考：先换元再代回',
      ),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await settle(tester);
    // 就地提示怎么写，仍停在草稿；不建作答、不进订正。
    expect(find.textContaining('请先写下答案或添加作答照片。'), findsOneWidget);
    expect(find.text('我的草稿'), findsOneWidget);
    expect(find.text('我的作答'), findsNothing);
    expect(find.text('提交作答'), findsOneWidget);
    // 录入题目时已经有一条空白草稿；拦截只说明怎么写，不改这条草稿。
    final attempts = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!;
    expect(attempts, hasLength(1));
    expect(attempts.single.submitted, isFalse);
    expect(attempts.single.answerText, isEmpty);

    await tester.enterText(draftField(), '  ');
    await tester.pump();
    expect(find.text('请先写下答案或添加作答照片。'), findsOneWidget);
    await tester.enterText(draftField(), '先换元再代回原式');
    await tester.pump();
    expect(find.text('请先写下答案或添加作答照片。'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(tester, find.text('未启用自动批改，请手动判定。'));
    await settle(tester);
    expect(find.text('我的作答'), findsOneWidget);
    expect(find.textContaining('请先写下答案或添加作答照片。'), findsNothing);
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

  testWidgets('窄屏大字号下讲解按钮可辨认，空答时提示可见并可直接写答案', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(320, 640));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '计算定积分 ∫0^1 x dx'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    final explain = find.descendant(
      of: find.byKey(const ValueKey('learning-explain-button')),
      matching: find.textContaining('讲解'),
    );
    expect(
      tester.renderObject<RenderParagraph>(explain).didExceedMaxLines,
      isFalse,
    );
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await settle(tester);
    final prompt = find.text('请先写下答案或添加作答照片。');
    expect(prompt.hitTestable(), findsOneWidget);
    expect(
      tester.widget<EditableText>(draftField()).focusNode.hasFocus,
      isTrue,
    );

    tester.view.viewInsets = const FakeViewPadding(bottom: 285);
    addTearDown(tester.view.resetViewInsets);
    await settle(tester);
    expect(prompt.hitTestable(), findsOneWidget);
    expect(tester.getBottomRight(prompt).dy, lessThan(640 - 285));
    expectVisibleCaret(tester);
    tester.testTextInput.enterText('0.5');
    await tester.pump();
    expect(prompt, findsNothing);
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(find.text('已自动保存'), findsOneWidget);
    expect(prompt, findsNothing);
    expectVisibleCaret(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('横屏大字号下长题干空答可直接输入，键盘弹出时光标、说明和提交仍可见', (tester) async {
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
    await tester.tap(submit);
    await settle(tester);
    expectVisibleCaret(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 150);
    addTearDown(tester.view.resetViewInsets);
    await settle(tester);
    final prompt = find.text('请先写下答案或添加作答照片。');
    expect(prompt.hitTestable(), findsOneWidget);
    expectVisibleCaret(tester);
    tester.testTextInput.enterText('0.5');
    await settle(tester);
    expect(prompt, findsNothing);
    expectVisibleCaret(tester);
    expect(submit.hitTestable(), findsOneWidget);
    expect(tester.getBottomRight(submit).dy, lessThanOrEqualTo(350 - 150));
    tester.view.resetViewInsets();
    await settle(tester);
    expect(tester.widget<EditableText>(draftField()).controller.text, '0.5');
    expect(tester.takeException(), isNull);
  });

  testWidgets('只补充思路仍提示空答，选图取消后保留提示，加图成功才清除', (tester) async {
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
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('learning-notes-toggle')));
    await tester.pump();
    await tester.enterText(editableFields().last, '先画图');
    await tester.pump();
    final prompt = find.text('请先写下答案或添加作答照片。');
    expect(prompt, findsOneWidget);
    final gallery = find.byKey(const ValueKey('learning-draft-gallery'));
    await tester.tap(gallery);
    await settle(tester);
    expect(prompt, findsOneWidget);
    await tester.tap(gallery);
    final image = find.byKey(const ValueKey('learning-draft-image-0'));
    await waitFor(tester, image);
    expect(image, findsOneWidget);
    expect(prompt, findsNothing);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('继续修改与返回键都先回到草稿，草稿内容不丢', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '订正之后还能改'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.enterText(draftField(), '写了一半的答案');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(tester, find.text('未启用自动批改，请手动判定。'));
    await settle(tester);

    // “继续修改”退出订正：草稿、按钮与写过的内容都回来，作答仍未提交。
    await tester.ensureVisible(
      find.byKey(const ValueKey('learning-continue-editing')),
    );
    await tester.tap(find.byKey(const ValueKey('learning-continue-editing')));
    await settle(tester);
    expect(find.text('我的草稿'), findsOneWidget);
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
    await waitFor(tester, find.text('未启用自动批改，请手动判定。'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('我的草稿'), findsOneWidget);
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
        answerText: '第二次独立完成',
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
    expect(find.textContaining('上次作答：独立完成'), findsOneWidget);

    await tester.enterText(draftField(), '第三次的答案');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(tester, find.text('未启用自动批改，请手动判定。'));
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

    // 历次作答默认折叠，展开之后逐次列出当时的对错与掌握度。
    await tester.ensureVisible(find.text('历次作答'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('历次作答'));
    await tester.pumpAndSettle();
    expect(find.text('当时掌握度'), findsNWidgets(2));
    expect(find.text('有误'), findsOneWidget);
    expect(find.text('独立完成'), findsOneWidget);
    expect(find.text('基本掌握'), findsWidgets);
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

    // 四张已经是上限：再点拍照只说明上限，不再调用取图。
    await tester.tap(find.byKey(const ValueKey('learning-draft-camera')));
    await waitFor(tester, find.text('一次作答最多添加 4 张图片，请先移除一张'));
    expect(picks, 0);

    // 移除一张之后可以继续取图；取图本身失败时说明可以换一张。
    await tester.tap(
      find.byKey(const ValueKey('learning-draft-image-remove-0')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-draft-camera')));
    await waitFor(tester, find.text('这张图片没有读取成功，可以换一张再试。'));
    expect(picks, 1);

    // 取到的文件读不进来时只说明，不往草稿里加一张空图。
    await tester.tap(find.byKey(const ValueKey('learning-draft-gallery')));
    await waitFor(tester, find.text('这张作答图片没有读进来，可以换一张再试。'));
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
