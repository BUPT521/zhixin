import 'dart:io';

import 'package:forui/forui.dart' as forui;
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart' show ImageSource, XFile;
import 'package:material_ui/material_ui.dart'
    show InteractiveViewer, MaterialPageRoute;
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_menu.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/learning_question_parts.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/fake_server.dart';
import '../support/app_settle.dart';
import 'workspace_support.dart';

typedef _QuizReply = BuddyReply Function(BuddyContext context, int call);

/// 按上下文与调用次序回答的模型替身。
class _QuizAi implements BuddyAi {
  _QuizAi(this.reply);

  final _QuizReply reply;
  final contexts = <BuddyContext>[];
  final sentImages = <List<LlmImage>>[];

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
    sentImages.add(images);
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

  /// 直接读题目行；用例只关心写入之后的结果，避免逐处处理可空类型。
  Future<Question> readQuestion(WidgetTester tester, String questionId) async {
    final loaded = await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    );
    return loaded!;
  }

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

  testWidgets('题目页标题固定，更多菜单只留编辑、存为笔记与删除，参考解法默认折叠', (tester) async {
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
    // 更多菜单允许单独调整掌握度。
    await openLearningMenu(tester);
    expect(menuItem('编辑题目'), findsOneWidget);
    expect(menuItem('添加掌握度'), findsOneWidget);
    expect(menuItem('存为笔记'), findsOneWidget);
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
    expect(
      find.byKey(const ValueKey('learning-verdict-correct')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  Future<void> expandAnswer(WidgetTester tester) async {
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-answer-toggle')),
    );
  }

  /// 等登录状态读回后再按明确的按钮，避免手动订正与请求模型混用。
  Future<void> reviewAnswer(
    WidgetTester tester, {
    bool withModel = false,
  }) async {
    final action = find.descendant(
      of: find.byKey(const ValueKey('learning-submit-button')),
      matching: find.text(withModel ? '请 AI 批改' : '手动订正'),
    );
    await waitForFinder(tester, action.hitTestable());
    expect(action.hitTestable(), findsOneWidget);
    await tester.tap(action);
  }

  testWidgets('展开作答后照片在文字框之前，长短内容均能自动保存与重开', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '选择结果并说明理由'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    expect(find.text('添加作答'), findsOneWidget);
    expect(find.text('我的草稿'), findsNothing);
    expect(find.byKey(const ValueKey('learning-notes-toggle')), findsNothing);
    expect(draftText(), findsNothing);
    await expandAnswer(tester);
    expect(find.text('收起作答'), findsOneWidget);
    expect(find.text('写下答案或解题过程'), findsOneWidget);
    final photos = find.byKey(const ValueKey('learning-draft-photos'));
    for (final label in ['拍照', '相册']) {
      expect(
        find.descendant(of: photos, matching: find.text(label)).hitTestable(),
        findsOneWidget,
      );
    }
    final answer = find.byKey(const ValueKey('learning-answer-draft'));
    expect(
      tester.getBottomRight(photos).dy,
      lessThan(tester.getTopLeft(answer).dy),
    );
    final shortHeight = tester.getSize(answer).height;
    await tester.enterText(draftField(), 'B');
    await tester.pump();
    expect(find.text('保存中…'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(find.text('已自动保存'), findsOneWidget);
    final draft = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(draft.answerText, 'B');
    expect(draft.submitted, isFalse);
    final long = List.generate(15, (n) => '第 $n 步，代入验证').join('\n');
    await tester.enterText(draftField(), long);
    await tester.pump();
    expect(tester.getSize(answer).height, greaterThan(shortHeight));
    expect(find.byKey(const ValueKey('learning-solution-draft')), findsNothing);
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    await pushLearning(tester, LearningPage(questionId: questionId));
    expect(tester.widget<EditableText>(draftText()).controller.text, long);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-answer-toggle')),
    );
    expect(draftText(), findsNothing);
    await expandAnswer(tester);
    expect(tester.widget<EditableText>(draftText()).controller.text, long);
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

    await expandAnswer(tester);
    await tester.enterText(draftField(), '还在这里的草稿');
    await tester.pump();
    await tester.tap(find.text('要提示'));
    await settle(tester);

    // 截断的提示不算交付，失败说明与重试入口在页面上，输入保持不变。
    expect(find.textContaining('回答被截断'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('要提示'), findsOneWidget);
    expect(find.textContaining('只给半句提示'), findsWidgets);
    expect(tester.widget<EditableText>(draftText()).controller.text, '还在这里的草稿');
    var attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isFalse);

    await tester.tap(find.text('重试'));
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
    expect(find.text('重试'), findsNothing);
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

  testWidgets('已配置模型也可以空白直判，撤销恢复原复习日期并可重新判错', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = _QuizAi((context, call) => const BuddyReply(text: '不应请求批改'));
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
    final ai = _QuizAi((context, call) => const BuddyReply(text: '不应请求批改'));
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
    await tester.tap(find.byKey(const ValueKey('learning-draft-gallery')));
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
    final ai = _QuizAi((context, call) {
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

    await expandAnswer(tester);
    await tester.enterText(draftField(), '写到这里');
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

  testWidgets('模型判对也不预选，可自行选择、取消或改判为做错，保留先前的掌握度', (tester) async {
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
    expect(find.textContaining('上次作答：有误'), findsOneWidget);
    expect(find.text('历次作答'), findsOneWidget);
    expect(find.textContaining('历史作答'), findsNothing);
    await tapVisible(tester, find.text('历次作答'));
    expect(find.text('历史作答'), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-confirm-button')), findsNothing);
    expect(ai.contexts, isEmpty);
    final reopened = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(reopened.attempts, hasLength(1));
    expect(reopened.openAttempt, isNull);
    expect(reopened.question.mastery, QuestionMastery.unrated);
    await tapVisible(tester, find.text('历次作答'));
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
    await expandAnswer(tester);
    await tester.enterText(draftField(), '从讨论里写下的答案');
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
    await tester.ensureVisible(find.text('收入题库'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('收入题库'));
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

    await expandAnswer(tester);
    await tester.enterText(draftField(), '学习库重开后的答案');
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

    await expandAnswer(tester);
    await tester.enterText(draftField(), '复习里写下的答案');
    await tester.pump();
    await reviewAnswer(tester);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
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
    expect(find.textContaining('未找到这道题'), findsNothing);
    expect(find.text('撤销'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(await deletedAt(), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重试批改仍无结论时保留自评，确认后收起重试入口且可撤销', (tester) async {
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

  /// 提示条上的“撤销”：提示条只留几秒，用例要赶在它收起之前点掉。
  Future<void> tapToastUndo(WidgetTester tester) async {
    final toast = find.byType(forui.FToast);
    final undo = find.descendant(of: toast, matching: find.text('撤销'));
    // 提示条从屏幕下方入场，等按钮本身能响应点击后再撤销。
    await waitForFinder(tester, undo.hitTestable());
    expect(undo.hitTestable(), findsOneWidget);
    await tester.tap(undo.hitTestable());
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('纸上作答拍照后可预览，旋转屏幕后只提交照片也能手动订正', (tester) async {
    await openApp(tester);
    final photo = File('${directory.path}/paper.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 24, height: 32)));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '将证明过程写在纸上'),
    ))!;
    final sources = <ImageSource>[];
    await pushLearning(
      tester,
      LearningPage(
        questionId: id,
        answerImagePicker: (_, source) async {
          sources.add(source);
          return XFile(photo.path);
        },
      ),
    );
    await expandAnswer(tester);
    await tester.tap(find.byKey(const ValueKey('learning-draft-camera')));
    final draftImage = find.byKey(const ValueKey('learning-draft-image-0'));
    await waitForFinder(tester, draftImage);
    await settle(tester);
    expect(sources, [ImageSource.camera]);
    expect(
      tester.getBottomRight(draftImage).dy,
      lessThan(tester.getTopLeft(draftField()).dy),
    );
    await tester.tap(draftImage);
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsNothing);
    tester.view.physicalSize = const Size(844, 390);
    await settle(tester);
    expect(draftImage, findsOneWidget);
    tester.view.physicalSize = const Size(390, 844);
    await settle(tester);
    expect(draftImage, findsOneWidget);
    expect(tester.widget<EditableText>(draftText()).controller.text, isEmpty);
    await reviewAnswer(tester);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    expect(
      find.byKey(const ValueKey('learning-answer-image-0')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('learning-answer-line-1')), findsNothing);
    final confirm = find.byKey(const ValueKey('learning-confirm-button'));
    expect(
      find.descendant(of: confirm, matching: find.text('按未判定记录')),
      findsOneWidget,
    );
    await tapVisible(tester, find.text('做对了'));
    expect(
      find.descendant(of: confirm, matching: find.text('按正确记录')),
      findsOneWidget,
    );
    await tester.tap(confirm);
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    final saved = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(saved.answerText, isEmpty);
    expect(saved.imageHashes, hasLength(1));
    expect(saved.isCorrect, isTrue);
    expect(saved.submitted, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('草稿拍照加入作答图片，缩略图随草稿保存、可移除，提交后写进作答', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final first = File('${directory.path}/answer-1.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
    final second = File('${directory.path}/answer-2.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 9, height: 9)));
    var picks = 0;
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '拍照写答案'),
    ))!;
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        answerImagePicker: (context, source) async {
          final file = picks++ == 0 ? first : second;
          return XFile(file.path);
        },
      ),
    );

    await expandAnswer(tester);
    expect(find.text('拍照'), findsOneWidget);
    expect(find.text('相册'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-draft-camera')));
    await waitForFinder(tester, find.text('已自动保存'));
    await settle(tester);

    var attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.imageHashes, hasLength(1), reason: '图片随草稿一起保存');
    expect(
      find.byKey(const ValueKey('learning-draft-image-0')),
      findsOneWidget,
    );
    expect(find.text('已自动保存'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('learning-draft-gallery')));
    final secondImage = find.byKey(const ValueKey('learning-draft-image-1'));
    await waitForFinder(tester, secondImage);
    await waitForFinder(tester, find.text('已自动保存'));
    await settle(tester);
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.imageHashes, hasLength(2));
    expect(secondImage, findsOneWidget);

    // 草稿里可以单独移除一张，剩余图片随草稿保存。
    await tester.tap(
      find.byKey(const ValueKey('learning-draft-image-remove-0')),
    );
    await settle(tester);
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.imageHashes, hasLength(1));
    expect(find.byKey(const ValueKey('learning-draft-image-1')), findsNothing);

    // 提交时把图片写进作答；撤销回到提交前，草稿里的图片还在。
    await tester.enterText(draftField(), '画在纸上再拍下来');
    await tester.pump();
    await reviewAnswer(tester);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);

    final submitted = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attempt.id),
    ))!;
    expect(submitted.submitted, isTrue);
    expect(submitted.imageHashes, attempt.imageHashes);

    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    final undone = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attempt.id),
    ))!;
    expect(undone.submitted, isFalse);
    expect(undone.imageHashes, attempt.imageHashes, reason: '撤销只回退提交，草稿图片保留');
    expect(tester.takeException(), isNull);
  });

  testWidgets('历次作答显示作答图片缩略图，点按打开预览', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final photo = File('${directory.path}/history.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(stem: '上一次作答也有图');
      final hashes = await learning.storeAnswerImages([photo.path]);
      final attempt = await learning.openAttempt(id);
      await learning.submit(
        attemptId: attempt.id,
        answerText: '上一次的答案',
        approach: '上一次先做变量替换',
        imageHashes: hashes,
        isCorrect: false,
      );
      await learning.openAttempt(id);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await expandAnswer(tester);
    await tester.enterText(draftField(), '这一次的答案');
    await tester.pump();
    await reviewAnswer(tester);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);

    await tapVisible(tester, find.text('历次作答'));
    expect(
      find.textContaining('上一次先做变量替换', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('思路'), findsNothing);
    final thumbnail = find.byKey(const ValueKey('learning-answer-image-0'));
    expect(thumbnail, findsOneWidget);
    await tester.tap(thumbnail);
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提示与批改完整发送两张题图和四张作答图', (tester) async {
    final ai = _QuizAi((context, call) {
      if (context.mode == BuddyMode.grade) {
        return BuddyReply(
          text: '看到了题图和作答图片。',
          gradeResult: GradeAttemptDraft(
            attemptId: context.attempt!.id,
            modelResult: AttemptModelResult.correct,
          ),
        );
      }
      return const BuddyReply(text: '提示正文');
    });
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      String photo(int size) {
        final file = File('${directory.path}/image-$size.jpg')
          ..writeAsBytesSync(
            img.encodeJpg(img.Image(width: size, height: size)),
          );
        return file.path;
      }

      final id = await learning.capture(
        stem: '带图作答的题',
        imagePaths: [photo(8), photo(9)],
      );
      final attempt = await learning.openAttempt(id);
      final hashes = await learning.storeAnswerImages([
        photo(10),
        photo(11),
        photo(12),
        photo(13),
      ]);
      await learning.saveDraft(
        attemptId: attempt.id,
        draftText: '这一步写在纸上',
        imageHashes: hashes,
      );
      return id;
    }))!;

    await pushLearning(tester, LearningPage(questionId: questionId));
    expect(ai.contexts, isEmpty);
    await tester.tap(find.byKey(const ValueKey('learning-hint-button')));
    await waitForFinder(
      tester,
      find.textContaining('提示正文', findRichText: true),
    );
    await settle(tester);
    expect(ai.contexts.map((c) => c.mode), [BuddyMode.hint]);
    await reviewAnswer(tester, withModel: true);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    expect(ai.contexts.map((c) => c.mode), [BuddyMode.hint, BuddyMode.grade]);
    final attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.usedHint, isTrue);
    expect(attempt.modelResult, AttemptModelResult.correct);
    expect(attempt.submitted, isFalse);
    expect(ai.sentImages, hasLength(2));
    expect(ai.sentImages[0], hasLength(6), reason: '题图与作答图片一起发送');
    expect(ai.sentImages[1], hasLength(6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('题卡“+ 标签”多选写入并撤销，单个标签可移除', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '给题目标签'),
    ))!;
    final (firstTag, secondTag) = (await tester.runAsync(() async {
      final first = await scope!.study.plan.createTag(title: '概率');
      final second = await scope!.study.plan.createTag(title: '条件概率');
      return (first.id, second.id);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.byKey(const ValueKey('learning-add-tag')));
    await waitForFinder(
      tester,
      find.byKey(ValueKey('tag-picker-option-$firstTag')),
    );
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-option-$firstTag')));
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('tag-picker-option-$secondTag')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await waitForFinder(tester, find.text('已更新题目标签'));

    expect(find.text('已更新题目标签'), findsOneWidget);
    var question = await readQuestion(tester, questionId);
    expect(question.tagNames, containsAll(['概率', '条件概率']));

    // 撤销整组写入：标签回到修改前。
    await tapToastUndo(tester);
    await settle(tester);
    expect(find.text('未加标签'), findsNothing);
    question = await readQuestion(tester, questionId);
    expect(question.tagNames, isEmpty);

    // 再加一个标签，然后从题卡上单独移除，撤销后回来。
    await tester.tap(find.byKey(const ValueKey('learning-add-tag')));
    await waitForFinder(
      tester,
      find.byKey(ValueKey('tag-picker-option-$firstTag')),
    );
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-option-$firstTag')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    final removeChip = find.descendant(
      of: find.byKey(const ValueKey('learning-question-card')),
      matching: find.byIcon(FLucideIcons.x),
    );
    await waitForFinder(tester, removeChip.hitTestable());
    expect(removeChip.hitTestable(), findsOneWidget);
    question = await readQuestion(tester, questionId);
    expect(question.tagNames, ['概率']);
    await tester.tap(removeChip);
    await waitForFinder(tester, find.text('已移除标签「概率」'));
    question = await readQuestion(tester, questionId);
    expect(question.tagNames, isEmpty);
    expect(find.text('已移除标签「概率」'), findsOneWidget);
    await tapToastUndo(tester);
    await waitForFinder(tester, removeChip);
    expect(removeChip, findsOneWidget);
    question = await readQuestion(tester, questionId);
    expect(question.tagNames, ['概率']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('独立调整掌握度后退出自动复习，不生成作答', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final id = (await tester.runAsync(
      () => scope!.testing.questions.create(
        stem: '单独调整掌握度',
        nextReviewAt: DateTime(2026),
      ),
    ))!;
    await pushLearning(tester, LearningPage(questionId: id));
    await openLearningMenu(tester);
    await tester.tap(menuItem('添加掌握度'));
    await settleFrames(tester, scope, rounds: 8);
    expect(find.text('清除掌握度'), findsNothing);
    expect(find.text('未评价'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-mastered')),
    );
    await settleFrames(tester, scope, rounds: 8);
    final view = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(id),
    ))!;
    expect(view.question.mastery, QuestionMastery.mastered);
    expect(view.question.nextReviewAt, isNull);
    expect(view.hasSubmittedAttempt, isFalse);
    await openLearningMenu(tester);
    await tester.tap(menuItem('调整掌握度'));
    await settleFrames(tester, scope, rounds: 8);
    await tapVisible(tester, find.text('清除掌握度'));
    await settleFrames(tester, scope, rounds: 8);
    expect((await readQuestion(tester, id)).mastery, QuestionMastery.unrated);
    expect((await readQuestion(tester, id)).nextReviewAt, isNull);
    expect(find.byType(ZhixinMasteryTicks), findsNothing);
  });

  testWidgets('更多菜单的“存为笔记”写入来源指向题目的笔记并可撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final questionPhoto = File('${directory.path}/stem.jpg')
        ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
      final answerPhoto = File('${directory.path}/draft.jpg')
        ..writeAsBytesSync(img.encodeJpg(img.Image(width: 10, height: 10)));
      final id = await learning.capture(
        stem: '把这道题存成笔记',
        imagePaths: [questionPhoto.path],
      );
      final attempt = await learning.openAttempt(id);
      await learning.saveDraft(
        attemptId: attempt.id,
        draftText: '尚未提交的解答',
        approach: '先画图',
        imageHashes: await learning.storeAnswerImages([answerPhoto.path]),
      );
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await openLearningMenu(tester);
    await tester.tap(menuItem('存为笔记'));
    await settleFrames(tester, scope, rounds: 8);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('已存为笔记'), findsOneWidget);

    final stored = (await tester.runAsync(() async {
      final materials = await scope!.testing.materials.list();
      final note = materials.singleWhere(
        (item) => item.sourceKind == MaterialSourceKind.manual,
      );
      final page = await scope!.testing.materials.page(note.id, 1);
      return (note: note, page: page);
    }))!;
    expect(stored.note.title, '把这道题存成笔记');
    expect(stored.page!.content, contains('题干'));
    expect(stored.page!.content, contains('尚未提交的解答'));
    expect(stored.page!.content, contains('先画图'));
    expect(stored.page!.imageHashes, hasLength(2));
    final origins = await tester.runAsync(
      () => selectRows(
        scope!.testing.db,
        'link',
        where:
            "kind = 'origin' AND source_table = 'material' AND source_id = ? "
            'AND deleted_at IS NULL',
        whereArgs: [stored.note.id],
      ),
    );
    expect(origins, hasLength(1));
    expect(origins!.single['target_table'], 'question');
    expect(origins.single['target_id'], questionId);

    await tapToastUndo(tester);
    final after = await tester.runAsync(
      () => scope!.testing.materials.byId(stored.note.id),
    );
    expect(after, isNull, reason: '撤销之后笔记进入回收站');
    final recycleRows = await tester.runAsync(
      () => selectRows(
        scope!.testing.db,
        'material',
        where: 'id = ?',
        whereArgs: [stored.note.id],
      ),
    );
    expect(recycleRows!.single['deleted_at'], isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('批改建议标签生成提案，采用可撤销、忽略后不再提示', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = _QuizAi((context, call) {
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

  testWidgets('编辑题干后立即返回，题目页卸载后仍能撤销修改', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '修改前的题干'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: id));
    final page = tester.element(find.byType(LearningPage));
    await openLearningMenu(tester);
    await tester.tap(find.text('编辑题目'));
    final field = find.descendant(
      of: find.byKey(const ValueKey('question-edit-stem')),
      matching: find.byType(EditableText),
    );
    await waitForFinder(tester, field);
    await tester.pumpAndSettle();
    await tester.enterText(field, '修改后的题干');
    await tester.tap(find.text('保存'));
    await waitForFinder(tester, find.text('题目已更新'));
    await tester.pumpAndSettle();
    expect((await readQuestion(tester, id)).stem, '修改后的题干');

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settleFrames(tester, scope, rounds: 8);
    expect(page.mounted, isFalse);
    await tapToastUndo(tester);
    expect((await readQuestion(tester, id)).stem, '修改前的题干');
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑题目写前后像回执并可撤销，题目标签不受影响', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(
        stem: '修改前的题干',
        referenceSolution: '修改前的解法',
      );
      final tag = await scope!.study.plan.createTag(title: '几何');
      await learning.setQuestionTagList(id, [Tag(id: tag.id, title: '几何')]);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await openLearningMenu(tester);
    await tester.tap(find.text('编辑题目'));
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('question-edit-solution')),
    );
    await settle(tester);
    final stemField = find.descendant(
      of: find.byKey(const ValueKey('question-edit-stem')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(stemField, '修改后的题干');
    await tester.tap(find.text('保存'));
    await waitForFinder(tester, find.text('题目已更新'));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));

    var question = await readQuestion(tester, questionId);
    expect(question.stem, '修改后的题干');
    expect(question.tagNames, ['几何'], reason: '编辑题干不顺带清空标签');

    // 撤销：题干回到修改前，标签仍在。
    await tapToastUndo(tester);
    question = await readQuestion(tester, questionId);
    expect(question.stem, '修改前的题干');
    expect(question.referenceSolution, '修改前的解法');
    expect(question.tagNames, ['几何']);
    expect(tester.takeException(), isNull);
  });
}
