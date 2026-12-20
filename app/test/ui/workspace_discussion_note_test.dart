import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';
import 'package:zhixin/ui/features/discussion_cards.dart';
import 'package:zhixin/ui/features/discussion_page.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  Future<void> openConversation(
    WidgetTester tester,
    String conversationId,
  ) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: conversationId),
      ),
    );
    await settle(tester);
  }

  /// 点“转存为笔记”之后等写入与提示都到达。
  Future<void> tapSaveNote(WidgetTester tester, String label) async {
    final action = find.text(label);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('助手回答转存为笔记写入材料第 1 页，提示可去材料查看并支持撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String conversationId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '条件概率',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content:
            '### 先缩小范围\n\n'
            '已知 B 发生时，只在 B 的范围内看 A。'
            '分子计算两件事同时发生的概率，分母将 B 的概率重新归一化。',
        payload: const ChatMessagePayload(
          fromModel: true,
          citations: [
            Citation(
              materialId: 'mat-1',
              materialTitle: '概率论讲义',
              pageNo: 7,
              quote: '条件概率是已知一个事件发生时，另一个事件发生的概率。',
              verified: true,
            ),
          ],
        ),
      );
    });
    await openConversation(tester, conversationId);

    await tapSaveNote(tester, '转存为笔记');
    expect(find.textContaining('已转存为笔记'), findsOneWidget);
    expect(find.textContaining('学习库'), findsOneWidget);

    // 材料与第 1 页正文落库：manual 材料、标题取正文首行、正文附来源标注。
    final stored = await tester.runAsync(() async {
      final materials = await scope!.testing.materials.list();
      final material = materials.singleWhere(
        (item) => item.sourceKind == MaterialSourceKind.manual,
      );
      final page = await scope!.testing.materials.page(material.id, 1);
      return (material: material, page: page);
    });
    expect(stored!.material.title, '先缩小范围');
    expect(stored.material.totalPages, 1);
    expect(stored.page, isNotNull);
    expect(stored.page!.content, contains('已知 B 发生时'));
    expect(stored.page!.content, contains('来源：'));
    expect(stored.page!.content, contains('讨论《条件概率》'));
    expect(stored.page!.content, contains('《概率论讲义》第 7 页'));

    // 消息载荷记下这份笔记，重开讨论仍认得出已转存。
    final history = await tester.runAsync(
      () => scope!.chat.discussion.history(conversationId),
    );
    expect(history!.single.payload?.noteMaterialId, stored.material.id);
    expect(history.single.payload?.noteReceiptId, isNotNull);

    // 提示条上的撤销走回执：材料软删除，列表里不再可见。
    final undo = find.descendant(
      of: find.byType(forui.FToast),
      matching: find.text('撤销'),
    );
    expect(undo, findsOneWidget);
    await tester.tap(undo);
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    final after = await tester.runAsync(
      () => scope!.testing.materials.byId(stored.material.id),
    );
    expect(after, isNull);
    // 撤销之后状态回到未转存，可以再存一次。
    expect(find.text('转存为笔记'), findsOneWidget);
    // 撤销等同一次删除：笔记进回收站，材料页清单完整，可以再恢复。
    final restored = await tester.runAsync(() async {
      final entries = await scope!.data.trash.entries();
      final entry = entries.singleWhere(
        (item) => item.id == stored.material.id,
      );
      await scope!.data.trash.restore(entry);
      return scope!.testing.materials.byId(stored.material.id);
    });
    expect(restored, isNotNull);
    expect(find.textContaining('已转存为笔记'), findsNothing);
    // 恢复之后这份笔记仍在：再次转存返回“已经转存”，不会存出第二份。
    final again = await tester.runAsync(
      () => scope!.chat.discussion.saveAsNote(
        conversationId: conversationId,
        messageId: history.single.id,
      ),
    );
    expect(again!.created, isFalse);
    expect(again.materialId, stored.material.id);
    final materials = await tester.runAsync(
      () => scope!.testing.materials.list(),
    );
    expect(materials, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一消息重复转存只保留一份笔记并提示已经转存', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String conversationId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '整理笔记',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '整理一页条件概率的笔记。',
      );
    });
    await openConversation(tester, conversationId);

    await tapSaveNote(tester, '转存为笔记');
    // 已经不存在的提示条不点第二次：按钮改成“已转存”，再点给明确说明。
    await clearToasts(tester);
    expect(find.text('转存为笔记'), findsNothing);
    await tapSaveNote(tester, '已转存');

    expect(find.text('这条消息已经转存为笔记'), findsOneWidget);
    final materials = await tester.runAsync(
      () => scope!.testing.materials.list(),
    );
    expect(materials, hasLength(1));
    expect(materials!.single.sourceKind, MaterialSourceKind.manual);
    expect(tester.takeException(), isNull);
  });

  testWidgets('用户消息也能转存为笔记，标题取正文首行', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String conversationId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '自己的思路',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '我的第一条想法\n第二行补充说明。',
      );
    });
    await openConversation(tester, conversationId);

    await tapSaveNote(tester, '转存为笔记');
    final stored = await tester.runAsync(() async {
      final materials = await scope!.testing.materials.list();
      final material = materials.single;
      final page = await scope!.testing.materials.page(material.id, 1);
      return (material: material, page: page);
    });
    expect(stored!.material.sourceKind, MaterialSourceKind.manual);
    expect(stored.material.title, '我的第一条想法');
    expect(stored.page!.content, contains('第二行补充说明。'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('求助线程只显示本题并给出来源讨论入口，旧消息的题目标识不再挂题卡', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String originId;
    late String questionId;
    late String otherQuestionId;
    late String helpId;
    await tester.runAsync(() async {
      originId = await scope!.chat.discussion.createConversation(title: '概率讨论');
      await scope!.testing.conversations.append(
        originId,
        role: MessageRole.user,
        content: '条件概率怎么算',
      );
      questionId = await scope!.testing.questions.create(
        stem: '条件概率怎么算',
        originLink: ZhixinLink.conversation(originId),
      );
      otherQuestionId = await scope!.testing.questions.create(stem: '无关的题目：求导');
      final attempt = await scope!.testing.attempts.ensureOpen(questionId);
      helpId = await scope!.testing.conversations.create(
        title: '条件概率怎么算',
        attemptId: attempt.id,
      );
      await scope!.testing.conversations.append(
        helpId,
        role: MessageRole.assistant,
        content: '先看条件概率的定义。',
        helpKind: MessageHelpKind.hint,
        attemptId: attempt.id,
      );
      // 旧版本的求助消息里带着别的题目编号：不再据此挂题卡。
      await scope!.testing.conversations.append(
        helpId,
        role: MessageRole.assistant,
        content: '顺带一提。',
        questionId: otherQuestionId,
      );
    });
    await openConversation(tester, helpId);

    // 求助线程只挂本题一张题卡；来源讨论入口在上下文胶囊里。
    final cards = find.byType(QuestionCard);
    expect(cards, findsOneWidget);
    expect(
      find.descendant(of: cards, matching: find.textContaining('条件概率怎么算')),
      findsOneWidget,
    );
    expect(find.text('无关的题目：求导'), findsNothing);
    expect(find.textContaining('本题求助'), findsOneWidget);
    expect(find.textContaining('来源讨论：概率讨论'), findsOneWidget);

    final linked = await tester.runAsync(
      () => scope!.testing.questions.ofConversation(helpId),
    );
    expect(linked!.map((question) => question.id), [questionId]);

    // 来源讨论入口回到出题的那条讨论。
    await tester.tap(find.textContaining('来源讨论：概率讨论'));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('概率讨论'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('题目的来源讨论已删除时写出来源已删除', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String helpId;
    await tester.runAsync(() async {
      final questionId = await scope!.testing.questions.create(
        stem: '来源已经删掉的题目',
        originLink: ZhixinLink.conversation('missing-conversation'),
      );
      final attempt = await scope!.testing.attempts.ensureOpen(questionId);
      helpId = await scope!.testing.conversations.create(
        title: '来源已经删掉的题目',
        attemptId: attempt.id,
      );
      await scope!.testing.conversations.append(
        helpId,
        role: MessageRole.assistant,
        content: '这道题的来源讨论已经不在。',
        helpKind: MessageHelpKind.explain,
        attemptId: attempt.id,
      );
    });
    await openConversation(tester, helpId);

    expect(find.textContaining('本题求助'), findsOneWidget);
    expect(find.text('来源已删除'), findsOneWidget);
    expect(find.textContaining('来源讨论：'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('来源材料已删除时查看原文给出降级说明', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String conversationId;
    await tester.runAsync(() async {
      final materialId = await scope!.testing.materials.create(title: '概率论讲义');
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '条件概率的定义。',
      );
      conversationId = await scope!.chat.discussion.createConversation(
        title: '条件概率',
        materialId: materialId,
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '就这一页提问',
      );
      await scope!.library.material.delete(materialId);
    });
    await openConversation(tester, conversationId);

    await tester.tap(discussionMoreMenu());
    await settle(tester);
    await tester.tap(find.text('查看原文'));
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('来源材料已删除'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
