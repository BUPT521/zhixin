import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show MaterialPageRoute;
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import 'learning_quiz_support.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  final now = DateTime.utc(2026, 12, 17, 4, 30);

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
    expect(page.fromConversationId, conversationId);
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
    expect(page.fromConversationId, conversationId);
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
    // 核对出处时尚未确认，回来后可直接提交刚才选的“做对”。
    final correction = tester.element(find.byType(LearningPage));
    await tapVisible(tester, find.textContaining('来自讨论：讨论里的题目'));
    await settle(tester);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      conversationId,
    );
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tester.element(find.byType(LearningPage)), same(correction));
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.text('回到讨论'));
    await settle(tester);
    final attempts = await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    );
    expect(attempts!.singleWhere((item) => item.submitted).isCorrect, isTrue);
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
    final ai = QuizTestAi((context, call) => const BuddyReply(text: '提示正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final (conversationId, originId) = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(
        title: '带帮助消息的来源题',
      );
      final origin = await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '带帮助消息的来源题',
      );
      return (id, origin.id);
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
    await openMessageActions(tester);
    await tester.tap(find.text('收入题库'));
    await settle(tester);
    final opened = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(opened.fromConversationId, conversationId);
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
    // 收题后讨论继续了好几屏，题目的出处仍是当时那一条。
    await tester.runAsync(() async {
      for (var i = 1; i <= 30; i++) {
        await scope!.testing.conversations.append(
          conversationId,
          role: MessageRole.user,
          content: '后来又问的第 $i 个问题。',
        );
      }
    });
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
    expect(reopened.fromConversationId, isNull);
    await waitForFinder(tester, find.textContaining('来自讨论：带帮助消息的来源题'));
    expect(find.textContaining('来自讨论：带帮助消息的来源题'), findsOneWidget);

    final practice = tester.element(find.byType(LearningPage));
    final original = find.byWidgetPredicate(
      (w) =>
          w is DiscussionMessage && w.message.id == originId && w.highlighted,
    );
    await tester.tap(find.textContaining('来自讨论：带帮助消息的来源题'));
    await waitForFinder(tester, original);
    await settle(tester);
    expect(tester.getCenter(original).dy, inInclusiveRange(60, 1200));
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tester.element(find.byType(LearningPage)), same(practice));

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
    await waitForFinder(tester, original);
    await settle(tester);
    expect(tester.getCenter(original).dy, inInclusiveRange(60, 1200));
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
    final ai = QuizTestAi((context, call) => const BuddyReply(text: '本题提示正文'));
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
}
