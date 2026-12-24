import 'dart:async';
import 'dart:io';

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
    expect(find.textContaining('先写下答案或关键步骤'), findsOneWidget);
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

    await tester.enterText(draftField(), '先换元再代回原式');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
    await settle(tester);
    expect(find.text('我的作答'), findsOneWidget);
    expect(find.textContaining('先写下答案或关键步骤'), findsNothing);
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

  testWidgets('继续修改与返回键都先回到草稿，草稿内容不丢', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '订正之后还能改'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.enterText(draftField(), '写了一半的答案');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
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
    await waitFor(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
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
    await waitFor(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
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
