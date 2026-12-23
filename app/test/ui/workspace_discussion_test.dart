import 'dart:convert';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/ui/features/discussion_cards.dart';
import 'package:zhixin/ui/features/discussion_chat.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/now_widgets.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  testWidgets('从记录打开讨论再返回，筛选与首页输入都不重置', (tester) async {
    await openApp(tester);
    late String goalId;
    late String otherId;
    late String conversationId;
    await tester.runAsync(() async {
      goalId = await scope!.testing.tasks.createGoal(title: '概率练习');
      final conversation = await scope!.testing.conversations.create(
        title: '待结束的讨论',
        goalId: goalId,
      );
      conversationId = conversation;
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '从记录里打开这条讨论',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.assistant,
        content: '返回之后记录仍然刷新',
      );
      otherId = await scope!.chat.discussion.createConversation(title: '另一个讨论');
    });
    await tester.enterText(
      find
          .byWidgetPredicate(
            (widget) => widget is EditableText && !widget.readOnly,
          )
          .first,
      '保留这个问题',
    );
    tester.testTextInput.hide();
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text(tabLearning),
      ),
    );
    await settle(tester);

    // 学习库按目标筛选后只留这个目标的讨论；返回后筛选保持原样。
    await tester.tap(find.byKey(ValueKey('records-goal-chip-$goalId')));
    await settle(tester);
    await tester.tap(find.text(recordsTabDiscussions).first);
    await settle(tester);
    expect(find.text('待结束的讨论'), findsOneWidget);
    expect(find.text('另一个讨论'), findsNothing);
    expect(otherId, isNotEmpty);
    await tester.tap(find.text('待结束的讨论'));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    // 讨论只有进行中一种状态：顶栏更多菜单里没有“结束讨论”，也没有结束标识。
    await tester.tap(discussionMoreMenu());
    await settle(tester);
    expect(find.text('结束讨论'), findsNothing);
    expect(find.text('已结束'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(RecordsPage), findsOneWidget);
    // 内容刷新：界面状态保留：目标筛选与讨论页签还在原处。
    final record = await tester.runAsync(
      () => scope!.chat.discussion.byId(conversationId),
    );
    expect(record, isNotNull);
    expect(find.text('待结束的讨论'), findsOneWidget);
    expect(find.text('另一个讨论'), findsNothing);

    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text(tabDialogue),
      ),
    );
    await settle(tester);
    expect(find.text('保留这个问题'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('讨论页打开时标题与正文各自入场，不整页淡入', (tester) async {
    await openApp(tester);

    // 从今天的常驻输入条发一条，进入新讨论。
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('now-composer-input')),
        matching: find.byType(EditableText),
      ),
      '开门问题',
    );
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    // 过渡途中两页都在树上；整页不做不透明度动画，入场的是标题栏与正文。
    final enter = find.byType(DiscussionEnterTransition);
    expect(enter, findsNWidgets(2));
    final headerEnter = find.byWidgetPredicate(
      (widget) => widget is DiscussionEnterTransition && !widget.fade,
    );
    final bodyEnter = find.byWidgetPredicate(
      (widget) => widget is DiscussionEnterTransition && widget.fade,
    );
    // 标题栏里有液态玻璃，只做位移，不套不透明度；两者都在重绘边界内。
    expect(
      find.descendant(of: headerEnter, matching: find.byType(FadeTransition)),
      findsNothing,
    );
    expect(
      find.descendant(of: headerEnter, matching: find.byType(RepaintBoundary)),
      findsWidgets,
    );
    expect(
      find.descendant(of: bodyEnter, matching: find.byType(RepaintBoundary)),
      findsWidgets,
    );
    final bodyFade = find
        .descendant(of: bodyEnter, matching: find.byType(FadeTransition))
        .first;
    expect(
      tester.widget<FadeTransition>(bodyFade).opacity.value,
      greaterThan(0),
    );
    expect(tester.widget<FadeTransition>(bodyFade).opacity.value, lessThan(1));

    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(tester.widget<FadeTransition>(bodyFade).opacity.value, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长讨论按需构建，打开时停在最新一条', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(() async {
      final conversation = await scope!.testing.conversations.create(
        title: '长讨论',
      );
      for (var index = 0; index < 60; index++) {
        await scope!.testing.conversations.append(
          conversation,
          role: index.isEven ? MessageRole.user : MessageRole.assistant,
          content: '第 $index 条消息',
        );
      }
      return conversation;
    });
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: id),
      ),
    );
    await settle(tester);

    expect(find.text('第 59 条消息', findRichText: true), findsOneWidget);
    expect(find.text('第 0 条消息', findRichText: true), findsNothing);

    // 滚到最早的一端，滚动监听加载更早的一页后再滚到新的最早一端。
    await tester.drag(find.byType(ListView), const Offset(0, 5000));
    await settle(tester);
    await tester.drag(find.byType(ListView), const Offset(0, 5000));
    await settle(tester);
    expect(find.text('第 0 条消息', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('回答、记忆和建议卡片保留各自的操作', (tester) async {
    await openApp(tester, size: const Size(390, 900));
    final id = await tester.runAsync(() async {
      final conversation = await scope!.testing.conversations.create(
        title: '条件概率',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '为什么条件概率要除以条件事件的概率？',
      );
      final assistant = await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.assistant,
        content:
            '### 先缩小范围\n\n已知 B 发生时，只在 B 的范围内看 A。'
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
          memoryItems: [
            MemoryDraft(
              id: 'memory-1',
              isPinned: true,
              content: '讲解概率时先用具体例子。',
              source: MemorySource.inferred,
            ),
          ],
        ),
      );
      // 旧版本回答还带着 next_steps；43 起不再写入也不再展示，这里补一份旧
      // JSON 验证读取端容忍旧键且界面不出现旧卡片。
      final legacy = {
        ...jsonDecode(assistant.payload!.encode()!) as Map<String, Object?>,
        'next_steps': [
          {'id': 's1', 'title': '用抽球问题练习条件概率', 'note': '分别写出已知条件与要求的事件。'},
        ],
      };
      await updateRow(
        scope!.testing.db,
        'message',
        {'structured_json': jsonEncode(legacy)},
        where: 'id = ?',
        whereArgs: [assistant.id],
      );
      return conversation;
    });
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: id),
      ),
    );
    await settle(tester);

    // 引用收成一条带核对文字的引用条；记忆用提案卡外观。
    expect(find.byType(CitationStrip), findsOneWidget);
    expect(find.text('原文已核对'), findsOneWidget);
    expect(find.text('概率论讲义'), findsOneWidget);
    expect(find.text('第 7 页'), findsOneWidget);
    expect(find.text('参考依据'), findsNothing);
    expect(find.byKey(const ValueKey('memory-compact-strip')), findsOneWidget);
    expect(find.text('讲解概率时先用具体例子。'), findsOneWidget);
    // 旧版本留下的 next_steps 不再渲染成卡片。
    expect(find.text('下一步建议'), findsNothing);
    expect(find.text('用抽球问题练习条件概率'), findsNothing);
    await preview(tester, 'model-cards');

    // 点“记下”之后记忆按语义标签写进库，提案卡换成一行回执并给出撤销。
    await tester.tap(find.text('记下'));
    await settle(tester);
    expect(find.textContaining('已记下：'), findsOneWidget);
    expect(find.byType(ReceiptStrip), findsOneWidget);
    expect(find.text('待确认'), findsNothing);
    expect(find.text('撤销'), findsOneWidget);

    // 旧版本回答里的下一步建议既不展示也不写入：消息改写后按 43 的
    // proposals 格式重存，旧的 next_steps 不再保留。
    expect(find.text('保存为学习事项'), findsNothing);
    expect(find.text('暂缓'), findsNothing);
    expect(find.text('下一步建议'), findsNothing);
    expect(await tester.runAsync(() => scope!.testing.tasks.items()), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未知种类与未知状态的提案显示为只读灰卡，不提供操作按钮', (tester) async {
    await openApp(tester, size: const Size(390, 900));
    final id = await tester.runAsync(() async {
      final conversation = await scope!.testing.conversations.create(
        title: '未来提案',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.assistant,
        content: '这条回答带着更新版本写入的提案。',
        payload: const ChatMessagePayload(
          extras: {
            'proposals': [
              {
                'id': 'future-1',
                'kind': 'course_link',
                'status': 'pending',
                'input': {'title': '关联到课程'},
              },
            ],
          },
        ),
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.assistant,
        content: '这条回答带一条状态无法识别的记忆提案。',
        payload: const ChatMessagePayload(
          extras: {
            'proposals': [
              {
                'id': 'memory-9',
                'kind': 'memory',
                'status': 'archived',
                'input': {'content': '旧版本写下的一条记忆'},
              },
            ],
          },
        ),
      );
      return conversation;
    });
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: id),
      ),
    );
    await settle(tester);

    // 未知 kind：需要新版本处理的只读灰卡。
    expect(find.text('需要新版本处理'), findsOneWidget);
    expect(find.text('关联到课程'), findsOneWidget);
    expect(find.text('这条提案需要新版本处理，当前版本只读展示。'), findsOneWidget);
    // 未知 status：已知种类按已处理只读展示。
    expect(find.text('记忆建议'), findsOneWidget);
    expect(find.text('已处理'), findsOneWidget);
    expect(find.text('旧版本写下的一条记忆'), findsOneWidget);
    expect(find.text('这条提案的状态无法识别，按已处理只读展示。'), findsOneWidget);
    // 只读卡片没有任何操作入口。
    expect(find.text('收进题库'), findsNothing);
    expect(find.text('记下'), findsNothing);
    expect(find.text('暂缓'), findsNothing);
    expect(find.text('撤销'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新问题独立保存，已有讨论保持原样，返回后可继续', (tester) async {
    await openApp(tester);
    final oldId = await tester.runAsync(
      () => scope!.chat.discussion.createConversation(title: '原有讨论'),
    );
    await tester.enterText(
      find
          .byWidgetPredicate(
            (widget) => widget is EditableText && !widget.readOnly,
          )
          .first,
      '导数的定义是什么',
    );
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    // 新讨论的标题取自首条消息，讨论页标题栏与消息气泡各出现一次。
    expect(find.text('导数的定义是什么'), findsWidgets);
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records, hasLength(2));
    expect(records!.first.id, isNot(oldId));
    final newId = records.first.id;
    final original = await tester.runAsync(
      () => scope!.chat.discussion.history(oldId!),
    );
    expect(original, isEmpty);
    expect(tester.takeException(), isNull);
    await preview(tester, 'discussion');
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    // 返回对话页：新讨论出现在“接着来”，点按回到同一条讨论。
    await tester.scrollUntilVisible(
      find.byKey(ValueKey('now-recent-$newId')),
      180,
      scrollable: find
          .descendant(
            of: find.byType(NowPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.byKey(ValueKey('now-recent-$newId')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新讨论发消息前可以先选标签，随第一条消息写进记录', (tester) async {
    await openApp(tester);
    await tester.runAsync(() => scope!.study.plan.addGoal(title: '期末复习'));
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => const DiscussionPage(startNew: true),
      ),
    );
    await settle(tester);
    // 还没有记录时上下文条已经在：目标与材料可先选，不再要等第一条消息发出。
    expect(find.text('选择标签'), findsOneWidget);
    expect(find.text('选择材料'), findsOneWidget);
    expect(find.text('查找'), findsNothing, reason: '查找只在更多菜单里');

    await tester.tap(find.text('选择标签'));
    await settle(tester);
    await tester.tap(find.text('期末复习'));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('tag-picker-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settle(tester);
    expect(find.text('标签：期末复习'), findsOneWidget, reason: '胶囊换成所选标签');

    await tester.enterText(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.byWidgetPredicate(
          (widget) => widget is EditableText && !widget.readOnly,
        ),
      ),
      '极限的定义',
    );
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records, hasLength(1));
    final goals = await tester.runAsync(() => scope!.study.plan.goals());
    final goal = goals!.singleWhere((item) => item.title == '期末复习');
    expect(records!.single.goalId, goal.id);
    expect(find.text('标签：期末复习'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('问题发出后输入框立即清空', (tester) async {
    final ai = DelayedHelpAi();
    await openApp(tester, ai: ai);
    await tester.enterText(
      find
          .byWidgetPredicate(
            (widget) => widget is EditableText && !widget.readOnly,
          )
          .first,
      '发出之后清空的问题',
    );
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    for (var i = 0; i < 80 && !ai.entered.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    }
    expect(ai.entered.isCompleted, isTrue);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('发出之后清空的问题'), findsWidgets);
    final editing = tester.widget<EditableText>(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.byWidgetPredicate(
          (widget) => widget is EditableText && !widget.readOnly,
        ),
      ),
    );
    expect(editing.controller.text, isEmpty, reason: '消息写入记录之后输入框就清空');
    ai.resume.complete();
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('讨论只有进行中一种状态：没有结束入口，继续发消息不受限', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(() async {
      final conversation = await scope!.testing.conversations.create(
        title: '进行中的讨论',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '这条讨论继续',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.assistant,
        content: '随时可以接着问',
      );
      return conversation;
    });
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: id),
      ),
    );
    await settle(tester);

    // 更多菜单只有查看原文与查找讨论，没有“结束讨论”。
    await tester.tap(discussionMoreMenu());
    await settle(tester);
    expect(find.text('结束讨论'), findsNothing);
    expect(find.text('查找讨论'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);
    expect(find.byType(forui.FDialog), findsNothing);
    expect(find.text('已结束'), findsNothing);

    // 继续发消息不需要“重新打开”：输入框没有锁定，消息正常落库。
    await tester.enterText(
      find
          .byWidgetPredicate(
            (widget) => widget is EditableText && !widget.readOnly,
          )
          .last,
      '再问一句',
    );
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);
    final messages = await tester.runAsync(
      () => scope!.chat.discussion.history(id!),
    );
    expect(messages!.any((message) => message.content == '再问一句'), isTrue);
    expect(find.text('已结束'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('对话页的接着来按最近一次活跃列出讨论', (tester) async {
    var now = DateTime(2026, 12, 17, 10);
    await openApp(tester, clock: () => now, size: const Size(390, 1400));
    late String firstId;
    late String secondId;
    await tester.runAsync(() async {
      final first = await scope!.chat.discussion.createConversation(
        title: '概率讨论',
      );
      firstId = first;
      await scope!.testing.conversations.append(
        first,
        role: MessageRole.user,
        content: '条件概率的定义',
      );
      now = now.add(const Duration(minutes: 5));
      final second = await scope!.chat.discussion.createConversation(
        title: '写出条件概率公式',
      );
      secondId = second;
      await scope!.testing.conversations.append(
        second,
        role: MessageRole.user,
        content: '先写出 P(A|B)=P(AB)/P(B)',
      );
    });
    await settle(tester);
    // 对话页的“接着来”按最近活跃排序，点按进入对应讨论。
    expect(find.byType(NowDiscussionRow), findsNWidgets(2));
    expect(find.text('写出条件概率公式'), findsOneWidget);
    expect(find.text('概率讨论'), findsOneWidget);
    final later = tester
        .getTopLeft(find.byKey(ValueKey('now-recent-$secondId')))
        .dy;
    final earlier = tester
        .getTopLeft(find.byKey(ValueKey('now-recent-$firstId')))
        .dy;
    expect(later, lessThan(earlier));
    await tester.tap(find.byKey(ValueKey('now-recent-$secondId')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('讨论里点用户消息下的收入题库，题目沿用这段提问', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final conversationId = await tester.runAsync(() async {
      final result = await scope!.chat.discussion.reply(text: '第 8 题求条件概率');
      return result.userMessage.conversationId;
    });
    final id = conversationId!;

    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: id),
      ),
    );
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    // 顶栏不再有开始/继续作答，没有关联题也不再自动出现占位题目卡。
    expect(find.text('开始作答'), findsNothing);
    expect(find.text('继续作答'), findsNothing);
    expect(find.byType(QuestionCard), findsNothing);
    expect(find.text('收入题库'), findsOneWidget);

    await tester.ensureVisible(find.text('收入题库'));
    await tester.tap(find.text('收入题库'));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);

    final questions = await tester.runAsync(
      () => scope!.testing.questions.ofConversation(id),
    );
    expect(questions, hasLength(1));
    final view = await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questions!.single.id),
    );
    expect(view!.question.conversationId, id);
    expect(view.question.stem, '第 8 题求条件概率');
    expect(view.openAttempt?.usedHint ?? false, isFalse);

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    // 回来之后显示已关联的题目卡，仍可继续去作答。
    expect(find.text('继续作答'), findsNothing);
    expect(find.byType(QuestionCard), findsOneWidget);
    expect(find.text('未掌握'), findsOneWidget);
    expect(find.text('去作答'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同名不同页的两条提案按编号收入题库，重进讨论后双击只生成一道题', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    const imageHash =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    late String conversationId;
    late String messageId;
    late String materialId;
    await tester.runAsync(() async {
      materialId = await scope!.testing.materials.create(
        title: '习题集',
        totalPages: 2,
      );
      // 提案的来源页要能读到：真实导入的材料每一页都有记录，收编时会核对
      // 材料与页码成对且该页存在，测试数据因此也补上两页正文。
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '第 1 页 求极限',
      );
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 2,
        content: '第 2 页 求极限',
      );
      conversationId = await scope!.chat.discussion.createConversation(
        title: '整理题目',
      );
      final message = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '这两页各有一道题，确认后收入题库。',
        payload: ChatMessagePayload(
          questionProposals: [
            ChatQuestionProposal(
              id: 'q1',
              stem: '求极限',
              materialId: materialId,
              pageNo: 1,
            ),
            ChatQuestionProposal(
              id: 'q2',
              stem: '求极限',
              materialId: materialId,
              pageNo: 2,
              imageHashes: const [imageHash],
            ),
          ],
        ),
      );
      messageId = message.id;
    });

    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    Future<void> reopen() async {
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => DiscussionPage(conversationId: conversationId),
        ),
      );
      await settle(tester);
    }

    await reopen();
    // 同一条回答里的两道题合在一张提案卡里，逐题勾选。
    expect(find.byType(QuestionProposalCard), findsOneWidget);
    expect(find.text('识别出 2 道题'), findsOneWidget);
    expect(find.text('《习题集》第 1 页'), findsOneWidget);
    expect(find.text('《习题集》第 2 页'), findsOneWidget);
    expect(find.bySemanticsLabel('查看提案题图'), findsOneWidget);

    // 取消第二道题，只收第 1 页的那一道；连点“收进题库”只提交一次。
    await tester.tap(find.text('求极限').last);
    await tester.pump();
    expect(find.text('已勾选 1 道，未勾选的不会收入。'), findsOneWidget);
    await tester.ensureVisible(find.text('收进题库'));
    await tester.tap(find.text('收进题库'));
    await tester.tap(find.text('收进题库'));
    await settle(tester);
    final first = await tester.runAsync(() async {
      final questions = await scope!.testing.questions.ofConversation(
        conversationId,
      );
      return (questions.length, questions.single.pageNo);
    });
    expect(first, (1, 1));
    final stored = await tester.runAsync(
      () => scope!.testing.conversations.messageById(messageId),
    );
    final proposals = stored!.payload!.questionProposals;
    expect(proposals.first.acceptedQuestionId, isNotNull);
    expect(proposals.last.acceptedQuestionId, isNull);
    expect(proposals.last.pageNo, 2);
    expect(proposals.last.imageHashes, [imageHash]);

    // 部分收入时，已收入的那道在同一提案卡内转为紧凑资产行，另一条仍在等待确认。
    expect(find.byType(QuestionProposalCard), findsOneWidget);
    expect(find.text('已收进题库'), findsOneWidget);
    expect(find.byType(ReceiptStrip), findsOneWidget);

    // 重进讨论：已收入的那条保留为紧凑资产行，另一条仍在原位等待确认。
    navigator.pop();
    await settle(tester);
    await reopen();
    expect(find.byType(QuestionProposalCard), findsOneWidget);
    expect(find.text('识别出 2 道题'), findsOneWidget);
    expect(find.text('已收编 1 道，余 1 道待确认'), findsOneWidget);
    expect(find.text('《习题集》第 2 页'), findsOneWidget);
    expect(find.text('《习题集》第 1 页'), findsNothing);

    await tester.tap(find.text('收进题库'));
    await tester.tap(find.text('收进题库'));
    // 提案卡在等查重选择，用户选完前仍显示提交进度。
    await settleFrames(tester, scope);
    expect(find.text('发现可能重复的题目'), findsOneWidget);
    await tester.tap(find.text('另存为新题'));
    await settle(tester);
    final questions = await tester.runAsync(
      () => scope!.testing.questions.ofConversation(conversationId),
    );
    expect(questions, hasLength(2));
    final second = questions!.singleWhere((question) => question.pageNo == 2);
    expect(second.materialId, materialId);
    expect(second.imageHashes, [imageHash]);
    final receipts = await tester.runAsync(
      () => scope!.testing.receipts.active(),
    );
    expect(receipts, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('提案可改题干再收入、可暂缓，重开讨论后结论保持', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String conversationId;
    late String messageId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '整理题目',
      );
      final message = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '识别出两道题，确认后收入题库。',
        payload: const ChatMessagePayload(
          questionProposals: [
            ChatQuestionProposal(
              id: 'q1',
              stem: '旧题干一',
              pageNo: 1,
              referenceSolution: '原参考解法',
              suggestedTags: ['极限'],
            ),
            ChatQuestionProposal(id: 'q2', stem: '旧题干二', pageNo: 2),
          ],
        ),
      );
      messageId = message.id;
    });

    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    Future<void> reopen() async {
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => DiscussionPage(conversationId: conversationId),
        ),
      );
      await settle(tester);
    }

    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 120 && finder.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(finder, findsWidgets);
    }

    await reopen();
    expect(find.byType(QuestionProposalCard), findsOneWidget);
    expect(find.text('旧题干一'), findsOneWidget);
    expect(find.text('旧题干二'), findsOneWidget);

    // 改第一题的题干：对话框预填旧题干，保存之后卡片、载荷都换成新题干。
    await tester.tap(proposalQuestionMenu().first);
    await settle(tester);
    await tester.tap(find.text('改题干').last);
    await waitFor(find.text('修改题干'));
    await settle(tester);
    final stemField = find.descendant(
      of: find.byKey(const ValueKey('proposal-stem-field')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(stemField).controller.text, '旧题干一');
    await tester.enterText(stemField, '改好的题干一');
    await tester.tap(find.text('保存'));
    await waitFor(find.text('改好的题干一'));
    await settle(tester);
    expect(find.text('旧题干一'), findsNothing);
    final renamed = await tester.runAsync(
      () => scope!.testing.conversations.messageById(messageId),
    );
    expect(renamed!.payload!.questionProposals.first.stem, '改好的题干一');

    // 暂缓第二题：卡片里只剩第一题，载荷记下暂缓，已暂缓的题不再展示。
    await tester.tap(proposalQuestionMenu().last);
    await settle(tester);
    await tester.tap(find.text('暂缓').last);
    await settle(tester);
    expect(find.text('旧题干二'), findsNothing);
    expect(find.byType(QuestionProposalCard), findsOneWidget);
    final deferred = await tester.runAsync(
      () => scope!.testing.conversations.messageById(messageId),
    );
    expect(deferred!.payload!.questionProposals.last.deferred, isTrue);

    // 收入题库：按改好的题干保存，页码、参考解法、标签仍取自原提案。
    await tester.ensureVisible(find.text('收进题库'));
    await tester.tap(find.text('收进题库'));
    await settle(tester);
    final saved = await tester.runAsync(
      () => scope!.testing.questions.ofConversation(conversationId),
    );
    expect(saved, hasLength(1));
    expect(saved!.single.stem, '改好的题干一');
    expect(saved.single.pageNo, isNull, reason: '没有可指认的材料页时不落页码');
    expect(saved.single.referenceSolution, '原参考解法');

    // 重开讨论：已收入与已暂缓的都不再停在提案卡，题目卡仍在。
    navigator.pop();
    await settle(tester);
    await reopen();
    expect(find.byType(QuestionProposalCard), findsNothing);
    expect(find.byType(QuestionCard), findsOneWidget);
    expect(find.text('旧题干二'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
