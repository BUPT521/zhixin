import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/ui/features/discussion_cards.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/memory_dialog.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 讨论里卡片上的确认与撤回：题目提案追加到已有题目、记忆卡“不记”，以及
/// 收入题库之后按回执把这道题撤掉。
void main() {
  registerWorkspaceTests();

  Future<void> openConversation(WidgetTester tester, String id) async {
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(conversationId: id),
          ),
        );
    await settle(tester);
  }

  /// 一条助手消息里带题目提案：卡片从这条消息的载荷读出来。
  Future<({String conversationId, String messageId})> seedProposal(
    WidgetTester tester, {
    String stem = '求极限',
  }) async {
    return (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(title: '整理题目');
      final message = await scope!.testing.conversations.append(
        id,
        role: MessageRole.assistant,
        content: '识别出一道题。',
        payload: ChatMessagePayload(
          questionProposals: [ChatQuestionProposal(id: 'q1', stem: stem)],
        ),
      );
      return (conversationId: id, messageId: message.id);
    }))!;
  }

  testWidgets('取消第二题后改题干、移除题图，仍只收入第一题的最新内容', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    const imageHash =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final seeded = await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(title: '整理题目');
      final message = await scope!.testing.conversations.append(
        id,
        role: MessageRole.assistant,
        content: '这张照片里有两道题。',
        payload: const ChatMessagePayload(
          questionProposals: [
            ChatQuestionProposal(
              id: 'q1',
              stem: '求导',
              imageHashes: [imageHash],
            ),
            ChatQuestionProposal(
              id: 'q2',
              stem: '求极限',
              imageHashes: [imageHash],
            ),
          ],
        ),
      );
      return (id, message.id);
    });
    final (conversationId, messageId) = seeded!;
    await openConversation(tester, conversationId);
    await tester.tap(find.text('求极限'));
    await tester.pump();
    expect(find.text('已选 1 道'), findsOneWidget);

    await tester.tap(proposalQuestionMenu().first);
    await settle(tester);
    await tester.tap(find.text('改题干').last);
    await waitFor(tester, find.text('修改题干'));
    await settle(tester);
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('proposal-stem-field')),
        matching: find.byType(EditableText),
      ),
      '求一阶导数',
    );
    await tester.tap(find.text('保存'));
    await waitFor(tester, find.text('求一阶导数'));
    await settle(tester);
    expect(find.text('已选 1 道'), findsOneWidget);

    // 先改选中的题，再改未选中的题，两次都保留原勾选。
    final remove = find.bySemanticsLabel('移除题图');
    expect(remove, findsNWidgets(2));
    for (final remaining in [1, 0]) {
      await tester.tap(remove.first);
      await settle(tester);
      expect(remove, findsNWidgets(remaining));
      expect(find.text('已选 1 道'), findsOneWidget);
    }

    await tester.tap(find.text('收进题库'));
    await waitFor(tester, find.text('已收入 1 道，余 1 道待确认'));
    await settle(tester);
    final questions = await tester.runAsync(
      () => scope!.testing.questions.ofConversation(conversationId),
    );
    expect(questions, hasLength(1));
    expect(questions!.single.stem, '求一阶导数');
    expect(questions.single.imageHashes, isEmpty);
    final stored = await tester.runAsync(
      () => scope!.testing.conversations.messageById(messageId),
    );
    final proposals = stored!.payload!.questionProposals;
    expect(proposals.first.acceptedQuestionId, questions.single.id);
    expect(proposals.last.acceptedQuestionId, isNull);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('改题干时另一处也改了同一题，保留输入并核对最新题干后才能保存', (tester) async {
    await openApp(tester, size: const Size(390, 1100));
    final seeded = await seedProposal(tester, stem: '求导数');
    await openConversation(tester, seeded.conversationId);
    await tester.tap(proposalQuestionMenu().first);
    await settle(tester);
    await tester.tap(find.text('改题干').last);
    await waitFor(tester, find.text('修改题干'));
    await settle(tester);
    final field = find.descendant(
      of: find.byKey(const ValueKey('proposal-stem-field')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '求一阶导数');
    await tester.runAsync(
      () => scope!.testing.conversations.updatePayload(
        seeded.messageId,
        (payload) =>
            payload.renameQuestionProposalStem('q1', '求二阶导数', title: '函数求导')!,
      ),
    );
    await tester.tap(find.text('保存'));
    await settle(tester);
    Future<ChatQuestionProposal> stored() async => (await tester.runAsync(
      () => scope!.testing.conversations.messageById(seeded.messageId),
    ))!.payload!.questionProposals.single;
    expect((await stored()).stem, '求二阶导数');
    expect(tester.widget<EditableText>(field).controller.text, '求一阶导数');
    expect(find.textContaining('求二阶导数'), findsWidgets);
    await tester.enterText(field, '求一阶和二阶导数');
    await tester.tap(find.text('确认修改'));
    await settle(tester);
    final saved = await stored();
    expect(saved.stem, '求一阶和二阶导数');
    expect(saved.title, '函数求导');
    expect(saved.acceptedQuestionId, isNull);
    expect(find.text('修改题干'), findsNothing);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提案行菜单把这道题追加到已有题目，只新增作答不建新题', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final seeded = await tester.runAsync(() async {
      final questionId = await scope!.chat.learning.capture(stem: '求极限');
      final conversationId = await scope!.chat.discussion.createConversation(
        title: '整理题目',
      );
      final message = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '识别出一道题。',
        payload: const ChatMessagePayload(
          questionProposals: [ChatQuestionProposal(id: 'q1', stem: '求极限')],
        ),
      );
      return (questionId, conversationId, message.id);
    });
    final (questionId, conversationId, messageId) = seeded!;
    await openConversation(tester, conversationId);
    expect(find.byType(QuestionProposalCard), findsOneWidget);

    await tester.tap(proposalQuestionMenu().first);
    await settle(tester);
    await tester.tap(find.text('追加到已有题目').last);
    await settle(tester);
    // 追加先选原题：选择器标题写明这一列是已有题目。
    expect(find.text('追加到哪道题'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('question-picker-$questionId')));
    await waitFor(tester, find.text('已追加到原题'));
    await settle(tester);

    // 提案记到原题名下，页面上的提案卡换成这道题的题目卡，题库里没有多出题目。
    final stored = await tester.runAsync(
      () => scope!.testing.conversations.messageById(messageId),
    );
    expect(
      stored!.payload!.questionProposals.single.acceptedQuestionId,
      questionId,
    );
    expect(find.byType(QuestionProposalCard), findsNothing);
    // 追加在原题名下记一条改动回执，可以按它撤回这次追加。
    expect(find.byType(ReceiptStrip), findsOneWidget);
    final questions = await tester.runAsync(
      () => scope!.testing.questions.ofConversation(conversationId),
    );
    expect(questions, isEmpty, reason: '追加只新增作答，不再建一道新题');
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('先修改记忆建议可取消，确认后只保存核对过的正文、置顶和期限', (tester) async {
    await openApp(
      tester,
      size: const Size(390, 1200),
      clock: () => DateTime(2026, 12, 27),
    );
    final message = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(title: '推导练习');
      return scope!.testing.conversations.append(
        id,
        role: MessageRole.assistant,
        content: '可以按你的需要调整。',
        payload: const ChatMessagePayload(
          memoryItems: [
            MemoryDraft(id: 'm0', content: '只想要提示', isPinned: true),
          ],
        ),
      );
    }))!;
    await openConversation(tester, message.conversationId);
    await tester.tap(find.text('先修改'));
    await settle(tester);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(
      await tester.runAsync(() => scope!.testing.memories.list()),
      isEmpty,
    );
    expect(find.text('只想要提示'), findsOneWidget);
    await tester.tap(find.text('先修改'));
    await settle(tester);
    final field = find.descendant(
      of: find.byType(MemoryDialog),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '本周做推导练习时，先给一点提示');
    await tester.tap(find.text('置顶为常驻记忆'));
    await tester.tap(find.text('长期有效'));
    await settle(tester);
    await tester.tap(find.text('确定'));
    await settle(tester);
    await tester.tap(find.text('保存并记下'));
    await waitFor(tester, find.byType(ReceiptStrip));
    await settle(tester);
    final saved = (await tester.runAsync(() => scope!.testing.memories.list()))!
        .single;
    expect(saved.content, '本周做推导练习时，先给一点提示');
    expect(saved.isPinned, isFalse);
    expect(saved.validUntil!.toLocal(), DateTime(2026, 12, 28));
    expect(saved.link!.messageId, message.id);
    final card = (await tester.runAsync(
      () => scope!.testing.conversations.messageById(message.id),
    ))!.payload!.memoryItems.single;
    expect(card.status, MemoryCardStatus.accepted);
    expect(card.content, saved.content);
    expect(card.isPinned, saved.isPinned);
    expect(card.validUntil, saved.validUntil);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑建议时过期，清除期限也不能确认，仍可取消和拒绝', (tester) async {
    var now = DateTime(2026, 12, 27, 23, 59);
    await openApp(tester, size: const Size(390, 1200), clock: () => now);
    final conversationId = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(title: '复习');
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.assistant,
        content: '请核对本次记忆。',
        payload: ChatMessagePayload(
          memoryItems: [
            MemoryDraft(
              id: 'm0',
              content: '今晚复习极限',
              validUntil: DateTime(2026, 12, 28),
            ),
          ],
        ),
      );
      return id;
    }))!;
    await openConversation(tester, conversationId);
    await tester.tap(find.text('先修改'));
    await settle(tester);
    now = DateTime(2026, 12, 28);
    await tester.tap(find.text('改回长期'));
    await settle(tester);
    expect(find.textContaining('建议或原记忆已经过期'), findsOneWidget);
    final button = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '保存并记下'),
    );
    expect(button.onPress, isNull);
    await tester.tap(find.text('取消'));
    await settle(tester);
    await tester.tap(find.text('不记'));
    await settle(tester);
    expect(find.text('今晚复习极限'), findsNothing);
    expect(
      await tester.runAsync(() => scope!.testing.memories.list()),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('记忆卡点「不记」收起卡片，消息里记为忽略且不写入记忆', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    final conversationId = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(title: '整理记忆');
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.assistant,
        content: '这段对话里有一条可以记下的事。',
        payload: const ChatMessagePayload(
          memoryItems: [
            MemoryDraft(
              id: 'memory-1',
              content: '讲解概率时先用具体例子。',
              source: MemorySource.inferred,
            ),
          ],
        ),
      );
      return id;
    }))!;
    await openConversation(tester, conversationId);
    expect(find.byKey(const ValueKey('memory-compact-strip')), findsOneWidget);
    expect(find.text('讲解概率时先用具体例子。'), findsOneWidget);

    await tester.tap(find.text('不记'));
    await waitForGone(tester, find.text('讲解概率时先用具体例子。'));
    await settle(tester);

    final messages = await tester.runAsync(
      () => scope!.testing.conversations.messages(conversationId),
    );
    expect(
      messages!.last.payload!.memoryItems.single.status,
      MemoryCardStatus.dismissed,
    );
    final rows = await tester.runAsync(() => scope!.testing.memories.list());
    expect(rows, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('收入题库之后按回执撤销，题目撤掉、提案回到待确认', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final seeded = await seedProposal(tester, stem: '求导数');
    final conversationId = seeded.conversationId;
    await openConversation(tester, conversationId);
    expect(find.byType(QuestionProposalCard), findsOneWidget);

    await tester.ensureVisible(find.text('收进题库'));
    await tester.tap(find.text('收进题库'));
    await waitFor(tester, find.byType(ReceiptStrip));
    await settle(tester);
    expect(find.byType(QuestionCard), findsOneWidget);
    var questions = await tester.runAsync(
      () => scope!.testing.questions.ofConversation(conversationId),
    );
    expect(questions, hasLength(1));

    // 回执上的撤销走提交服务撤回写入，订阅随后把提案放回等待确认。
    await tester.tap(
      find.descendant(of: find.byType(ReceiptStrip), matching: find.text('撤销')),
    );
    await waitFor(tester, find.byType(QuestionProposalCard));
    await settle(tester);

    questions = await tester.runAsync(
      () => scope!.testing.questions.ofConversation(conversationId),
    );
    expect(questions, isEmpty);
    expect(find.byType(QuestionCard), findsNothing);
    expect(find.byType(ReceiptStrip), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
