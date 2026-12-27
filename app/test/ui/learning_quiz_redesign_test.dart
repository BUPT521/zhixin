import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/learning_question_parts.dart';

import '../support/fake_server.dart';
import '../support/app_settle.dart';
import 'learning_quiz_support.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  final now = DateTime.utc(2026, 12, 17, 4, 30);

  test('下次复习按本地日历日差显示，确认后时钟推进仍保留原天数', () {
    final confirmedAt = DateTime(2026, 12, 17, 4, 30);
    final next = DateTime(2026, 12, 20, 4, 30);
    expect(nextReviewText(next, confirmedAt), '12月20日（3 天后）');
    expect(
      nextReviewText(next, confirmedAt.add(const Duration(minutes: 5))),
      '12月20日（3 天后）',
    );
  });

  testWidgets('提交后 AI 判定可直接改判并落库，撤销回到未确认', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) {
      if (context.mode == BuddyMode.grade) {
        return BuddyReply(
          text: '方法对了，最后一步代入上下限时出错。',
          gradeResult: GradeAttemptDraft(
            attemptId: context.attempt!.id,
            modelResult: AttemptModelResult.partial,
            modelBasis: '上限代入 1 应得到 e，下限代入 0 应得到 1。',
            feedback: '上下限代反了，应为 e − (e¹ − e⁰)，结果是 1。',
            firstErrorPoint: '第 3 行代入上下限时出错',
            suggestedMastery: QuestionMastery.vague,
          ),
        );
      }
      return const BuddyReply(text: '提示');
    });
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final (questionId, openAttemptId) = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(
        stem: '计算定积分',
        referenceSolution: '参考：分部积分',
      );
      final first = await learning.openAttempt(id);
      await learning.submit(
        attemptId: first.id,
        answerText: '第一次的答案',
        isCorrect: false,
      );
      final second = await learning.openAttempt(id);
      return (id, second.id);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    const answer = '设 u = x，dv = eˣ dx\n原式 = x·eˣ − ∫ eˣ dx\n= e − (e⁰ − e¹)';
    await expandAnswer(tester);
    await tester.enterText(draftField(), answer);
    await tester.pump();
    expect(ai.contexts, isEmpty);
    await reviewAnswer(tester, withModel: true);
    await waitForFinder(tester, find.text('部分正确'));
    await settle(tester);

    // 进入订正并完成模型批改，但还没有 submit、没有改掌握度。
    final gradedAttempt = (await tester.runAsync(
      () => scope!.testing.attempts.byId(openAttemptId),
    ))!;
    expect(gradedAttempt.submitted, isFalse);
    expect(gradedAttempt.modelResult, AttemptModelResult.partial);
    expect(gradedAttempt.modelBasis, contains('上限'));
    expect(gradedAttempt.isCorrect, isNull);
    final questionBefore = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(questionBefore.mastery, QuestionMastery.unrated);
    expect(questionBefore.intervalDays, 1);

    // 结论、说明、我的作答、错行与依据。
    expect(find.text('部分正确'), findsOneWidget);
    expect(find.textContaining('方法对了，最后一步代入上下限时出错'), findsWidgets);
    expect(find.text('我的作答'), findsOneWidget);
    expect(find.text('第 3 行有误'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('定位到第 3 行有误')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    await tester.tap(find.byKey(const ValueKey('learning-error-line-jump')));
    await settle(tester);
    expect(find.text('错在哪'), findsOneWidget);
    expect(find.text('第 3 行代入上下限时出错'), findsOneWidget);
    expect(find.text('依据'), findsOneWidget);
    expect(find.textContaining('上限代入 1 应得到 e'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('learning-answer-line-3')),
      findsOneWidget,
    );
    // 模型结论只出现一次，用户的判定另列，默认可以留空。
    expect(find.text('AI 批改'), findsOneWidget);
    expect(find.textContaining('部分正确'), findsOneWidget);
    expect(find.text('我的判定（可选）'), findsOneWidget);
    expect(find.text('按未判定记录'), findsOneWidget);
    expect(find.text('取消判定'), findsNothing);
    expect(find.textContaining('这次算'), findsNothing);
    expect(find.textContaining('暂不判断'), findsNothing);

    // 参考解法与历次作答都默认折叠。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考：分部积分'), findsNothing);
    await tapVisible(tester, find.text('参考解法'));
    expect(find.textContaining('参考：分部积分', findRichText: true), findsOneWidget);
    expect(find.text('历次作答'), findsOneWidget);
    expect(find.text('1 次'), findsOneWidget);
    await tapVisible(tester, find.text('历次作答'));
    expect(find.text('有误'), findsOneWidget);
    expect(find.text('当时掌握度'), findsNothing);
    expect(find.text('AI 建议：模糊'), findsOneWidget);
    expect(find.byType(ZhixinMasteryTicks), findsNothing);

    // 还没选择对错时沿用题卡原有的日期，不另给一条复习建议。
    expect(find.textContaining('建议复习时间：'), findsNothing);

    // 改判只影响复习建议，保留未评价。
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-correct')),
    );
    expect(find.text('基本掌握'), findsNothing);
    expect(find.textContaining('（1 天后）'), findsOneWidget);
    expect(find.text('取消判定'), findsOneWidget);

    // 掌握度由用户主动选择，改判不清除已经选好的档位。
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-select-mastery')),
    );
    await tapVisible(
      tester,
      find.byKey(const ValueKey('records-filter-mastery-mastered')),
    );
    expect(find.text('掌握度：已掌握'), findsOneWidget);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-wrong')),
    );
    expect(find.text('掌握度：已掌握'), findsOneWidget);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-correct')),
    );
    expect(find.text('确认后不再建议复习这道题'), findsOneWidget);
    expect(find.text('取消更改'), findsOneWidget);
    expect(find.textContaining('（1 天后）'), findsNothing);

    // 确认才落库：改判的对错与手改档位随一次提交保存。
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    final submittedAttempt = (await tester.runAsync(
      () => scope!.testing.attempts.byId(openAttemptId),
    ))!;
    expect(submittedAttempt.submitted, isTrue);
    expect(submittedAttempt.isCorrect, isTrue);
    expect(submittedAttempt.modelResult, AttemptModelResult.partial);
    expect(submittedAttempt.answerText, answer);
    final questionAfter = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(questionAfter.mastery, QuestionMastery.mastered);
    expect(questionAfter.nextReviewAt, isNull);

    // 确认后不跳回空草稿：订正内容、回执条与“完成”都在。
    expect(find.text('我的作答'), findsOneWidget);
    expect(find.text('第 3 行有误'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('learning-answer-line-3')),
      findsOneWidget,
    );
    // 提交后题卡按已保存的结果更新，不在回执重复显示档位。
    expect(find.text('已掌握'), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-receipt')), findsOneWidget);
    expect(find.text('已记录这次作答'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-confirm-button')), findsNothing);
    expect(
      (await tester.runAsync(
        () => scope!.chat.learning.loadQuestion(questionId),
      ))!.openAttempt,
      isNull,
    );

    // 撤销：提交与调度一起撤回，确认前的改判、手改档位与确认按钮回来。
    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    final undoneAttempt = (await tester.runAsync(
      () => scope!.testing.attempts.byId(openAttemptId),
    ))!;
    expect(undoneAttempt.submitted, isFalse);
    expect(undoneAttempt.answerText, answer);
    final undoneQuestion = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(undoneQuestion.mastery, QuestionMastery.unrated);
    expect(undoneQuestion.intervalDays, 1);
    expect(undoneQuestion.nextReviewAt, now.add(const Duration(days: 1)));
    expect(find.byKey(const ValueKey('learning-receipt')), findsNothing);
    expect(
      find.byKey(const ValueKey('learning-confirm-button')),
      findsOneWidget,
    );
    expect(find.text('我的作答'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('learning-answer-line-3')),
      findsOneWidget,
    );
    expect(find.text('掌握度：已掌握'), findsOneWidget);
    await tapVisible(tester, find.text('取消更改'));
    expect(find.byType(ZhixinMasteryTicks), findsNothing);
    expect(find.text('AI 建议：模糊'), findsOneWidget);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-adopt-mastery')),
    );
    expect(find.text('掌握度：模糊'), findsOneWidget);
    expect(
      (await readQuestion(tester, questionId)).mastery,
      QuestionMastery.unrated,
    );
    expect(find.textContaining('（1 天后）'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    expect(
      (await readQuestion(tester, questionId)).mastery,
      QuestionMastery.vague,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('模型判有误时不预选对错，直接确认保留原掌握度与间隔', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) {
      if (context.mode == BuddyMode.grade) {
        return BuddyReply(
          text: '移项时符号写反了。',
          gradeResult: GradeAttemptDraft(
            attemptId: context.attempt!.id,
            modelResult: AttemptModelResult.wrong,
            modelBasis: '移项之后符号应当相反。',
            feedback: '把第二行移到右边时改一次符号。',
            firstErrorPoint: '第二步移项',
            suggestedMastery: QuestionMastery.unmastered,
          ),
        );
      }
      return const BuddyReply(text: '提示');
    });
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final questionId = (await tester.runAsync(
      () => scope!.testing.questions.create(
        stem: '移项符号',
        mastery: QuestionMastery.basic,
        intervalDays: 4,
      ),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await expandAnswer(tester);
    await tester.enterText(draftField(), 'x + 1 = 2\nx = 2 + 1');
    await tester.pump();
    await reviewAnswer(tester, withModel: true);
    await waitForFinder(tester, find.text('有误'));
    await settle(tester);

    expect(find.text('有误'), findsOneWidget);
    expect(find.text('第 2 行有误'), findsOneWidget);
    expect(find.text('第二步移项'), findsOneWidget);
    expect(find.text('移项之后符号应当相反。'), findsOneWidget);
    expect(find.text('没有发现错误'), findsNothing);
    expect(find.text('AI 批改'), findsOneWidget);
    expect(find.text('取消判定'), findsNothing);
    expect(find.text('按未判定记录'), findsOneWidget);
    expect(find.text('按错误记录'), findsOneWidget);
    expect(find.text('AI 建议：未掌握'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    final attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.submitted, isTrue);
    expect(attempt.isCorrect, isNull);
    expect(attempt.modelResult, AttemptModelResult.wrong);
    final question = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(question.mastery, QuestionMastery.basic);
    expect(question.intervalDays, 4);
    expect(question.nextReviewAt, isNull);
    expect(find.textContaining('建议复习'), findsNothing);
    expect(find.textContaining('不再建议复习'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('模型可用时仍可手动核对，按未判定记录和撤销均不发送答案', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) => const BuddyReply(text: '不应请求批改'));
    await openApp(
      tester,
      ai: ai,
      clock: () => now,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.questions.create(
        stem: '两个互斥的事件一定不独立吗？',
        nextReviewAt: now,
      ),
    ))!;
    await pushLearning(tester, LearningPage(questionId: id));
    expect(find.text('手动订正'), findsNothing);
    await expandAnswer(tester);
    const answer = '还要考虑其中一个事件的概率为零的情况。';
    await tester.enterText(draftField(), answer);
    await settle(tester);
    expect(find.text('请 AI 批改'), findsOneWidget);
    await preview(tester, 'manual-review');
    await tapVisible(tester, find.text('手动订正'));
    await waitForFinder(tester, find.text('按未判定记录'));
    await settle(tester);
    expect(find.text('重试批改'), findsNothing);
    expect(find.text('AI 批改'), findsNothing);
    expect(ai.contexts, isEmpty);
    await tester.tap(find.text('按未判定记录'));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    final result = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(result.submitted, isTrue);
    expect(result.answerText, answer);
    expect(result.isCorrect, isNull);
    expect(result.modelResult, isNull);
    final question = await readQuestion(tester, id);
    expect(question.mastery, QuestionMastery.unrated);
    expect(question.nextReviewAt, now);
    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitForFinder(tester, find.text('按未判定记录'));
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tester.widget<EditableText>(draftText()).controller.text, answer);
    expect(ai.contexts, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已配置模型也可以空白直判，撤销恢复原复习日期并可重新判错', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) => const BuddyReply(text: '不应请求批改'));
    await openApp(
      tester,
      ai: ai,
      clock: () => now,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final id = (await tester.runAsync(
      () =>
          scope!.testing.questions.create(stem: '在纸上完成的练习', nextReviewAt: now),
    ))!;
    await pushLearning(tester, LearningPage(questionId: id));
    final correct = find.byKey(const ValueKey('learning-verdict-correct'));
    final wrong = find.byKey(const ValueKey('learning-verdict-wrong'));
    final receipt = find.byKey(const ValueKey('learning-receipt'));
    final confirm = find.byKey(const ValueKey('learning-confirm-button'));
    expect(find.text('做对了').hitTestable(), findsOneWidget);
    expect(find.text('做错了').hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-submit-button')), findsNothing);
    expect(draftText(), findsNothing);
    expect(find.byType(ZhixinMasteryTicks), findsNothing);
    expect(find.text('未评价'), findsNothing);
    expect(find.text('未掌握'), findsNothing);
    await tester.tap(correct);
    await tester.tap(correct);
    await waitForFinder(tester, receipt);
    await settle(tester);
    expect(confirm, findsNothing);
    expect(find.text('我的作答'), findsNothing);
    final first = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(first.submitted, isTrue);
    expect(first.isCorrect, isTrue);
    expect(first.answerText, isEmpty);
    expect(first.imageHashes, isEmpty);
    expect(first.modelResult, isNull);
    expect((await readQuestion(tester, id)).nextReviewAt!.isAfter(now), isTrue);
    expect((await readQuestion(tester, id)).mastery, QuestionMastery.unrated);
    expect(find.byType(ZhixinMasteryTicks), findsNothing);
    expect(find.text('添加掌握度'), findsNothing);
    expect(find.text('历次作答'), findsNothing);
    expect(find.text('独立完成'), findsNothing);
    expect(ai.contexts, isEmpty);

    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitForFinder(tester, wrong.hitTestable());
    await settle(tester);
    expect(receipt, findsNothing);
    expect(confirm, findsNothing);
    final restored = await readQuestion(tester, id);
    expect(restored.nextReviewAt!.isAtSameMomentAs(now), isTrue);
    expect(restored.mastery, QuestionMastery.unrated);
    await tester.tap(wrong);
    await waitForFinder(tester, receipt);
    await settle(tester);
    final second = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(second.id, first.id);
    expect(second.submitted, isTrue);
    expect(second.isCorrect, isFalse);
    expect(second.modelResult, isNull);
    expect((await readQuestion(tester, id)).mastery, QuestionMastery.unrated);
    expect(ai.contexts, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图文作答收起后仍可直接判错，撤销后内容完整且模型没有收到照片', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) => const BuddyReply(text: '不应请求批改'));
    await openApp(
      tester,
      ai: ai,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final photo = File('${directory.path}/self-rated.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 11)));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '核对自己写的证明'),
    ))!;
    await pushLearning(
      tester,
      LearningPage(
        questionId: id,
        answerImagePicker: (_, _) async => XFile(photo.path),
      ),
    );
    await expandAnswer(tester);
    await tester.tap(find.byKey(const ValueKey('learning-draft-pick-gallery')));
    final image = find.byKey(const ValueKey('learning-draft-image-0'));
    await waitForFinder(tester, image);
    await settle(tester);
    await tester.enterText(draftField(), '最后一步漏了负号');
    await tester.pump();
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-answer-toggle')),
    );
    expect(draftText(), findsNothing);
    await waitForFinder(tester, find.text('请 AI 批改'));
    expect(find.text('请 AI 批改'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-verdict-wrong')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    final attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(attempt.submitted, isTrue);
    expect(attempt.isCorrect, isFalse);
    expect(attempt.answerText, '最后一步漏了负号');
    expect(attempt.imageHashes, hasLength(1));
    expect(attempt.modelResult, isNull);
    expect(ai.contexts, isEmpty);
    expect(ai.sentImages, isEmpty);
    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-answer-toggle')),
    );
    await settle(tester);
    if (draftText().evaluate().isEmpty) await expandAnswer(tester);
    expect(
      tester.widget<EditableText>(draftText()).controller.text,
      attempt.answerText,
    );
    expect(image, findsOneWidget);
    final restored = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attempt.id),
    ))!;
    expect(restored.submitted, isFalse);
    expect(restored.imageHashes, attempt.imageHashes);
    expect(ai.contexts, isEmpty);
  });

  testWidgets('批改需要登录时，从账号页返回保留作答，点重试才再次发送', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) {
      if (call == 0) {
        throw const LlmException(LlmFailure.notConfigured, '还没有登录知新服务');
      }
      return BuddyReply(
        text: '计算结果正确。',
        gradeResult: GradeAttemptDraft(
          attemptId: context.attempt!.id,
          modelResult: AttemptModelResult.correct,
          modelBasis: '计算结果正确。',
          feedback: '计算结果正确。',
        ),
      );
    });
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '1 + 1 = ?'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    await expandAnswer(tester);
    await tester.enterText(draftField(), '1 + 1 = 2');
    await tester.pump();
    await reviewAnswer(tester, withModel: true);
    final login = find.text('登录后继续使用');
    final retry = find.text('重试批改');
    await waitForFinder(tester, login);
    await settle(tester);
    expect(ai.contexts, hasLength(1));
    expect(retry, findsNothing);
    await tester.tap(login);
    await settle(tester);
    expect(find.byType(AccountPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await waitForFinder(tester, retry);
    await settle(tester);
    expect(ai.contexts, hasLength(1), reason: '从账号页返回不自动发送作答');
    expect(login, findsNothing);
    expect(find.text('按未判定记录'), findsOneWidget);
    await tester.tap(retry);
    await waitForFinder(tester, find.text('正确'));
    await settle(tester);
    expect(ai.contexts, hasLength(2));
    expect(ai.contexts.last.attempt!.id, ai.contexts.first.attempt!.id);
    expect(find.text('依据'), findsNothing, reason: '与批改正文相同的依据只显示一次');
    expect(tester.takeException(), isNull);
  });

  testWidgets('无模型时没有批改段与预选，自己判定后确认照常可用', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '没有模型也能订正'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await expandAnswer(tester);
    await tester.enterText(draftField(), '没有模型的答案');
    await tester.pump();
    // 没有模型时求助不记用到提示、不丢输入，并给出恢复入口。
    await tester.tap(find.byKey(const ValueKey('learning-hint-button')));
    await settle(tester);
    expect(find.textContaining('还没有登录知新服务', findRichText: true), findsWidgets);
    expect(find.text('登录后继续使用'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(find.text('要提示'), findsOneWidget);
    expect(tester.widget<EditableText>(draftText()).controller.text, '没有模型的答案');
    var attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.usedHint, isFalse);

    await reviewAnswer(tester);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    // 没有历史作答时省略这一栏，无须先选择掌握度。
    expect(find.text('未启用自动批改，请手动判定。'), findsNothing);
    expect(find.text('部分正确'), findsNothing);
    expect(find.text('有误'), findsNothing);
    expect(find.text('按未判定记录'), findsOneWidget);
    expect(find.text('AI 批改'), findsNothing);
    expect(find.text('历次作答'), findsNothing);
    expect(find.text('添加掌握度'), findsOneWidget);
    attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.submitted, isFalse);
    expect(attempt.modelResult, isNull);

    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-correct')),
    );
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.submitted, isTrue);
    expect(attempt.isCorrect, isTrue);
    final question = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(question.mastery, QuestionMastery.unrated);
    expect(question.nextReviewAt, now.add(const Duration(days: 1)));
    expect(find.byKey(const ValueKey('learning-receipt')), findsOneWidget);
    expect(find.text('我的作答'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('模型判对也不预选，可自行选择、取消或改判为做错，保留先前的掌握度', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) {
      if (context.mode == BuddyMode.grade) {
        return BuddyReply(
          text: '步骤完整，结论正确。',
          gradeResult: GradeAttemptDraft(
            attemptId: context.attempt!.id,
            modelResult: AttemptModelResult.correct,
            modelBasis: '最后结果与参考解法一致。',
            feedback: '步骤完整，结果正确。',
          ),
        );
      }
      return const BuddyReply(text: '提示');
    });
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final questionId = (await tester.runAsync(() async {
      final id = await scope!.testing.questions.create(
        stem: '模型判正确但用户改判',
        mastery: QuestionMastery.basic,
        intervalDays: 3,
        nextReviewAt: now.add(const Duration(days: 3)),
      );
      await scope!.chat.learning.openAttempt(id);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await expandAnswer(tester);
    await tester.enterText(draftField(), '我的作答');
    await tester.pump();
    await reviewAnswer(tester, withModel: true);
    await waitForFinder(tester, find.text('正确'));
    await settle(tester);
    expect(ai.contexts.last.mode, BuddyMode.grade);
    var attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.isCorrect, isNull, reason: '模型批改不写入用户改判字段');
    expect(attempt.modelResult, AttemptModelResult.correct);

    expect(find.text('AI 批改'), findsOneWidget);
    expect(find.text('最后结果与参考解法一致。'), findsOneWidget);
    expect(find.text('没有发现错误'), findsNothing);
    expect(find.text('按未判定记录'), findsOneWidget);
    expect(find.text('按正确记录'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-adopt-verdict')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.isCorrect, isTrue);
    expect(attempt.submitted, isTrue);
    expect(find.text('我的判定：做对了'), findsOneWidget);
    expect(
      (await readQuestion(tester, questionId)).mastery,
      QuestionMastery.basic,
    );
    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    expect(find.text('按未判定记录'), findsNothing);
    await tapVisible(tester, find.text('取消判定'));
    expect(find.text('取消判定'), findsNothing);
    expect(find.text('正确'), findsOneWidget, reason: '取消个人判定仍可查看 AI 批改');
    expect(find.text('按未判定记录'), findsOneWidget);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-wrong')),
    );
    expect(find.textContaining('（1 天后）'), findsOneWidget);
    expect(find.text('未掌握'), findsNothing);
    expect(find.text('基本掌握'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);

    attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.submitted, isTrue);
    expect(attempt.isCorrect, isFalse);
    expect(attempt.modelResult, AttemptModelResult.correct);
    final question = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(question.mastery, QuestionMastery.basic);
    expect(question.intervalDays, 1);
    expect(question.nextReviewAt, now.add(const Duration(days: 1)));
    expect(find.text('建议12月18日复习'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('确认作答后关联的复习待办同步完成，撤销回到未完成', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final (questionId, todoId) = (await tester.runAsync(() async {
      final questionId = await scope!.testing.questions.create(
        stem: '有待办的复习题',
        nextReviewAt: now,
      );
      final todoId = await scope!.testing.tasks.createItem(
        questionId: questionId,
        title: '复习：有待办的复习题',
        startAt: now,
      );
      await scope!.chat.learning.openAttempt(questionId);
      return (questionId, todoId);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await expandAnswer(tester);
    await tester.enterText(draftField(), '做完这道题');
    await tester.pump();
    await reviewAnswer(tester);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-correct')),
    );
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);

    var todo = (await tester.runAsync<PlanItem?>(
      () => scope!.testing.tasks.byId(todoId),
    ))!;
    expect(todo.status, PlanItemStatus.done);
    // 提交、掌握度与待办的写入都进待推队列，撤销本身也要同步出去。
    Future<List<String>> outbox() async =>
        (await tester.runAsync<List<String>>(() async {
          final rows = await scope!.testing.db.rawQuery(
            'SELECT table_name, row_id FROM sync_outbox',
          );
          return [
            for (final row in rows) '${row['table_name']}/${row['row_id']}',
          ];
        }))!;
    var queued = await outbox();
    expect(queued, contains('plan_item/$todoId'));
    expect(queued, contains('question/$questionId'));

    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    todo = (await tester.runAsync<PlanItem?>(
      () => scope!.testing.tasks.byId(todoId),
    ))!;
    expect(todo.status, PlanItemStatus.todo);
    queued = await outbox();
    expect(queued, contains('plan_item/$todoId'));
    expect(queued, contains('question/$questionId'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('重试批改仍无结论时保留自评，确认后收起重试入口且可撤销', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) {
      if (context.mode == BuddyMode.grade) {
        // 批改没有交付 grade_attempt 结论：只有正文，按未取得结构化判定处理。
        return const BuddyReply(text: '这次只给了正文，没有给出批改结论。');
      }
      return const BuddyReply(text: '提示');
    });
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final (questionId, attemptId) = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(stem: '批改失败后确认');
      final attempt = await learning.openAttempt(id);
      return (id, attempt.id);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await expandAnswer(tester);
    await tester.enterText(draftField(), '移项得到 x = 2');
    await tester.pump();
    await reviewAnswer(tester, withModel: true);
    // 批改跑完但没有结构化结论：出现说明与“重试批改”。
    await waitForFinder(tester, find.textContaining('批改未完成。可以重试，或直接保存作答。'));
    await settle(tester);
    expect(find.text('重试批改'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('learning-verdict-correct')));
    await tester.pump();
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-select-mastery')),
    );
    await tapVisible(
      tester,
      find.byKey(const ValueKey('records-filter-mastery-mastered')),
    );
    expect(find.text('掌握度：已掌握'), findsOneWidget);

    final retry = find.text('重试批改');
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pump();
    await waitForFinder(tester, retry);
    await settle(tester);
    expect(ai.contexts.where((c) => c.mode == BuddyMode.grade), hasLength(2));
    expect(find.text('掌握度：已掌握'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);

    // 确认之后不再提供重新批改：新结论没有进入这次提交，不能让界面判定与回执
    // 对不上。
    expect(find.text('重试批改'), findsNothing);
    final confirmed = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attemptId),
    ))!;
    expect(confirmed.submitted, isTrue);
    expect(confirmed.isCorrect, isTrue);
    expect(confirmed.modelResult, isNull);
    expect(
      (await readQuestion(tester, questionId)).mastery,
      QuestionMastery.mastered,
    );

    // 回执仍可撤销：提交回到确认前，判定、掌握度与重试批改的入口一起恢复。
    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    final undone = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attemptId),
    ))!;
    expect(undone.submitted, isFalse);
    expect(find.text('重试批改'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('批改建议标签生成提案，采用可撤销、忽略后不再提示', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) {
      if (context.mode == BuddyMode.grade) {
        return BuddyReply(
          text: '做对了，建议补上这两个标签。',
          gradeResult: GradeAttemptDraft(
            attemptId: context.attempt!.id,
            modelResult: AttemptModelResult.correct,
            suggestedTags: const ['概率', '条件概率'],
          ),
        );
      }
      return const BuddyReply(text: '提示');
    });
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1800),
      clock: () => now,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final (questionId, attemptId) = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '建议标签的题');
      final attempt = await scope!.chat.learning.openAttempt(id);
      return (id, attempt.id);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await expandAnswer(tester);
    await tester.enterText(draftField(), '1 + 1 = 2');
    await tester.pump();
    await reviewAnswer(tester, withModel: true);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-tag-proposal-dismiss')),
    );
    await settle(tester);

    // 提案落库：kind=tag、status=pending，grading_json 里的建议原样保留。
    final stored = (await tester.runAsync(() async {
      final attempt = await scope!.testing.attempts.byId(attemptId);
      final view = await scope!.chat.learning.loadQuestion(questionId);
      return (attempt: attempt, view: view);
    }))!;
    expect(stored.attempt!.grading!.suggestedTags, ['概率', '条件概率']);
    expect(stored.view.tagProposals, hasLength(1));
    expect(stored.view.tagProposals.single.pending, isTrue);
    expect(stored.view.tagProposals.single.tags, ['概率', '条件概率']);
    final proposalJson = stored.view.recentMessages.last.payload!.encode()!;
    expect(proposalJson, contains('"kind":"tag"'));
    expect(proposalJson, contains('"status":"pending"'));
    expect(
      find.byKey(const ValueKey('learning-suggested-tag-概率')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('learning-suggested-tag-条件概率')),
      findsOneWidget,
    );

    // 采用：点击标签栏旁的浅色胶囊，标签写到题目上，提案标为已采用。
    for (final tag in ['概率', '条件概率']) {
      expect(
        tester.getSemantics(find.bySemanticsLabel('采用建议标签 $tag')),
        isSemantics(isButton: true, isEnabled: true, hasTapAction: true),
      );
    }
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-suggested-tag-概率')),
    );
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已采用建议标签'), findsOneWidget);
    var question = await readQuestion(tester, questionId);
    expect(question.tagNames, containsAll(['概率', '条件概率']));
    var view = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(view.tagProposals.single.accepted, isTrue);
    expect(view.tagProposals.single.receiptId, isNotNull);

    // 撤销采用：标签回到采用前，建议标签胶囊重新出现。
    await tapToastUndo(tester);
    question = await readQuestion(tester, questionId);
    expect(question.tagNames, isNot(contains('概率')));
    view = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(view.tagProposals.single.pending, isTrue);
    expect(
      find.byKey(const ValueKey('learning-suggested-tag-概率')),
      findsOneWidget,
    );

    // 忽略：只改提案状态，建议胶囊不再显示。
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-tag-proposal-dismiss')),
    );
    await settle(tester);
    view = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(view.tagProposals, isEmpty);
    expect(
      find.byKey(const ValueKey('learning-tag-proposal-dismiss')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
}
