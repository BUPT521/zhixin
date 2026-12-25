import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/record_actions.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 学习库记录行的写入动作：清空讨论、改讨论标签、删除题目。每条动作都先确认、
/// 再写入、成功之后给撤销；取消与“没有改动”都不写库，写入失败时说明保留状态。
void main() {
  registerWorkspaceTests();

  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  Future<void> pumpUntilGone(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isEmpty) return;
    }
    fail('等待界面消失超时：$finder');
  }

  Future<void> openTab(WidgetTester tester, String tab) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(tab).hitTestable());
    await settle(tester);
  }

  /// 提示条上的“撤销”。
  Finder undoButton() =>
      find.descendant(of: find.byType(forui.FToast), matching: find.text('撤销'));

  /// 对话框里的按钮；页面正文可能出现同名文字，只认对话框里的。
  Finder dialogButton(String label) => find.descendant(
    of: find.byType(forui.FDialog),
    matching: find.text(label),
  );

  /// 用替身替换页面看到的讨论或学习服务；其余服务保持原样。
  void replaceServices({
    DiscussionService? discussion,
    LearningService? learning,
  }) {
    final current = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: ChatServices(
          discussion: discussion ?? current.chat.discussion,
          learning: learning ?? current.chat.learning,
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
  }

  for (final leave in [false, true]) {
    testWidgets(leave ? '退出查找页后仍可撤销清空讨论，不再刷新已退出的页面' : '撤销清空讨论后重新查询当前列表', (
      tester,
    ) async {
      await openApp(tester);
      final id = (await tester.runAsync(() async {
        final id = await scope!.chat.discussion.createConversation(
          title: '撤销清空',
        );
        await scope!.testing.conversations.append(
          id,
          role: MessageRole.user,
          content: '保留的消息',
        );
        return id;
      }))!;
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('讨论查找结果')),
        ),
      );
      await settle(tester);
      final page = tester.element(find.text('讨论查找结果'));
      var refreshes = 0;
      final clearing = RecordActions(
        context: page,
        goals: const [],
        onChanged: () => refreshes++,
      ).clear(conversationId: id, title: '撤销清空');
      await tester.pumpAndSettle();
      await tester.tap(dialogButton('清空'));
      await pumpUntil(tester, undoButton());
      expect(await clearing, isTrue);
      expect(refreshes, 1);
      await tester.pumpAndSettle();
      if (leave) {
        navigator.pop();
        await tester.pumpAndSettle();
        expect(page.mounted, isFalse);
      }
      await tester.tap(undoButton());
      await settleFrames(tester, scope, rounds: 8);
      expect(
        await tester.runAsync(() => scope!.chat.discussion.byId(id)),
        isNotNull,
      );
      expect(refreshes, leave ? 1 : 2);
      expect(tester.takeException(), isNull);
      await clearToasts(tester);
    });
  }

  testWidgets('清空讨论要先确认：取消不动，确认之后提示撤销，撤销把记录恢复', (tester) async {
    await openApp(tester);
    final conversationId = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(
        title: '要清空的讨论',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '清空之前写下的一条消息',
      );
      return id;
    }))!;
    await settle(tester);
    await openTab(tester, recordsTabDiscussions);
    final row = find.byKey(ValueKey('record-row-$conversationId'));
    await pumpUntil(tester, row);

    // 行尾按钮和长按打开同一份菜单。
    await tester.tap(
      find.descendant(of: row, matching: find.byType(ZhixinRowMenuButton)),
    );
    await settle(tester);
    await tester.tap(find.text('清空记录'));
    await settle(tester);
    expect(find.textContaining('可在“我的 → 回收站”还原'), findsOneWidget);
    await tester.tap(dialogButton('取消'));
    await settle(tester);
    expect(row, findsOneWidget);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.byId(conversationId)),
      isNotNull,
    );

    // 确认：记录从列表里消失，提示条上给撤销。
    await tester.longPress(row);
    await settle(tester);
    await tester.tap(find.text('清空记录'));
    await settle(tester);
    await tester.tap(dialogButton('清空'));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已清空这条记录'), findsOneWidget);
    await pumpUntilGone(tester, row);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.byId(conversationId)),
      isNull,
    );

    // 撤销：记录与消息一起回来，列表按订阅重新出现这一行。
    await tester.tap(undoButton());
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      await tester.runAsync(() => scope!.chat.discussion.byId(conversationId)),
      isNotNull,
    );
    await pumpUntil(tester, row);
    expect(row, findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('改讨论标签：关掉选择器与不改动都不写库，改了才写回执并提示撤销', (tester) async {
    await openApp(tester);
    final seeded = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(
        title: '要改标签的讨论',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '给这条讨论加一个标签。',
      );
      final goal = await scope!.testing.tasks.createGoal(title: '标签甲');
      return (id: id, goal: goal);
    }))!;
    await settle(tester);
    await openTab(tester, recordsTabDiscussions);
    final row = find.byKey(ValueKey('record-row-${seeded.id}'));
    await pumpUntil(tester, row);

    Future<List<String>> tagIds() async {
      final record = await tester.runAsync(
        () => scope!.chat.discussion.byId(seeded.id),
      );
      return [for (final tag in record!.tags) tag.id];
    }

    // 右滑不打开讨论，左滑直接改标签。关掉选择器不写库。
    await tester.drag(row, const Offset(160, 0));
    await settle(tester);
    expect(row, findsOneWidget);
    await tester.drag(row, const Offset(-160, 0));
    await settle(tester);
    expect(find.text('这条讨论的标签'), findsWidgets);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(await tagIds(), isEmpty);
    expect(find.text('已更新讨论标签'), findsNothing);

    // 打开选择器直接保存：标签没有变化，页面不写回执，只关掉面板。
    await tester.longPress(row);
    await settle(tester);
    await tester.tap(find.text('改标签'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settle(tester);
    expect(await tagIds(), isEmpty);
    expect(find.text('已更新讨论标签'), findsNothing);

    // 选中一门标签再保存：写入之后提示条给撤销。
    await tester.longPress(row);
    await settle(tester);
    await tester.tap(find.text('改标签'));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-option-${seeded.goal}')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已更新讨论标签'), findsOneWidget);
    expect(undoButton(), findsOneWidget);
    expect(await tagIds(), [seeded.goal]);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('材料左滑改标签，更多菜单删除后仍留在列表并支持撤销', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(
      () => scope!.library.material.create(title: '矩阵讲义'),
    );
    await openTab(tester, recordsTabMaterials);
    final row = find.byKey(ValueKey('material-row-$id'));
    await pumpUntil(tester, row);
    await tester.drag(row, const Offset(160, 0));
    await settle(tester);
    expect(row, findsOneWidget);
    await tester.drag(row, const Offset(-160, 0));
    await settle(tester);
    expect(find.text('这份材料的标签'), findsWidgets);
    await tester.binding.handlePopRoute();
    await settle(tester);

    await tester.tap(
      find.descendant(of: row, matching: find.byType(ZhixinRowMenuButton)),
    );
    await settle(tester);
    expect(find.text('添加一页'), findsOneWidget);
    await tester.tap(find.text('删除材料'));
    await settle(tester);
    expect(find.text('删除「矩阵讲义」'), findsOneWidget);
    await tester.tap(dialogButton('删除'));
    await pumpUntilGone(tester, row);
    await pumpUntil(tester, undoButton());
    await tester.tap(undoButton());
    await pumpUntil(tester, row);
    await clearToasts(tester);
  });

  testWidgets('题目左滑改标签，只有已提交且没有草稿的题目右滑重做', (tester) async {
    await openApp(tester);
    final ids = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final done = await learning.capture(stem: '已提交的题目');
      final attempt = await learning.openAttempt(done);
      await learning.submit(
        attemptId: attempt.id,
        answerText: '一次作答',
        isCorrect: true,
      );
      final draft = await learning.capture(stem: '有草稿的题目');
      final open = await learning.openAttempt(draft);
      await learning.saveDraft(attemptId: open.id, draftText: '一半的答案');
      return (done: done, draft: draft);
    }))!;
    await openTab(tester, recordsTabQuestions);
    final draft = find.byKey(ValueKey('question-row-${ids.draft}'));
    final done = find.byKey(ValueKey('question-row-${ids.done}'));
    await pumpUntil(tester, draft);
    await tester.drag(draft, const Offset(160, 0));
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    await tester.drag(draft, const Offset(-160, 0));
    await settle(tester);
    expect(find.text('这道题的标签'), findsWidgets);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.drag(done, const Offset(160, 0));
    await settle(tester);
    final page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.questionId, ids.done);
    expect(page.startFreshAttempt, isTrue);
  });

  testWidgets('删除题目先确认：取消留在题库，确认之后移入回收站并可撤销恢复', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '要删除的一道题'),
    ))!;
    await settle(tester);
    await openTab(tester, recordsTabQuestions);
    final row = find.byKey(ValueKey('question-row-$questionId'));
    await pumpUntil(tester, row);

    // 取消：确认句说明移入回收站保留十四天，关掉之后题目还在列表里。
    await tester.tap(
      find.descendant(of: row, matching: find.byType(ZhixinRowMenuButton)),
    );
    await settle(tester);
    await tester.tap(find.text('删除题目'));
    await settle(tester);
    expect(find.text('删除「要删除的一道题」'), findsOneWidget);
    expect(find.textContaining('保留 14 天'), findsOneWidget);
    await tester.tap(dialogButton('取消'));
    await settle(tester);
    expect(row, findsOneWidget);

    // 确认：题目离开列表，提示条给撤销。
    await tester.longPress(row);
    await settle(tester);
    await tester.tap(find.text('删除题目'));
    await settle(tester);
    await tester.tap(dialogButton('删除'));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('题目已移入回收站'), findsOneWidget);
    await pumpUntilGone(tester, row);

    // 撤销：题目回到题库，列表重新出现这一行。
    await tester.tap(undoButton());
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    await pumpUntil(tester, row);
    expect(row, findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('写入失败时说明保留状态：读不到归属、清空失败、改标签与删除失败都给出下一步', (tester) async {
    await openApp(tester);
    final seeded = (await tester.runAsync(() async {
      final conversation = await scope!.chat.discussion.createConversation(
        title: '写入会失败的讨论',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '这条记录不应当被改动。',
      );
      final question = await scope!.chat.learning.capture(stem: '写入会失败的题目');
      final goal = await scope!.testing.tasks.createGoal(title: '失败用例的标签');
      return (conversation: conversation, question: question, goal: goal);
    }))!;
    await settle(tester);

    // 讨论替身：按用例要求让读归属或清空写入失败。
    final discussion = _FailingDiscussionService(scope!.chat.discussion);
    replaceServices(discussion: discussion);
    await openTab(tester, recordsTabDiscussions);
    final row = find.byKey(ValueKey('record-row-${seeded.conversation}'));
    await pumpUntil(tester, row);

    discussion.failReads = true;
    await tester.longPress(row);
    await settle(tester);
    await tester.tap(find.text('改标签'));
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('读取讨论标签没有完成，请重试。'), findsOneWidget);
    expect(find.byKey(const ValueKey('tag-picker-save')), findsNothing);
    await clearToasts(tester);

    // 读到归属、选好标签，写入这一步失败：说明原来的标签没有改动。
    discussion
      ..failReads = false
      ..failTagWrites = true;
    await tester.longPress(row);
    await settle(tester);
    await tester.tap(find.text('改标签'));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-option-${seeded.goal}')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('更改讨论标签没有完成，请重新选择。'), findsOneWidget);
    await clearToasts(tester);

    discussion
      ..failTagWrites = false
      ..failWrites = true;
    await tester.longPress(row);
    await settle(tester);
    await tester.tap(find.text('清空记录'));
    await settle(tester);
    await tester.tap(dialogButton('清空'));
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('清空这条记录没有完成。'), findsOneWidget);
    expect(row, findsOneWidget);
    expect(
      await tester.runAsync(
        () => scope!.chat.discussion.byId(seeded.conversation),
      ),
      isNotNull,
    );
    await clearToasts(tester);
    discussion.failWrites = false;

    // 学习服务替身：改题目标签与删除都失败。
    replaceServices(learning: _FailingLearningService(scope!.chat.learning));
    await tester.tap(find.text(recordsTabQuestions).hitTestable());
    await settle(tester);
    final questionRow = find.byKey(ValueKey('question-row-${seeded.question}'));
    await pumpUntil(tester, questionRow);

    await tester.longPress(questionRow);
    await settle(tester);
    await tester.tap(find.text('改标签'));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-option-${seeded.goal}')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('修改这道题的标签没有完成。'), findsOneWidget);
    await clearToasts(tester);

    await tester.longPress(questionRow);
    await settle(tester);
    await tester.tap(find.text('删除题目'));
    await settle(tester);
    await tester.tap(dialogButton('删除'));
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('删除这道题没有完成。'), findsOneWidget);
    expect(questionRow, findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}

/// 讨论服务替身：可以只让读归属或清空这一路失败，其余访问照常转发。
class _FailingDiscussionService extends DiscussionService {
  _FailingDiscussionService(DiscussionService inner)
    : super(
        conversations: inner.conversations,
        questions: inner.questions,
        attempts: inner.attempts,
        ai: inner.ai,
        context: inner.context,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        materials: inner.materials,
        runtime: inner.runtime,
        transactions: inner.transactions,
        cleanupAttachmentPaths: inner.cleanupAttachmentPaths,
      );

  bool failReads = false;
  bool failTagWrites = false;
  bool failWrites = false;

  @override
  Future<ConversationRecord?> byId(String id) async {
    if (failReads) throw StateError('测试注入：读取记录归属失败');
    return super.byId(id);
  }

  @override
  Future<WriteResult> clear(String conversationId) async {
    if (failWrites) throw StateError('测试注入：清空记录失败');
    return super.clear(conversationId);
  }

  @override
  Future<WriteResult> setTags(String conversationId, List<Tag> tags) async {
    if (failTagWrites) throw StateError('测试注入：更改讨论的标签失败');
    return super.setTags(conversationId, tags);
  }
}

/// 学习服务替身：改题目标签与删除题目两路失败，其余访问照常转发。
class _FailingLearningService extends LearningService {
  _FailingLearningService(LearningService inner)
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

  @override
  Future<WriteResult> setQuestionTagList(
    String questionId,
    List<Tag> tags,
  ) async => throw StateError('测试注入：改题目标签失败');

  @override
  Future<WriteResult> deleteQuestion(String questionId) async =>
      throw StateError('测试注入：删除题目失败');
}
