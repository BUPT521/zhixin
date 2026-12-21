import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' show MaterialPageRoute;
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_menu.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/learning_question_parts.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/fake_server.dart';
import 'workspace_support.dart';

typedef _QuizReply = BuddyReply Function(BuddyContext context, int call);

/// 按上下文与调用次序回答的模型替身。
class _QuizAi implements BuddyAi {
  _QuizAi(this.reply);

  final _QuizReply reply;
  final contexts = <BuddyContext>[];

  @override
  Future<Result<LlmConfig?>> config() async => const Success(LlmConfig());

  @override
  Future<BuddyReply> ask({
    required BuddyContext context,
    required List<ChatMessage> history,
    required String text,
    String? inputMessageId,
    List<LlmImage> images = const [],
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
    LlmConfigSnapshot? configSnapshot,
  }) async {
    contexts.add(context);
    return reply(context, contexts.length - 1);
  }
}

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

  Future<void> pushLearning(WidgetTester tester, LearningPage page) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => page));
    await settle(tester);
  }

  /// 账号已登录时模型才算可用；批改相关用例先走一遍注册，模型才由替身接管。
  Future<void> loginForModel(WidgetTester tester) async {
    await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: 'quiz@example.test',
        password: 'password123',
        code: '123456',
      );
      expect(await scope!.modelReady(), isTrue);
    });
  }

  Finder draftField() => find
      .descendant(of: find.byType(LearningPage), matching: editableFields())
      .first;

  Finder draftText() => find.descendant(
    of: find.byKey(const ValueKey('learning-answer-draft')),
    matching: find.byType(EditableText),
  );

  /// 更多菜单里的一个菜单项；页面上的同名按钮不算。
  Finder menuItem(String label) =>
      find.descendant(of: find.byType(ZhixinMenu), matching: find.text(label));

  Future<void> openLearningMenu(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(LearningPage),
        matching: find.byIcon(FLucideIcons.ellipsis),
      ),
    );
    await settle(tester);
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// 等界面出现目标控件：批改、确认与撤销都有真实异步的落库与重读，单靠
  /// settle 的忙态图标可能刚好错过一帧；这里逐帧给真实异步留时间。
  Future<void> waitForFinder(
    WidgetTester tester,
    Finder finder, {
    int rounds = 240,
  }) async {
    for (var i = 0; i < rounds; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  testWidgets('题目页标题固定，更多菜单只留编辑与删除，参考解法默认折叠', (tester) async {
    final ai = _QuizAi((context, call) => const BuddyReply(text: '提示正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final (first, _) = (await tester.runAsync(() async {
      final convId = await scope!.chat.discussion.createConversation(
        title: '泰勒展开',
      );
      await scope!.testing.conversations.append(
        convId,
        role: MessageRole.user,
        content: '怎么用泰勒展开？',
      );
      final first = await scope!.chat.learning.capture(
        stem: '第一道复习题',
        conversationId: convId,
        referenceSolution: '参考：先换元再代入',
      );
      final second = await scope!.chat.learning.capture(stem: '第二道复习题');
      return (first, second);
    }))!;
    await pushLearning(tester, LearningPage(questionId: first));

    expect(find.text('题目'), findsOneWidget);
    expect(find.text('第一道复习题'), findsOneWidget);
    // 参考解法默认折叠；不防剧透，来源讨论照常显示。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考：先换元再代入'), findsNothing);
    expect(find.textContaining('来自讨论：泰勒展开'), findsOneWidget);
    expect(find.textContaining('上次作答：'), findsNothing);
    // 更多菜单只留编辑与删除，不再有查看完整讲解与重做。
    await openLearningMenu(tester);
    expect(menuItem('编辑题目'), findsOneWidget);
    expect(menuItem('删除题目'), findsOneWidget);
    expect(menuItem('不改掌握度'), findsNothing);
    expect(menuItem('查看完整讲解'), findsNothing);
    expect(menuItem('重做这道题'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('简要提示只有一档：有效交付后记为用到提示，再要一次也不递进', (tester) async {
    final ai = _QuizAi((context, call) => const BuddyReply(text: '提示正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '只要一档提示的题'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    expect(find.text('要提示'), findsOneWidget);
    await tester.tap(find.text('要提示'));
    await waitForFinder(
      tester,
      find.textContaining('提示正文', findRichText: true),
    );
    await settle(tester);

    // 一档提示交付后只把布尔 used_hint 置真，按钮与卡片上都没有等级。
    var attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isTrue);
    expect(find.text('提示'), findsOneWidget);
    expect(find.text('要提示'), findsOneWidget);
    expect(find.textContaining('L1'), findsNothing);
    expect(find.textContaining('L2'), findsNothing);
    expect(find.textContaining('提示 L'), findsNothing);

    // 再要一次仍是同一档提示；used_hint 保持为一，没有等级可以递进。
    await tester.tap(find.text('要提示'));
    await settle(tester);
    expect(ai.contexts, hasLength(2));
    expect(
      ai.contexts.map((context) => context.mode),
      everyElement(BuddyMode.hint),
    );
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isTrue);
    expect(find.text('要提示'), findsOneWidget);
    expect(find.textContaining('检查第'), findsNothing);
    expect(find.textContaining('做对了'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('草稿自动保存，聚焦时出现符号栏并在光标处插入', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '在草稿里写积分'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    expect(find.text('我的草稿'), findsOneWidget);
    expect(find.text('在这里写步骤，可以随时离开，草稿会留着'), findsOneWidget);

    await tester.enterText(draftField(), '第一行');
    await tester.pump();
    expect(find.text('保存中…'), findsOneWidget);
    // 聚焦草稿时出现数学符号栏。
    expect(find.byKey(const ValueKey('learning-symbol-∫')), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(find.text('已自动保存'), findsOneWidget);
    var draft = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(draft.answerText, '第一行');
    expect(draft.submitted, isFalse);

    // 把光标放到“第一”之后，点 ∫ 插到光标处而不是末尾。
    final controller = tester.widget<EditableText>(draftText()).controller;
    controller.selection = const TextSelection.collapsed(offset: 2);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-symbol-∫')));
    await tester.pump();
    expect(controller.text, '第一∫行');
    expect(controller.selection.baseOffset, 3);
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    draft = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(draft.answerText, '第一∫行');
    expect(tester.takeException(), isNull);
  });

  testWidgets('完整讲解随时可打开，交付后同样记为用到提示', (tester) async {
    final ai = _QuizAi(
      (context, call) => BuddyReply(
        text: context.mode == BuddyMode.explain ? '分步讲解正文' : '提示正文',
      ),
    );
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(
        stem: '随时可以看讲解的题',
        referenceSolution: '参考：先配方',
      ),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    // 没有先要过提示也能直接看完整讲解：不弹确认、不要求先递进等级。
    expect(find.text('查看完整讲解'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-explain-button')));
    await waitForFinder(
      tester,
      find.textContaining('分步讲解正文', findRichText: true),
    );
    await settle(tester);
    expect(
      find.byKey(const ValueKey('confirm-full-explanation')),
      findsNothing,
    );
    expect(ai.contexts, hasLength(1));
    expect(ai.contexts.single.mode, BuddyMode.explain);
    expect(ai.contexts.single.question!.stem, '随时可以看讲解的题');
    expect(find.text('讲解'), findsOneWidget);
    expect(find.text('查看完整讲解'), findsOneWidget);
    final attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    // 完整讲解交付有效正文，与简要提示一样把这次作答记为用到提示。
    expect(attempt.usedHint, isTrue);
    // 参考解法在题卡里默认折叠，随时可以展开对照。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考：先配方'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提示失败保留输入，可重试并成功记为用到提示', (tester) async {
    final ai = _QuizAi(
      (context, call) => call == 0
          ? const BuddyReply(text: '只给半句提示', truncated: true)
          : const BuddyReply(text: '修好的提示'),
    );
    await openApp(tester, ai: ai, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '提示失败也不丢输入'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.enterText(draftField(), '还在这里的草稿');
    await tester.pump();
    await tester.tap(find.text('要提示'));
    await settle(tester);

    // 截断的提示不算交付，失败说明与重试入口在页面上，输入保持不变。
    expect(find.textContaining('回答被截断'), findsOneWidget);
    expect(find.text('重试这次回答'), findsOneWidget);
    expect(find.text('要提示'), findsOneWidget);
    expect(find.textContaining('只给半句提示'), findsWidgets);
    expect(tester.widget<EditableText>(draftText()).controller.text, '还在这里的草稿');
    var attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isFalse);

    await tester.tap(find.text('重试这次回答'));
    await waitForFinder(
      tester,
      find.textContaining('修好的提示', findRichText: true),
    );
    await settle(tester);
    expect(ai.contexts, hasLength(2));
    expect(
      ai.contexts.map((context) => context.mode),
      everyElement(BuddyMode.hint),
    );
    expect(find.text('要提示'), findsOneWidget);
    expect(find.text('重试这次回答'), findsNothing);
    expect(tester.widget<EditableText>(draftText()).controller.text, '还在这里的草稿');
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交后 AI 判定可直接改判并落库，撤销回到未确认', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = _QuizAi((context, call) {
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
    await tester.enterText(draftField(), answer);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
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
    expect(questionBefore.mastery, QuestionMastery.unmastered);
    expect(questionBefore.intervalDays, 1);
    expect(questionBefore.reviewCount, 1);

    // 结论、说明、我的作答、错行与依据。
    expect(find.text('部分正确'), findsOneWidget);
    expect(find.textContaining('方法对了，最后一步代入上下限时出错'), findsWidgets);
    expect(find.text('我的作答'), findsOneWidget);
    expect(find.text('第 3 行有误'), findsOneWidget);
    expect(find.text('错在哪'), findsOneWidget);
    expect(find.text('第 3 行代入上下限时出错'), findsOneWidget);
    expect(find.text('依据'), findsOneWidget);
    expect(find.textContaining('上限代入 1 应得到 e'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('learning-answer-line-3')),
      findsOneWidget,
    );
    // partial 不预选对错，并说明模型没有替用户决定。
    expect(find.textContaining('模型判「部分正确」，没有替你决定对错'), findsOneWidget);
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
    expect(find.text('有误'), findsWidgets);
    expect(find.text('当时掌握度'), findsOneWidget);

    // 没有选对错时按未判定结算，保持原档与原间隔：下次复习仍是 1 天后。
    expect(find.textContaining('（1 天后）'), findsOneWidget);

    // 用户直接改判：做对且没有用过提示 → 基本掌握、1 天后。
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-correct')),
    );
    expect(find.text('基本掌握'), findsWidgets);
    expect(find.textContaining('（1 天后）'), findsOneWidget);
    expect(find.textContaining('模型判「部分正确」，没有替你决定对错'), findsNothing);

    // 手动改档：点掌握度四格里的“已掌握”→ 按 manualMasteryOverride 退出每日复习。
    final interactive = find.descendant(
      of: find.byType(ZhixinMasteryTicks).last,
      matching: find.byType(GestureDetector),
    );
    expect(interactive, findsNWidgets(4));
    await tester.tap(interactive.at(3));
    await tester.pump();
    expect(find.text('已掌握'), findsOneWidget);
    expect(find.text('不再自动复习（可在学习库里抽查）'), findsOneWidget);
    expect(find.text('按建议掌握度'), findsOneWidget);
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
    // 题卡与订正的掌握度都显示为已掌握（提交成功后题卡随之刷新）。
    expect(find.text('已掌握'), findsWidgets);
    expect(find.byKey(const ValueKey('learning-receipt')), findsOneWidget);
    expect(find.text('已更新掌握度与复习日期'), findsOneWidget);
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
    expect(undoneQuestion.mastery, QuestionMastery.unmastered);
    expect(undoneQuestion.intervalDays, 1);
    expect(undoneQuestion.reviewCount, 1);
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
    expect(find.text('已掌握'), findsOneWidget);
    expect(find.text('按建议掌握度'), findsOneWidget);

    // 改回按建议掌握度：做对了、没用提示 → 基本掌握、1 天后，再确认即可。
    await tapVisible(tester, find.text('按建议掌握度'));
    expect(find.text('基本掌握'), findsWidgets);
    expect(find.textContaining('（1 天后）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('模型判有误时预选做错了，直接确认按做错结算', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = _QuizAi((context, call) {
      if (context.mode == BuddyMode.grade) {
        return BuddyReply(
          text: '移项时符号写反了。',
          gradeResult: GradeAttemptDraft(
            attemptId: context.attempt!.id,
            modelResult: AttemptModelResult.wrong,
            modelBasis: '移项之后符号应当相反。',
            feedback: '把第二行移到右边时改一次符号。',
            firstErrorPoint: '第二步移项',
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
      () => scope!.chat.learning.capture(stem: '移项符号'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.enterText(draftField(), 'x + 1 = 2\nx = 2 + 1');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('有误'));
    await settle(tester);

    expect(find.text('有误'), findsOneWidget);
    expect(find.text('第 2 行有误'), findsOneWidget);
    expect(find.text('第二步移项'), findsOneWidget);
    expect(find.text('移项之后符号应当相反。'), findsOneWidget);
    expect(find.text('没有发现错误'), findsNothing);
    // 预选“做错了”：不再点判定直接确认，也按做错结算并降为未掌握、次日复习。
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    final attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.submitted, isTrue);
    expect(attempt.isCorrect, isFalse);
    expect(attempt.modelResult, AttemptModelResult.wrong);
    final question = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(question.mastery, QuestionMastery.unmastered);
    expect(question.intervalDays, 1);
    expect(question.nextReviewAt, now.add(const Duration(days: 1)));
    expect(find.textContaining('（1 天后）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无模型时没有批改段与预选，自己判定后确认照常可用', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '没有模型也能订正'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.enterText(draftField(), '没有模型的答案');
    await tester.pump();
    // 没有模型时求助不记用到提示、不丢输入，并给出恢复入口。
    await tester.tap(find.byKey(const ValueKey('learning-hint-button')));
    await settle(tester);
    expect(find.textContaining('这次没有生成回答', findRichText: true), findsWidgets);
    expect(find.text('重试这次回答'), findsOneWidget);
    expect(find.text('要提示'), findsOneWidget);
    expect(tester.widget<EditableText>(draftText()).controller.text, '没有模型的答案');
    var attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.usedHint, isFalse);

    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
    await settle(tester);
    // 无批改段、无预选；第一次做写“第一次做”；判定与控制照常。
    expect(find.text('这次没有模型批改，对错自己判，参考解法照常可看。'), findsOneWidget);
    expect(find.text('部分正确'), findsNothing);
    expect(find.text('有误'), findsNothing);
    expect(find.text('选一项再确认，或直接确认按未判定记录。'), findsOneWidget);
    expect(find.text('第一次做'), findsOneWidget);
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
    expect(question.mastery, QuestionMastery.basic);
    expect(question.nextReviewAt, now.add(const Duration(days: 1)));
    expect(find.byKey(const ValueKey('learning-receipt')), findsOneWidget);
    expect(find.text('我的作答'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('来自讨论入口与回到讨论都转交 planItemId', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    final (convId, questionId) = (await tester.runAsync(() async {
      final convId = await scope!.chat.discussion.createConversation(
        title: '泰勒展开',
      );
      await scope!.testing.conversations.append(
        convId,
        role: MessageRole.user,
        content: '怎么用泰勒展开？',
      );
      final questionId = await scope!.chat.learning.capture(
        stem: '用泰勒展开求极限',
        conversationId: convId,
      );
      return (convId, questionId);
    }))!;
    await pushLearning(
      tester,
      LearningPage(questionId: questionId, planItemId: 'plan-item-1'),
    );

    expect(find.textContaining('来自讨论：泰勒展开'), findsOneWidget);
    await tester.tap(find.textContaining('来自讨论：泰勒展开'));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).planItemId,
      'plan-item-1',
    );
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);

    await tester.enterText(draftField(), '写到这里');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
    await settle(tester);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-correct')),
    );
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.text('回到讨论'));
    await settle(tester);
    expect(find.text('回到讨论'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-primary-action')));
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).planItemId,
      'plan-item-1',
    );
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      convId,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('模型判正确时可改判为做错，确认后按改判结算并降为未掌握', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = _QuizAi((context, call) {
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
        reviewCount: 1,
        nextReviewAt: now.add(const Duration(days: 3)),
      );
      await scope!.chat.learning.openAttempt(id);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.enterText(draftField(), '我的作答');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('正确'));
    await settle(tester);
    expect(ai.contexts.last.mode, BuddyMode.grade);
    var attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.isCorrect, isNull, reason: '模型批改不写入用户改判字段');
    expect(attempt.modelResult, AttemptModelResult.correct);

    // 模型判正确时预选“做对了”（说明文字已经按有结论写）；改判为“做错了”后
    // 预览降为未掌握、次日复习。
    expect(find.textContaining('模型判「正确」，可以直接改判'), findsOneWidget);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-wrong')),
    );
    expect(find.textContaining('（1 天后）'), findsOneWidget);
    expect(find.text('未掌握'), findsWidgets);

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
    expect(question.mastery, QuestionMastery.unmastered);
    expect(question.intervalDays, 1);
    expect(question.reviewCount, 2);
    expect(question.nextReviewAt, now.add(const Duration(days: 1)));
    expect(find.textContaining('（1 天后）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('看完整讲解前不弹确认，参考解法与历次作答默认折叠、题卡仍可展开', (tester) async {
    final ai = _QuizAi((context, call) => const BuddyReply(text: '完整讲解正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(
        stem: '看完整讲解时放开历史',
        referenceSolution: '参考：先把被积函数展开',
      );
      final first = await learning.openAttempt(id);
      await learning.submit(
        attemptId: first.id,
        answerText: '历史作答',
        isCorrect: false,
      );
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    // 参考解法与历次作答都在题卡里默认折叠，不防剧透也不再额外隐藏。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考：先把被积函数展开'), findsNothing);
    expect(find.textContaining('上次作答：'), findsOneWidget);
    expect(find.textContaining('历史作答'), findsNothing);

    // 点“查看完整讲解”直接请求分步讲解，不再先弹确认。
    await tester.tap(find.byKey(const ValueKey('learning-explain-button')));
    await waitForFinder(
      tester,
      find.textContaining('完整讲解正文', findRichText: true),
    );
    await settle(tester);
    expect(
      find.byKey(const ValueKey('confirm-full-explanation')),
      findsNothing,
    );

    expect(ai.contexts, hasLength(1));
    final context = ai.contexts.single;
    expect(context.mode, BuddyMode.explain);
    expect(context.question!.referenceSolution, '参考：先把被积函数展开');
    expect(
      context.recentAttempts.map((item) => item.attempt.answerText),
      contains('历史作答'),
    );
    // 模型能读到参考解法与历次作答；页面上参考解法仍折叠，点开后能看到全文。
    expect(find.text('讲解'), findsOneWidget);
    expect(find.text('参考解法'), findsOneWidget);
    await tapVisible(tester, find.text('参考解法'));
    expect(
      find.textContaining('参考：先把被积函数展开', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('历史作答'), findsNothing);

    // 完整讲解与简要提示一样记为用到提示，按钮仍是“要提示”。
    expect(find.text('要提示'), findsOneWidget);
    final attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('讨论去作答后来自讨论与回到讨论都退回原讨论页', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final (conversationId, questionId) = (await tester.runAsync(() async {
      final conversation = await scope!.chat.discussion.createConversation(
        title: '讨论里的题目',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '怎么从条件入手？',
      );
      final question = await scope!.chat.learning.capture(
        stem: '讨论里的题目',
        conversationId: conversation,
      );
      return (conversation, question);
    }))!;
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(
          conversationId: conversationId,
          planItemId: 'plan-discussion',
        ),
      ),
    );
    await settle(tester);

    await tester.ensureVisible(find.text('去作答'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去作答'));
    await settle(tester);
    var page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.fromDiscussion, isTrue);
    expect(page.planItemId, 'plan-discussion');
    await waitForFinder(tester, find.textContaining('来自讨论：讨论里的题目'));

    // “来自讨论”只退回栈里原来的讨论页，不另推一页。
    await tester.ensureVisible(find.textContaining('来自讨论：讨论里的题目'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('来自讨论：讨论里的题目'));
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    expect(find.byType(DiscussionPage, skipOffstage: false), findsOneWidget);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).planItemId,
      'plan-discussion',
    );

    // 再进去确认作答：“回到讨论”仍只 pop 回同一个讨论页。
    await tester.ensureVisible(find.text('去作答'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去作答'));
    await settle(tester);
    page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.fromDiscussion, isTrue);
    await tester.enterText(draftField(), '从讨论里写下的答案');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
    await settle(tester);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-correct')),
    );
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.text('回到讨论'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('learning-primary-action')));
    await settle(tester);

    expect(find.byType(LearningPage), findsNothing);
    expect(find.byType(DiscussionPage, skipOffstage: false), findsOneWidget);
    final discussion = tester.widget<DiscussionPage>(
      find.byType(DiscussionPage),
    );
    expect(discussion.conversationId, conversationId);
    expect(discussion.planItemId, 'plan-discussion');
    expect(questionId, isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('讨论提题求助后从学习库重开仍显示来源讨论并能回到讨论', (tester) async {
    final ai = _QuizAi((context, call) => const BuddyReply(text: '提示正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final conversationId = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(
        title: '带帮助消息的来源题',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '带帮助消息的来源题',
      );
      return id;
    }))!;
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: conversationId),
      ),
    );
    await settle(tester);
    await tester.ensureVisible(find.text('去作答'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去作答'));
    await settle(tester);
    final opened = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(opened.fromDiscussion, isTrue);
    await tester.tap(find.text('要提示'));
    await waitForFinder(
      tester,
      find.textContaining('提示正文', findRichText: true),
    );
    await settle(tester);

    // 离开题目页回到讨论，再退出到首页，然后从学习库重开这道题。
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    await waitForFinder(tester, find.text('带帮助消息的来源题'));
    await settle(tester);
    await tester.ensureVisible(find.text('带帮助消息的来源题').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('带帮助消息的来源题').first);
    await settle(tester);

    expect(find.byType(LearningPage), findsOneWidget);
    final reopened = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(reopened.fromDiscussion, isFalse);
    await waitForFinder(tester, find.textContaining('来自讨论：带帮助消息的来源题'));
    expect(find.textContaining('来自讨论：带帮助消息的来源题'), findsOneWidget);

    await tester.enterText(draftField(), '学习库重开后的答案');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
    await settle(tester);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-correct')),
    );
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.text('回到讨论'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('learning-primary-action')));
    await settle(tester);

    expect(find.byType(LearningPage), findsNothing);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      conversationId,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交后批改视图仍显示来源讨论并可打开', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final (conversationId, questionId) = (await tester.runAsync(() async {
      final conversation = await scope!.chat.discussion.createConversation(
        title: '复习来源讨论',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '复习里的来源题',
      );
      final question = await scope!.chat.learning.capture(
        stem: '复习里的来源题',
        conversationId: conversation,
      );
      return (conversation, question);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    // 不防剧透：未提交时也显示来源讨论入口。
    await waitForFinder(tester, find.textContaining('来自讨论：复习来源讨论'));
    expect(find.textContaining('来自讨论：复习来源讨论'), findsOneWidget);

    await tester.enterText(draftField(), '复习里写下的答案');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
    await settle(tester);
    await waitForFinder(tester, find.textContaining('来自讨论：复习来源讨论'));
    expect(find.textContaining('来自讨论：复习来源讨论'), findsOneWidget);

    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-verdict-correct')),
    );
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    expect(find.textContaining('来自讨论：复习来源讨论'), findsOneWidget);

    await tester.ensureVisible(find.textContaining('来自讨论：复习来源讨论'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('来自讨论：复习来源讨论'));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      conversationId,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('来源讨论已删除时入口降级为“来源已删除”，不再可点', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final (conversationId, questionId) = (await tester.runAsync(() async {
      final conversation = await scope!.chat.discussion.createConversation(
        title: '会被删掉的来源讨论',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '来源提问',
      );
      final question = await scope!.chat.learning.capture(
        stem: '来源被删除的题',
        conversationId: conversation,
      );
      await scope!.chat.discussion.clear(conversation);
      return (conversation, question);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await waitForFinder(tester, find.text('来源已删除'));
    expect(find.text('来源已删除'), findsOneWidget);
    expect(find.textContaining('来自讨论：'), findsNothing);
    // 降级之后不可点：点它不会离开题目页，也不会打开已删除的讨论。
    await tester.tap(find.text('来源已删除'));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(conversationId, isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('只读相似题按同标签与题干相似度展示，不写回执不改原题', (tester) async {
    await openApp(tester, size: const Size(390, 1600), clock: () => now);
    final (
      questionId,
      taggedId,
      stemLikeId,
      unrelatedId,
    ) = (await tester.runAsync(() async {
      final questions = scope!.testing.questions;
      final questionId = await questions.create(
        stem: '求定积分的值',
        tags: const ['微积分'],
      );
      final taggedId = await questions.create(stem: '求极限', tags: const ['微积分']);
      final stemLikeId = await questions.create(stem: '求定积分的值是多少');
      final unrelatedId = await questions.create(stem: '化学式配平');
      await scope!.chat.learning.openAttempt(questionId);
      return (questionId, taggedId, stemLikeId, unrelatedId);
    }))!;
    final receiptsBefore = (await tester.runAsync(
      () => scope!.testing.receipts.active(),
    ))!.length;
    final editedBefore = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!.updatedAt;

    await pushLearning(tester, LearningPage(questionId: questionId));
    expect(find.text('相似题'), findsOneWidget);

    // 折叠里默认不铺开，点开只看到同标签与题干相近的两道，无关题不出现。
    await tapVisible(tester, find.text('相似题'));
    expect(find.byKey(ValueKey('learning-similar-$taggedId')), findsOneWidget);
    expect(
      find.byKey(ValueKey('learning-similar-$stemLikeId')),
      findsOneWidget,
    );
    expect(find.byKey(ValueKey('learning-similar-$unrelatedId')), findsNothing);
    expect(find.text('同标签：微积分'), findsOneWidget);
    expect(find.text('题干相近'), findsOneWidget);

    // 只读：点相似题不打开别的页面，不写回执，也不改原题。
    await tester.tap(find.byKey(ValueKey('learning-similar-$taggedId')));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(
      (await tester.runAsync(() => scope!.testing.receipts.active()))!.length,
      receiptsBefore,
    );
    expect(
      (await tester.runAsync(() => scope!.testing.questions.byId(questionId)))!
          .updatedAt,
      editedBefore,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('本题求助线程只显示本题线程消息，并能从入口打开该线程', (tester) async {
    final ai = _QuizAi((context, call) => const BuddyReply(text: '本题提示正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final (questionId, threadQuestionId) = (await tester.runAsync(() async {
      final conversationId = await scope!.chat.discussion.createConversation(
        title: '自由讨论里的题',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '自由讨论里提到这道题的消息',
      );
      final questionId = await scope!.chat.learning.capture(
        stem: '本题求助线程的题',
        conversationId: conversationId,
      );
      final threadQuestionId = await scope!.chat.learning.capture(
        stem: '另一道题的线程',
      );
      // 另一道题的求助线程先有一条提示，不应出现在本题页面上。
      await scope!.chat.learning.help(
        questionId: threadQuestionId,
        mode: BuddyMode.hint,
      );
      return (questionId, threadQuestionId);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.text('要提示'));
    await waitForFinder(
      tester,
      find.textContaining('本题提示正文', findRichText: true),
    );
    await settle(tester);

    // 只显示本题作答线程里的帮助消息，自由讨论与另一道题的线程都不混入。
    expect(find.textContaining('本题提示正文', findRichText: true), findsOneWidget);
    expect(find.textContaining('自由讨论里提到这道题的消息'), findsNothing);
    expect(find.textContaining('另一道题的线程'), findsNothing);
    expect(find.byKey(const ValueKey('learning-help-thread')), findsOneWidget);

    final thread = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.helpThreadId;
    expect(thread, isNotNull);
    expect(threadQuestionId, isNotEmpty);

    await tester.ensureVisible(
      find.byKey(const ValueKey('learning-help-thread')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('learning-help-thread')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      thread,
    );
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

    await tester.enterText(draftField(), '做完这道题');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('这次没有模型批改，对错自己判，参考解法照常可看。'));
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

  testWidgets('删除题目后回到学习库并可撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '要删掉的题'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await openLearningMenu(tester);
    await tester.tap(find.text('删除题目'));
    await settle(tester);
    await tester.tap(find.text('删除'));
    // 提示条会被 settle 里的 clearToasts 收起，这里只等它出现再点撤销。
    await waitForFinder(tester, find.text('撤销'));
    await tester.pumpAndSettle();

    expect(find.byType(LearningPage), findsNothing);
    Future<Object?> deletedAt() => tester.runAsync<Object?>(() async {
      final rows = await scope!.testing.db.rawQuery(
        'SELECT deleted_at FROM question WHERE id = ?',
        [questionId],
      );
      return rows.single['deleted_at'];
    });
    expect(await deletedAt(), isNotNull);
    expect(find.text('撤销'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(await deletedAt(), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('批改失败后确认提交不再提供重新批改，撤销仍可用', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = _QuizAi((context, call) {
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

    await tester.enterText(draftField(), '移项得到 x = 2');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    // 批改跑完但没有结构化结论：出现说明与“重试这次批改”。
    await waitForFinder(tester, find.textContaining('模型这次没有给出批改结论'));
    await settle(tester);
    expect(find.text('重试这次批改'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('learning-verdict-correct')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);

    // 确认之后不再提供重新批改：新结论没有进入这次提交，不能让界面判定与回执
    // 对不上。
    expect(find.text('重试这次批改'), findsNothing);
    final confirmed = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attemptId),
    ))!;
    expect(confirmed.submitted, isTrue);
    expect(confirmed.isCorrect, isTrue);
    expect(confirmed.modelResult, isNull);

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
    expect(find.text('重试这次批改'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
