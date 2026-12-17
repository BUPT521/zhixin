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
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/learning_question_parts.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/fake_server.dart';
import 'workspace_support.dart';

typedef _QuizReply = BuddyReply Function(BuddyContext context, int call);

/// 按上下文与调用次序回答的模型替身；[stream] 为真时把正文交给流式回调。
class _QuizAi implements BuddyAi {
  _QuizAi(this.reply, {this.stream = false});

  final _QuizReply reply;
  final bool stream;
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
    final result = reply(context, contexts.length - 1);
    if (stream && result.text.isNotEmpty) onText?.call(result.text);
    return result;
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

  testWidgets('复习标题、防剧透与更多菜单按本轮来处显示', (tester) async {
    final ai = _QuizAi((context, call) => const BuddyReply(text: '提示正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final (first, second) = (await tester.runAsync(() async {
      final convId = await scope!.chat.discussion.createConversation(
        title: '泰勒展开',
      );
      final first = await scope!.chat.learning.capture(
        stem: '第一道复习题',
        conversationId: convId,
        referenceSolution: '参考：先换元再代入',
      );
      final second = await scope!.chat.learning.capture(stem: '第二道复习题');
      return (first, second);
    }))!;
    await pushLearning(
      tester,
      LearningPage(
        questionId: first,
        reviewMode: true,
        reviewQueue: [first, second],
        reviewKind: LearningRoundKind.daily,
        reviewIndex: 0,
      ),
    );

    expect(find.text('复习 1 / 2'), findsOneWidget);
    expect(find.text('第一道复习题'), findsOneWidget);
    expect(find.textContaining('参考解法、历次作答和来源讨论已隐藏'), findsOneWidget);
    // 未提交前参考解法、历次作答、来源讨论与“查看历史”都不出现。
    expect(find.text('参考解法'), findsNothing);
    expect(find.textContaining('参考：先换元再代入'), findsNothing);
    expect(find.textContaining('来自讨论：'), findsNothing);
    expect(find.textContaining('上次作答：'), findsNothing);
    expect(find.text('查看历史'), findsNothing);
    // 复习中的菜单只给跳过、看完整讲解与编辑题目。
    await openLearningMenu(tester);
    expect(find.text('跳过，24 小时后再出现'), findsOneWidget);
    expect(find.text('不改掌握度'), findsOneWidget);
    expect(find.text('查看完整讲解'), findsOneWidget);
    expect(find.text('编辑题目'), findsOneWidget);
    expect(find.text('重做这道题'), findsNothing);
    expect(find.text('移出本轮'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('每日复习跳过 24 小时后再出现，推进下一题且不改掌握度', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final (first, second) = (await tester.runAsync(() async {
      final first = await scope!.chat.learning.capture(stem: '今天的第一题');
      final second = await scope!.chat.learning.capture(stem: '今天的第二题');
      return (first, second);
    }))!;
    await pushLearning(
      tester,
      LearningPage(
        questionId: first,
        reviewMode: true,
        reviewQueue: [first, second],
        reviewKind: LearningRoundKind.daily,
        reviewIndex: 0,
      ),
    );

    await openLearningMenu(tester);
    await tester.tap(find.text('跳过，24 小时后再出现'));
    await settle(tester);

    expect(find.text('复习 2 / 2'), findsOneWidget);
    expect(find.text('今天的第二题'), findsOneWidget);
    final skipped = (await tester.runAsync(
      () => scope!.testing.questions.byId(first),
    ))!;
    expect(skipped.mastery, QuestionMastery.unmastered);
    expect(skipped.nextReviewAt, now.add(const Duration(days: 1)));
    expect(skipped.intervalDays, 0);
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
    expect(draft.draftText, '第一行');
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
    expect(draft.draftText, '第一∫行');
    expect(tester.takeException(), isNull);
  });

  testWidgets('提示阶梯逐级推进，L5 先页内确认，取消不请求', (tester) async {
    final ai = _QuizAi(
      (context, call) => BuddyReply(text: 'L${context.hintLevel ?? 0} 提示正文'),
    );
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '要四级提示的题'),
    ))!;
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        reviewMode: true,
        reviewQueue: [questionId],
        reviewKind: LearningRoundKind.daily,
      ),
    );

    expect(find.text('还没用提示'), findsOneWidget);
    for (var level = 1; level <= 4; level++) {
      expect(find.text('要提示 L$level'), findsOneWidget);
      await tester.tap(find.text('要提示 L$level'));
      await settle(tester);
      expect(find.text('已用到 L$level'), findsOneWidget);
      expect(find.textContaining('L$level 提示正文'), findsWidgets);
      final attempt = (await tester.runAsync(
        () => scope!.chat.learning.loadQuestion(questionId),
      ))!.openAttempt!;
      expect(attempt.maxHintLevel, level);
      expect(ai.contexts.last.mode, BuddyMode.hint);
      expect(ai.contexts.last.hintLevel, level);
      expect(ai.contexts.last.hideSpoilers, isTrue);
    }
    expect(find.byKey(const ValueKey('learning-hint-card-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-hint-card-4')), findsOneWidget);

    // L4 之后按钮写“看完整讲解”，先弹页内底部面板；取消不请求 L5。
    expect(find.text('要提示 L5'), findsNothing);
    await tester.tap(find.text('看完整讲解'));
    await settle(tester);
    expect(find.textContaining('记为按提示完成，掌握度最多到模糊，明天再出现'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('confirm-full-explanation')),
      findsOneWidget,
    );
    expect(ai.contexts, hasLength(4));
    await tester.tap(find.text('先不看'));
    await settle(tester);
    expect(
      find.byKey(const ValueKey('confirm-full-explanation')),
      findsNothing,
    );
    expect(ai.contexts, hasLength(4));
    var attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.maxHintLevel, 4);

    await tester.tap(find.text('看完整讲解'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('confirm-full-explanation')));
    await settle(tester);
    expect(ai.contexts, hasLength(5));
    expect(ai.contexts.last.mode, BuddyMode.hint);
    expect(ai.contexts.last.hintLevel, 5);
    expect(find.text('已用到 L5'), findsOneWidget);
    expect(find.textContaining('L5 提示正文'), findsWidgets);
    expect(find.byKey(const ValueKey('learning-hint-card-5')), findsOneWidget);
    expect(find.text('已看完整讲解'), findsOneWidget);
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.maxHintLevel, 5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提示失败保留等级与输入，可重试同一级并成功推进', (tester) async {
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
    await tester.tap(find.text('要提示 L1'));
    await settle(tester);

    // 截断的提示不推进等级，失败说明与重试入口在页面上，输入保持不变。
    expect(find.textContaining('回答被截断'), findsOneWidget);
    expect(find.text('重试这次回答'), findsOneWidget);
    expect(find.text('还没用提示'), findsOneWidget);
    expect(find.textContaining('只给半句提示'), findsWidgets);
    expect(
      tester.widget<ZhixinHintTicks>(find.byType(ZhixinHintTicks)).level,
      0,
    );
    expect(tester.widget<EditableText>(draftText()).controller.text, '还在这里的草稿');
    var attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.maxHintLevel, 0);

    await tester.tap(find.text('重试这次回答'));
    await settle(tester);
    expect(ai.contexts.map((context) => context.hintLevel), [1, 1]);
    expect(find.textContaining('修好的提示'), findsWidgets);
    expect(find.text('已用到 L1'), findsOneWidget);
    expect(find.text('重试这次回答'), findsNothing);
    expect(tester.widget<EditableText>(draftText()).controller.text, '还在这里的草稿');
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.maxHintLevel, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('检查这一步只检查最后一行，取消不调用，不落成提交', (tester) async {
    final ai = _QuizAi(
      (context, call) => const BuddyReply(text: '第 2 行的等号右边再核对一次'),
      stream: true,
    );
    await openApp(tester, ai: ai, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '两步写出结果'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.enterText(draftField(), '第一行写条件\n第二行写结论');
    await tester.pump();

    // 面板里写明检查第 2 行；取消时什么都不调用。
    await tester.tap(find.byKey(const ValueKey('learning-check-button')));
    await settle(tester);
    expect(find.text('检查第 2 行'), findsOneWidget);
    expect(find.textContaining('只看这一行，不给后续步骤，也不算提交'), findsOneWidget);
    expect(find.text('第二行写结论'), findsWidgets);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(ai.contexts, isEmpty);
    var attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.submitted, isFalse);

    // 确认后先保存整份草稿，再把最后一行作为 draftInput 交给检查。
    await tester.tap(find.byKey(const ValueKey('learning-check-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('confirm-check-line')));
    await settle(tester);
    expect(ai.contexts, hasLength(1));
    expect(ai.contexts.single.mode, BuddyMode.check);
    expect(ai.contexts.single.hintLevel, isNull);
    expect(ai.contexts.single.attempt?.draftText, '第二行写结论');
    expect(find.text('检查第 2 行'), findsOneWidget);
    expect(find.textContaining('第 2 行的等号右边再核对一次'), findsWidgets);
    expect(find.text('已用到 L1'), findsNothing);
    attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.submitted, isFalse);
    expect(attempt.draftText, '第一行写条件\n第二行写结论');
    expect(attempt.maxHintLevel, 0);
    final question = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(question.mastery, QuestionMastery.unmastered);
    expect(find.text('这次算'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交后批改进入订正：错行、预选、建议、手改档位与确认撤销', (tester) async {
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
    // partial 预选“暂不判断”，并说明为什么没替用户选。
    expect(find.textContaining('「部分正确」不会替你判对错'), findsOneWidget);

    // 参考解法与历次作答都默认折叠。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考：分部积分'), findsNothing);
    await tapVisible(tester, find.text('参考解法'));
    expect(find.textContaining('参考：分部积分', findRichText: true), findsOneWidget);
    expect(find.text('历次作答'), findsOneWidget);
    expect(find.text('1 次'), findsOneWidget);
    await tapVisible(tester, find.text('历次作答'));
    expect(find.text('自评做错'), findsOneWidget);
    expect(find.text('当时掌握度'), findsOneWidget);

    // 暂不判断保持原档与原间隔：下次复习仍是 1 天后。
    expect(find.textContaining('（1 天后）'), findsOneWidget);

    // 自评改变：做对且没有用过提示 → 基本掌握、3 天后。
    await tapVisible(tester, find.text('做对了'));
    expect(find.text('基本掌握'), findsWidgets);
    expect(find.textContaining('（3 天后）'), findsOneWidget);
    expect(find.textContaining('「部分正确」不会替你判对错'), findsNothing);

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
    expect(find.textContaining('（3 天后）'), findsNothing);

    // 确认才落库：选中的自评与手改档位随一次提交保存。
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

    // 撤销：提交与调度一起撤回，确认前的自评、手改档位与确认按钮回来。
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
    expect(undoneAttempt.answerText, isEmpty);
    expect(undoneAttempt.draftText, answer);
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

    // 改回按建议掌握度：做对了、没用提示 → 基本掌握、3 天后，再确认即可。
    await tapVisible(tester, find.text('按建议掌握度'));
    expect(find.text('基本掌握'), findsWidgets);
    expect(find.textContaining('（3 天后）'), findsOneWidget);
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
    // 预选“做错了”：不点自评直接确认，也按做错结算并降为未掌握、次日复习。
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

  testWidgets('无模型时没有批改段与预选，自评确认照常可用', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '没有模型也能订正'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.enterText(draftField(), '没有模型的答案');
    await tester.pump();
    // 没有模型时求助不推进提示等级、不丢输入，并给出恢复入口。
    await tester.tap(find.byKey(const ValueKey('learning-hint-button')));
    await settle(tester);
    expect(find.textContaining('这次没有生成回答', findRichText: true), findsWidgets);
    expect(find.text('重试这次回答'), findsOneWidget);
    expect(find.text('还没用提示'), findsOneWidget);
    expect(tester.widget<EditableText>(draftText()).controller.text, '没有模型的答案');
    var attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.maxHintLevel, 0);

    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('这次没有模型批改，自评和对照参考解法照常可用。'));
    await settle(tester);
    // 无批改段、无预选；第一次做写“第一次做”；自评照常。
    expect(find.text('这次没有模型批改，自评和对照参考解法照常可用。'), findsOneWidget);
    expect(find.text('部分正确'), findsNothing);
    expect(find.text('有误'), findsNothing);
    expect(find.text('选一项，或者直接确认、保持原档。'), findsOneWidget);
    expect(find.text('第一次做'), findsOneWidget);
    attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.submitted, isFalse);
    expect(attempt.modelResult, isNull);

    await tapVisible(tester, find.text('做对了'));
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
    await waitForFinder(tester, find.text('这次没有模型批改，自评和对照参考解法照常可用。'));
    await settle(tester);
    await tapVisible(tester, find.text('做对了'));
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

  testWidgets('模型判正确后改选暂不判断，确认时掌握度与间隔保持', (tester) async {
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
        stem: '模型判正确但暂不判断',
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
    expect(attempt.isCorrect, isTrue);
    expect(attempt.modelResult, AttemptModelResult.correct);

    // 改选“暂不判断”后，预览按未判定分支保持基本掌握与 3 天间隔。
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-self-eval-undecided')),
    );
    expect(find.textContaining('（3 天后）'), findsOneWidget);
    expect(find.text('已掌握'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);

    attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.submitted, isTrue);
    expect(attempt.isCorrect, isNull);
    expect(attempt.modelResult, AttemptModelResult.correct);
    final question = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(question.mastery, QuestionMastery.basic);
    expect(question.intervalDays, 3);
    expect(question.reviewCount, 2);
    expect(question.nextReviewAt, now.add(const Duration(days: 3)));
    expect(find.textContaining('（3 天后）'), findsOneWidget);
    expect(find.text('已掌握'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('复习看完整讲解确认后只对该次请求放开参考解法与历史，重试沿用', (tester) async {
    final ai = _QuizAi(
      (context, call) => call == 0
          ? const BuddyReply(text: '只返回半截讲解', truncated: true)
          : const BuddyReply(text: 'L5 完整讲解'),
    );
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
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        reviewMode: true,
        reviewQueue: [questionId],
        reviewKind: LearningRoundKind.daily,
      ),
    );
    expect(find.text('参考解法'), findsNothing);
    expect(find.textContaining('历史作答'), findsNothing);

    await openLearningMenu(tester);
    await tester.tap(find.text('查看完整讲解'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('confirm-full-explanation')));
    await waitForFinder(tester, find.text('重试这次回答'));
    await settle(tester);

    expect(ai.contexts, hasLength(1));
    var context = ai.contexts.single;
    expect(context.reviewMode, isTrue);
    expect(context.revealHistoryInReview, isTrue);
    expect(context.hideSpoilers, isFalse);
    expect(context.question!.referenceSolution, '参考：先把被积函数展开');
    expect(
      context.recentAttempts.map((item) => item.attempt.answerText),
      contains('历史作答'),
    );
    // 只放开这一次请求，编辑界面仍保持防剧透。
    expect(find.textContaining('参考解法、历次作答和来源讨论已隐藏'), findsOneWidget);
    expect(find.text('参考解法'), findsNothing);
    expect(find.textContaining('历史作答'), findsNothing);

    await tester.tap(find.text('重试这次回答'));
    await waitForFinder(
      tester,
      find.textContaining('L5 完整讲解', findRichText: true),
    );
    await settle(tester);

    expect(ai.contexts, hasLength(2));
    context = ai.contexts.last;
    expect(context.revealHistoryInReview, isTrue);
    expect(context.hideSpoilers, isFalse);
    expect(context.question!.referenceSolution, '参考：先把被积函数展开');
    expect(
      context.recentAttempts.map((item) => item.attempt.answerText),
      contains('历史作答'),
    );
    expect(find.textContaining('参考解法、历次作答和来源讨论已隐藏'), findsOneWidget);
    expect(find.text('参考解法'), findsNothing);
    expect(find.textContaining('历史作答'), findsNothing);
    expect(find.text('已用到 L5'), findsOneWidget);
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
    await waitForFinder(tester, find.text('这次没有模型批改，自评和对照参考解法照常可用。'));
    await settle(tester);
    await tapVisible(tester, find.text('做对了'));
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
    await tester.tap(find.text('要提示 L1'));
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
    await waitForFinder(tester, find.text('这次没有模型批改，自评和对照参考解法照常可用。'));
    await settle(tester);
    await tapVisible(tester, find.text('做对了'));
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

  testWidgets('复习入口没有本轮队列时不显示跳过或移出本轮', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '事项里的复习题'),
    ))!;
    await pushLearning(
      tester,
      LearningPage(questionId: questionId, reviewMode: true),
    );
    await openLearningMenu(tester);
    expect(find.text('跳过，24 小时后再出现'), findsNothing);
    expect(find.text('移出本轮'), findsNothing);
    expect(find.text('查看完整讲解'), findsOneWidget);
    expect(find.text('编辑题目'), findsOneWidget);
    expect(find.text('重做这道题'), findsNothing);
    expect(find.text('题目'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('复习提交后订正题卡显示来源讨论并可打开', (tester) async {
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
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        reviewMode: true,
        reviewQueue: [questionId],
        reviewKind: LearningRoundKind.daily,
      ),
    );
    expect(find.textContaining('来自讨论：'), findsNothing);
    expect(find.textContaining('参考解法、历次作答和来源讨论已隐藏'), findsOneWidget);

    await tester.enterText(draftField(), '复习里写下的答案');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitForFinder(tester, find.text('这次没有模型批改，自评和对照参考解法照常可用。'));
    await settle(tester);
    await waitForFinder(tester, find.textContaining('来自讨论：复习来源讨论'));
    expect(find.textContaining('来自讨论：复习来源讨论'), findsOneWidget);

    await tapVisible(tester, find.text('做对了'));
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
}
