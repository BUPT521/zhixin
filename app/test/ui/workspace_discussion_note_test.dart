import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';
import 'package:zhixin/ui/features/discussion_cards.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart' show waitFor;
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

  /// 首次转存直接新建，已有笔记时按指定去向操作。
  Future<void> tapSaveNote(
    WidgetTester tester,
    String label, {
    String? messageId,
    String? target,
    String? noteId,
    int index = 0,
  }) async {
    final within = messageId == null
        ? null
        : find.byWidgetPredicate(
            (widget) =>
                widget is DiscussionMessage && widget.message.id == messageId,
          );
    final action =
        (within == null
                ? find.text(label)
                : find.descendant(of: within, matching: find.text(label)))
            .at(index);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 300));
    if (target == null) {
      await settleFrames(tester, scope, rounds: 6);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('note-target-create')), findsNothing);
      return;
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text(target));
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 300));
    if (noteId != null) {
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('note-pick-$noteId')));
      await settleFrames(tester, scope, rounds: 6);
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  /// 这份笔记当前的 `origin` 来源：目标表与目标主键，按建立时间从早到晚。
  Future<List<(String, String)>> originsOf(
    WidgetTester tester,
    String materialId,
  ) async {
    final rows = await tester.runAsync(
      () => selectRows(
        scope!.testing.db,
        'link',
        columns: ['target_table', 'target_id'],
        where:
            "kind = 'origin' AND source_table = 'material' AND source_id = ? "
            'AND deleted_at IS NULL',
        whereArgs: [materialId],
        orderBy: 'created_at ASC, id',
      ),
    );
    return [
      for (final row in rows!)
        (row['target_table'] as String, row['target_id'] as String),
    ];
  }

  testWidgets('助手回答转存为笔记写入第 1 页、来源与回执，撤销后笔记进回收站', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String conversationId;
    late String messageId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '条件概率',
      );
      final message = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content:
            '### 先缩小范围\n\n'
            '已知 B 发生时，只在 B 的范围内看 A。'
            '分子计算两件事同时发生的概率，分母将 B 的概率重新归一化。',
        imageHashes: const ['hash-message-1'],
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
      messageId = message.id;
    });
    await openConversation(tester, conversationId);

    await tapSaveNote(tester, '转存为笔记');
    expect(find.text('已转存为笔记'), findsOneWidget);

    // 材料与第 1 页正文落库：笔记材料、标题取正文首行、正文附来源标注，
    // 这条消息的图片并入第 1 页的图片数组。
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
    expect(stored.page!.imageHashes, ['hash-message-1']);

    // 新建笔记写一条 origin 指向这条消息（清单 B4）。
    final origins = await originsOf(tester, stored.material.id);
    expect(origins, [('message', messageId)]);

    // 消息载荷记下这份笔记，重开讨论仍认得出已转存。
    final history = await tester.runAsync(
      () => scope!.chat.discussion.history(conversationId),
    );
    expect(history!.single.payload?.noteMaterialId, stored.material.id);
    expect(history.single.payload?.noteReceiptId, isNotNull);

    // 提示条上的撤销走回执：材料软删除，列表里不再可见；来源一起软删。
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
    expect(await originsOf(tester, stored.material.id), isEmpty);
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
    expect(await originsOf(tester, stored.material.id), [
      ('message', messageId),
    ]);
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

  testWidgets('从消息直接查看转存的笔记，返回后仍在原讨论且不会重复转存', (tester) async {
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
    await clearToasts(tester);
    expect(find.text('转存为笔记'), findsNothing);
    final original = tester.element(find.byType(DiscussionPage));
    const draft = '如果先固定事件 A 呢？';
    await tester.enterText(find.byType(EditableText).last, draft);
    await settle(tester);
    await tapSaveNote(tester, '查看笔记');
    await settle(tester);
    expect(find.byType(MaterialDetailPage), findsOneWidget);
    expect(find.text('新建笔记'), findsNothing);
    // 点回同一条来源时复用原讨论，普通返回仍然成立。
    final source = find.text('搭子的回答 · 整理笔记');
    await waitFor(tester, source);
    await tester.ensureVisible(source);
    await tester.tap(source);
    await settle(tester);
    expect(tester.element(find.byType(DiscussionPage)), same(original));
    expect(find.byType(MaterialDetailPage, skipOffstage: false), findsNothing);
    expect(find.text(draft), findsOneWidget);
    await tapSaveNote(tester, '查看笔记');
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text(draft), findsOneWidget);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('查看笔记'), findsOneWidget);
    final materials = await tester.runAsync(
      () => scope!.testing.materials.list(),
    );
    expect(materials, hasLength(1));
    expect(materials!.single.sourceKind, MaterialSourceKind.manual);
    await tester.runAsync(
      () => scope!.library.material.delete(materials.single.id),
    );
    await settle(tester);
    expect(find.text('查看笔记'), findsNothing);
    expect(find.text('转存为笔记'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('追加到已有笔记：正文用分隔线接在第 1 页末尾，图片并入，来源另记一条', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    late String conversationId;
    late String firstMessageId;
    late String secondMessageId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '整理笔记',
      );
      final first = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '第一段：先看定义。',
        imageHashes: const ['hash-first'],
      );
      firstMessageId = first.id;
      final second = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '第二段：再回到这一步。',
        imageHashes: const ['hash-second'],
      );
      secondMessageId = second.id;
    });
    await openConversation(tester, conversationId);

    // 第一条消息新建笔记。
    await tapSaveNote(tester, '转存为笔记', messageId: firstMessageId);
    await clearToasts(tester);
    final note = await tester.runAsync(() async {
      final materials = await scope!.testing.materials.list();
      return materials.single;
    });
    expect(note!.sourceKind, MaterialSourceKind.manual);
    expect(await originsOf(tester, note.id), [('message', firstMessageId)]);

    // 第二条消息追加到这份笔记：先选“追加到已有笔记”，再选这份笔记。
    await tapSaveNote(
      tester,
      '转存为笔记',
      messageId: secondMessageId,
      target: '追加到已有笔记',
      noteId: note.id,
    );
    expect(find.textContaining('已追加到笔记'), findsOneWidget);

    final appended = await tester.runAsync(
      () => scope!.library.material.page(note.id, 1),
    );
    expect(appended, isNotNull);
    expect(appended!.content, contains('第一段：先看定义。'));
    expect(appended.content, contains('第二段：再回到这一步。'));
    expect(appended.content, contains('---'));
    expect(
      appended.content.indexOf('第二段：再回到这一步。'),
      greaterThan(appended.content.indexOf('第一段：先看定义。')),
    );
    // 消息图片并入同一页，两段各有一条 origin。
    expect(
      appended.imageHashes,
      containsAll(<String>['hash-first', 'hash-second']),
    );
    expect(await originsOf(tester, note.id), [
      ('message', firstMessageId),
      ('message', secondMessageId),
    ]);
    final secondPayload = await tester.runAsync(
      () => scope!.chat.discussion.history(conversationId),
    );
    final second = secondPayload!.singleWhere(
      (message) => message.id == secondMessageId,
    );
    expect(second.payload?.noteMaterialId, note.id);
    expect(second.payload?.noteReceiptId, isNotNull);

    // 撤销追加：正文回到第一段，图片只留第一张，第二条来源撤销。
    final undo = find.descendant(
      of: find.byType(forui.FToast),
      matching: find.text('撤销'),
    );
    expect(undo, findsOneWidget);
    await tester.tap(undo);
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    final reverted = await tester.runAsync(
      () => scope!.library.material.page(note.id, 1),
    );
    expect(reverted!.content, contains('第一段：先看定义。'));
    expect(reverted.content, isNot(contains('第二段：再回到这一步。')));
    expect(reverted.imageHashes, ['hash-first']);
    expect(await originsOf(tester, note.id), [('message', firstMessageId)]);
    await clearToasts(tester);
    await tapSaveNote(
      tester,
      '转存为笔记',
      messageId: secondMessageId,
      target: '追加到已有笔记',
      noteId: note.id,
    );
    final savedAgain = await tester.runAsync(
      () => scope!.library.material.page(note.id, 1),
    );
    expect('第二段：再回到这一步。'.allMatches(savedAgain!.content), hasLength(1));
    expect(await originsOf(tester, note.id), [
      ('message', firstMessageId),
      ('message', secondMessageId),
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('回执过期后可以重读原笔记，也可以再次转存', (tester) async {
    await openApp(tester, size: const Size(390, 1100));
    final seed = await tester.runAsync(() async {
      final chat = scope!.chat.discussion;
      final id = await chat.createConversation(title: '从哪里开始');
      final message = await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '先看定义。',
      );
      final note = await chat.saveAsNote(
        conversationId: id,
        messageId: message.id,
      );
      await updateRow(
        scope!.testing.db,
        'action_receipt',
        {'expires_at': '2000-01-01T00:00:00.000Z'},
        where: 'id = ?',
        whereArgs: [note.receiptId],
      );
      return (id: id, note: note);
    });
    await openConversation(tester, seed!.id);
    await openMessageActions(tester);
    await tapSaveNote(tester, '转存为笔记', target: '查看上次转存的笔记');
    await settle(tester);
    expect(
      tester
          .widget<MaterialDetailPage>(find.byType(MaterialDetailPage))
          .materialId,
      seed.note.materialId,
    );
    await tester.binding.handlePopRoute();
    await settle(tester);
    await openMessageActions(tester);
    await tapSaveNote(tester, '转存为笔记', target: '新建笔记');
    final notes = await tester.runAsync(() => scope!.testing.materials.list());
    expect(notes, hasLength(2));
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

    await openMessageActions(tester);
    await tapSaveNote(tester, '转存为笔记');
    expect(find.text('查看笔记'), findsOneWidget);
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

  testWidgets('求助线程只显示本题并给出来源讨论入口', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String originId;
    late String originMessageId;
    late String questionId;
    late String helpId;
    await tester.runAsync(() async {
      originId = await scope!.chat.discussion.createConversation(title: '概率讨论');
      final message = await scope!.testing.conversations.append(
        originId,
        role: MessageRole.user,
        content: '条件概率怎么算',
      );
      originMessageId = message.id;
      questionId = await scope!.chat.learning.capture(
        stem: '条件概率怎么算',
        conversationId: originId,
        originMessageId: originMessageId,
      );
      await scope!.testing.questions.create(stem: '无关的题目：求导');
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
      await scope!.testing.conversations.append(
        helpId,
        role: MessageRole.assistant,
        content: '顺带一提。',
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

    // 从求助记录打开题目，点标明出处的讨论应去出题时的消息。
    await tester.tap(find.textContaining('本题求助'));
    await settle(tester);
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).fromConversationId,
      helpId,
    );
    final source = find.textContaining('来自讨论：概率讨论');
    await tester.ensureVisible(source);
    await tester.pumpAndSettle();
    await tester.tap(source);
    await settle(tester);
    final discussion = find.byType(DiscussionPage);
    expect(tester.widget<DiscussionPage>(discussion).conversationId, originId);
    expect(
      tester.widget<DiscussionPage>(discussion).initialMessageId,
      originMessageId,
    );
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tester.widget<DiscussionPage>(discussion).conversationId, helpId);

    // 来源讨论入口回到出题的那条讨论。
    await tester.tap(find.textContaining('来源讨论：概率讨论'));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('概率讨论'), findsOneWidget);
    expect(
      tester.widget<DiscussionPage>(discussion).initialMessageId,
      originMessageId,
    );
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
