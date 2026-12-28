import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/rules/discussion_search.dart';
import 'package:zhixin/ui/features/buddy_timeline.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/discussion_search.dart';
import 'package:zhixin/ui/design/theme.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 讨论内查找：计数、上一处与下一处、高亮切换、空查询与关闭后恢复。
///
/// 消息直接用仓库写进内存库，页面按同一条记录打开；查找读的是本地库，不经过
/// 模型，因此这些用例在未配置模型时也能跑完。读写都在后台排队，等界面用
/// waitFor 轮询，不能依赖 pumpAndSettle。
void main() {
  registerWorkspaceTests();

  setUp(() async {
    useFakeSecureStorage();
  });

  /// 轮询到条件成立：跳转、选中这类状态没有能等的控件，按同一段早晚轮询判断，
  /// 不按固定时长猜。
  Future<void> pumpUntilTrue(
    WidgetTester tester,
    bool Function() condition, {
    String description = '等待条件成立',
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (condition()) return;
    }
    fail('$description超时');
  }

  /// 等后台读取收尾：等应用自己的访问队列清空，再画几帧让回填完成。
  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
  }

  Future<void> openApp(
    WidgetTester tester, {
    Size size = const Size(390, 1400),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);
  }

  /// 按给定角色与正文写一条讨论，返回记录编号。
  Future<String> seedConversation(
    WidgetTester tester,
    List<(MessageRole, String)> rows,
  ) async {
    return (await tester.runAsync(() async {
      final conversations = scope!.testing.conversations;
      final id = await conversations.create(title: '讨论内查找');
      for (final (role, content) in rows) {
        await conversations.append(id, role: role, content: content);
      }
      return id;
    }))!;
  }

  Future<void> openDiscussion(
    WidgetTester tester,
    String id, {
    String? initialMessageId,
    DiscussionMatch? initialMatch,
  }) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(
          conversationId: id,
          initialMessageId: initialMessageId,
          initialMatch: initialMatch,
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> openSearch(WidgetTester tester) async {
    // 查找只在更多菜单里有入口，上下文条不再重复一枚“查找”胶囊。
    await tester.tap(discussionMoreMenu());
    await settle(tester);
    await tester.tap(find.text('查找讨论'));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('discussion-search-field')),
      findsOneWidget,
    );
  }

  Future<void> typeQuery(WidgetTester tester, String query) async {
    await tester.enterText(
      find.byKey(const ValueKey('discussion-search-field')),
      query,
    );
    await tester.pump();
  }

  /// 当前带高亮的那一条消息；正常情况下最多一条。
  List<DiscussionMessage> highlighted(WidgetTester tester) => tester
      .widgetList<DiscussionMessage>(find.byType(DiscussionMessage))
      .where((message) => message.highlighted)
      .toList(growable: false);

  // 记录重建过的消息，连同只出现一帧的中间内容。按正文去重，不以耗时作断言。
  Future<Set<String>> builtDuring(Future<void> Function() action) async {
    final built = <String>{};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, initial) {
      previous?.call(element, initial);
      final widget = element.widget;
      if (widget is DiscussionMessage) built.add(widget.message.content);
    };
    try {
      await action();
      return built;
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
  }

  BuddyTimelineAdapter timeline(WidgetTester tester) =>
      tester.widget<BuddyTimeline>(find.byType(BuddyTimeline)).adapter;

  double listOffset(WidgetTester tester) => timeline(tester).controller!.offset;

  List<ChatMessage> shown(WidgetTester tester) =>
      timeline(tester).entries
          .whereType<BuddyMessageEntry>()
          .map((entry) => entry.message)
          .toList();

  group('讨论内查找规则', () {
    ChatMessage message(String id, MessageRole role, String content) =>
        ChatMessage(
          id: id,
          conversationId: 'conv-1',
          role: role,
          content: content,
        );

    test('一条消息算一处，用户与搭子的消息参与，空查询没有命中', () {
      final messages = [
        message('1', MessageRole.user, '这里的 Apple 很甜。'),
        message('2', MessageRole.assistant, '回答里也提到 apple。'),
        message('3', MessageRole.user, '没有关键词。'),
        message('4', MessageRole.unknown, '其他角色不参与查找。'),
      ];

      final hits = searchDiscussionMessages(messages, 'apple');
      expect(hits.map((item) => item.id), ['1', '2']);
      expect(searchDiscussionMessages(messages, '  '), isEmpty);
      expect(searchDiscussionMessages(messages, '系统行'), isEmpty);
    });
  });

  testWidgets('窄屏查找从加载到无结果、失败和重试时保留输入框与关闭按钮位置', (tester) async {
    tester.view.physicalSize = const Size(320, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    var retried = 0;
    controller.text = '苹果' * 100;
    Future<void> render({bool loading = false, String? failure}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: zhixinTheme,
          builder: (context, child) =>
              forui.FTheme(data: zhixinForuiTheme, child: child!),
          home: Scaffold(
            body: DiscussionSearchBar(
              controller: controller,
              focusNode: focus,
              query: controller.text,
              matchCount: 0,
              matchIndex: -1,
              loading: loading,
              failure: failure,
              onSubmitted: (_) {},
              onPrevious: () {},
              onNext: () {},
              onRetry: () => retried++,
              onClose: () {},
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
    }

    final field = find.byKey(const ValueKey('discussion-search-field'));
    final close = find.byKey(const ValueKey('discussion-search-close'));
    await render(loading: true);
    final fieldRect = tester.getRect(field);
    final closeRect = tester.getRect(close);
    await render();
    expect(tester.getRect(field), fieldRect);
    expect(tester.getRect(close), closeRect);
    await render(failure: '查找没有完成；讨论与已经显示的消息没有改动。');
    expect(tester.getRect(field), fieldRect);
    expect(tester.getRect(close), closeRect);
    expect(find.text('查找没有完成；讨论与已经显示的消息没有改动。'), findsOneWidget);
    final errorText = find.text('查找没有完成；讨论与已经显示的消息没有改动。');
    expect(tester.getSize(errorText).height, greaterThan(24));
    await render(failure: '查找没有完成，保留原有消息。' * 12);
    expect(tester.getRect(close), closeRect);
    expect(tester.getRect(field), fieldRect);
    expect(find.byKey(const ValueKey('discussion-search-count')), findsNothing);
    await tester.tap(find.text('重试'));
    expect(retried, 1);
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);
  });

  testWidgets('多消息里显示命中数与当前位置，当前一条带高亮', (tester) async {
    await openApp(tester);
    final id = await seedConversation(tester, const [
      (MessageRole.user, '第一行：这里的苹果很甜。'),
      (MessageRole.assistant, '回答里也提到苹果。'),
      (MessageRole.user, '第二条消息没有关键词。'),
      (MessageRole.assistant, '再补一句，苹果是一种水果。'),
      (MessageRole.user, '第三条，苹果又出现了。'),
    ]);
    await openDiscussion(tester, id);
    await waitFor(
      tester,
      find.textContaining('第一行：这里的苹果很甜。', findRichText: true),
      rounds: 480,
    );

    await openSearch(tester);
    await typeQuery(tester, '苹果');
    await waitFor(tester, find.text('第 1 处 / 共 4 处'), rounds: 480);

    final hits = highlighted(tester);
    expect(hits, hasLength(1));
    expect(hits.single.message.content, '第一行：这里的苹果很甜。');
    // 在讨论里主动发起的查找，系统返回先回到这条讨论。
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byKey(const ValueKey('discussion-search-field')), findsNothing);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(highlighted(tester), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('上一处与下一处逐条跳转，旧的高亮随之消失', (tester) async {
    await openApp(tester);
    final id = await seedConversation(tester, const [
      (MessageRole.user, '第一行：这里的苹果很甜。'),
      (MessageRole.assistant, '回答里也提到苹果。'),
      (MessageRole.user, '第二条消息没有关键词。'),
      (MessageRole.assistant, '再补一句，苹果是一种水果。'),
      (MessageRole.user, '第三条，苹果又出现了。'),
    ]);
    await openDiscussion(tester, id);
    await waitFor(
      tester,
      find.textContaining('第一行：这里的苹果很甜。', findRichText: true),
      rounds: 480,
    );
    await openSearch(tester);
    await typeQuery(tester, '苹果');
    await waitFor(tester, find.text('第 1 处 / 共 4 处'), rounds: 480);
    await settle(tester);

    final first = highlighted(tester).single.message;
    Map<String, DiscussionMessage> visibleMessages() => {
      for (final item in tester.widgetList<DiscussionMessage>(
        find.byType(DiscussionMessage),
      ))
        item.message.id: item,
    };
    final before = visibleMessages();
    expect(before, hasLength(5));

    await tester.tap(find.byKey(const ValueKey('discussion-search-next')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第 2 处 / 共 4 处'), findsOneWidget);
    final second = highlighted(tester);
    expect(second, hasLength(1));
    expect(second.single.message.content, '回答里也提到苹果。');
    expect(second.single.message.id, isNot(first.id));
    final after = visibleMessages();
    expect(
      [
        for (final id in before.keys)
          if (!identical(before[id], after[id])) before[id]!.message.content,
      ],
      unorderedEquals([first.content, second.single.message.content]),
      reason: '只切换命中时，其他已排版的正文应原样保留。',
    );

    await tester.tap(find.byKey(const ValueKey('discussion-search-next')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第 3 处 / 共 4 处'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discussion-search-previous')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第 2 处 / 共 4 处'), findsOneWidget);
    expect(highlighted(tester), hasLength(1));
    expect(highlighted(tester).single.message.id, second.single.message.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空查询与没有命中分别给出说明', (tester) async {
    await openApp(tester);
    final id = await seedConversation(tester, const [
      (MessageRole.user, '第一条消息里有苹果。'),
      (MessageRole.assistant, '回答只有别的内容。'),
    ]);
    await openDiscussion(tester, id);
    await waitFor(
      tester,
      find.textContaining('第一条消息里有苹果。', findRichText: true),
      rounds: 480,
    );

    await openSearch(tester);
    expect(find.text('在这条讨论里查找'), findsOneWidget);
    expect(find.byKey(const ValueKey('discussion-search-empty')), findsNothing);
    expect(find.byKey(const ValueKey('discussion-search-count')), findsNothing);

    await typeQuery(tester, '不存在的词');
    await waitFor(tester, find.text('没有找到匹配的消息'), rounds: 480);
    expect(find.byKey(const ValueKey('discussion-search-count')), findsNothing);
    expect(highlighted(tester), isEmpty);

    await typeQuery(tester, '');
    for (
      var i = 0;
      i < 50 && find.text('没有找到匹配的消息').evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('没有找到匹配的消息'), findsNothing);
    expect(find.text('在这条讨论里查找'), findsOneWidget);
    expect(find.byKey(const ValueKey('discussion-search-empty')), findsNothing);
    expect(find.byKey(const ValueKey('discussion-search-count')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有翻到的更早消息也在查找范围里', (tester) async {
    await openApp(tester);
    final id = await seedConversation(tester, [
      (MessageRole.user, '最早的一条：查找用的词只在最早这一条里。'),
      for (var index = 1; index <= 51; index++)
        (
          index.isEven ? MessageRole.assistant : MessageRole.user,
          '第 $index 条消息用来占满最近一页。',
        ),
    ]);
    await openDiscussion(tester, id);
    // 第一页只给最近 50 条，最早这条还没有显示在页面上。
    await waitFor(
      tester,
      find.textContaining('第 51 条消息用来占满最近一页。', findRichText: true),
      rounds: 480,
    );
    expect(find.textContaining('最早的一条', findRichText: true), findsNothing);

    await openSearch(tester);
    await typeQuery(tester, '最早这一条');
    await waitFor(tester, find.text('第 1 处 / 共 1 处'), rounds: 480);
    // 目标在屏幕外时，先建出定位键再滚到它：等它进入可见区域才带高亮。
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) => widget is DiscussionMessage && widget.highlighted,
      ),
      rounds: 480,
    );
    expect(highlighted(tester).single.message.content, contains('最早这一条'));
    expect(shown(tester), hasLength(52));
    await typeQuery(tester, '');
    await settle(tester);
    expect(shown(tester), hasLength(50));
    await typeQuery(tester, '最早这一条');
    await waitFor(tester, find.text('第 1 处 / 共 1 处'));
    expect(shown(tester), hasLength(52));
    await tester.tap(find.byKey(const ValueKey('discussion-search-close')));
    await settle(tester);
    expect(shown(tester), hasLength(50));
    expect(timeline(tester).hasOlder, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('查找跨过多屏长回答，前后两句短提问都能在输入条上方直接读到', (tester) async {
    await openApp(tester, size: const Size(390, 800));
    final id = await seedConversation(tester, [
      for (var i = 0; i < 68; i++)
        if (i == 35)
          (MessageRole.assistant, '从单位换算开始，分步验证下列计算。' * 180)
        else if (i == 19 || i == 49)
          (MessageRole.user, '算到第 $i 步，量纲对吗？')
        else
          (MessageRole.user, '继续第 $i 步。'),
    ]);
    await openDiscussion(tester, id);
    await openSearch(tester);
    await typeQuery(tester, '量纲');
    await waitFor(tester, find.text('第 1 处 / 共 2 处'));
    Future<void> check(int step) async {
      await settle(tester);
      final target = find.byWidgetPredicate(
        (w) =>
            w is DiscussionMessage &&
            w.highlighted &&
            w.message.content == '算到第 $step 步，量纲对吗？',
      );
      expect(target, findsOneWidget);
      expect(tester.getCenter(target).dy, inInclusiveRange(100, 700));
    }

    await check(19);
    final forward = await builtDuring(() async {
      await tester.tap(find.byKey(const ValueKey('discussion-search-next')));
      await check(49);
    });
    expect(forward.length, lessThan(30));
    expect(forward, isNot(contains('继续第 33 步。')));
    expect(forward.any((s) => s.startsWith('从单位换算开始')), isFalse);
    final back = await builtDuring(() async {
      await tester.tap(
        find.byKey(const ValueKey('discussion-search-previous')),
      );
      await check(19);
    });
    expect(back.length, lessThan(30));
    expect(back, isNot(contains('继续第 37 步。')));

    // 向两边翻阅时顺序不变，跳转中省略排版的长回答仍能读到。
    Finder message(String prefix) => find.byWidgetPredicate(
      (w) => w is DiscussionMessage && w.message.content.startsWith(prefix),
    );
    final center = tester.getCenter(message('算到第 19 步')).dy;
    expect(tester.getCenter(message('继续第 18 步。')).dy, lessThan(center));
    expect(tester.getCenter(message('继续第 20 步。')).dy, greaterThan(center));
    final long = message('从单位换算开始');
    final list = find.byType(BuddyTimeline);
    for (var i = 0; i < 6 && long.evaluate().isEmpty; i++) {
      await tester.drag(list, const Offset(0, -255));
      await settle(tester);
    }
    expect(long, findsOneWidget);
    expect(
      tester.getSize(long).height,
      greaterThan(tester.getSize(list).height),
    );
    await tester.tap(find.bySemanticsLabel('回到底部'));
    await settle(tester);
    expect(message('继续第 67 步。').hitTestable(), findsOneWidget);
    expect(find.bySemanticsLabel('回到底部'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('discussion-search-next')));
    await check(49);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭学习库查找就地阅读，再临时查词能回到这段原文', (tester) async {
    await openApp(tester, size: const Size(390, 800));
    final id = await seedConversation(tester, [
      for (var i = 0; i < 82; i++)
        if (i == 18 || i == 65)
          (MessageRole.user, '第 $i 步的阻力方向对吗？')
        else if (i == 41)
          (MessageRole.assistant, '逐步分析受力情况。' * 260)
        else
          (MessageRole.user, '计算第 $i 步。'),
    ]);
    final messages = (await tester.runAsync(
      () => scope!.testing.conversations.messages(id),
    ))!;
    final anchor = messages[18].id;
    final target = find.byWidgetPredicate(
      (w) => w is DiscussionMessage && w.message.id == anchor && w.highlighted,
    );
    final opened = await builtDuring(() async {
      await openDiscussion(
        tester,
        id,
        initialMessageId: anchor,
        initialMatch: (text: '阻力', multiple: true),
      );
      await waitFor(tester, target);
      await settle(tester);
    });
    expect(target.hitTestable(), findsOneWidget);
    expect(opened, isNot(contains(messages.last.content)));
    final closed = await builtDuring(() async {
      await tester.tap(find.byKey(const ValueKey('discussion-search-close')));
      await settle(tester);
    });
    expect(target.hitTestable(), findsOneWidget);
    expect(closed, isNot(contains(messages[41].content)));
    expect(closed, isNot(contains(messages.last.content)));
    await tester.drag(find.byType(BuddyTimeline), const Offset(0, -95));
    await settle(tester);
    final reading = tester.getCenter(target).dy;
    await openSearch(tester);
    await typeQuery(tester, '计算第 72 步');
    await waitFor(tester, find.text('第 1 处 / 共 1 处'));
    await settle(tester);
    expect(highlighted(tester).single.message.id, messages[72].id);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(target.hitTestable(), findsOneWidget);
    expect(tester.getCenter(target).dy, closeTo(reading, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('手动查找跟随消息删除、讨论清空和恢复，命中与正文同步', (tester) async {
    await openApp(tester);
    final id = await seedConversation(tester, const [
      (MessageRole.user, '分母要看所有人吗？'),
      (MessageRole.assistant, '分母按已知条件计算。'),
    ]);
    await openDiscussion(tester, id);
    await openSearch(tester);
    await typeQuery(tester, '分母');
    await waitFor(tester, find.text('第 1 处 / 共 2 处'));
    final repo = scope!.testing.conversations;
    final removed = shown(tester).first;
    await tester.runAsync(() => repo.deleteMessage(removed.id));
    await settle(tester);
    expect(find.text('第 1 处 / 共 1 处'), findsOneWidget);
    expect(shown(tester).single.content, '分母按已知条件计算。');
    expect(highlighted(tester).single.message.role, MessageRole.assistant);

    await tester.runAsync(() => repo.delete(id));
    await settle(tester);
    expect(shown(tester), isEmpty);
    expect(find.text('没有找到匹配的消息'), findsOneWidget);
    await tester.runAsync(() => repo.restore(id));
    await settle(tester);
    expect(find.text('第 1 处 / 共 1 处'), findsOneWidget);
    expect(shown(tester).single.content, '分母按已知条件计算。');
    expect(tester.takeException(), isNull);
  });

  testWidgets('较早消息读完时保留当前位置，同一次拖动可以继续', (tester) async {
    await openApp(tester, size: const Size(390, 700));
    final id = await seedConversation(tester, [
      for (var index = 1; index <= 55; index++)
        (MessageRole.user, '第 $index 条'),
    ]);
    await openDiscussion(tester, id);
    await waitFor(tester, find.text('第 55 条', findRichText: true));
    final drag = await tester.startGesture(
      tester.getCenter(find.byType(BuddyTimeline)),
    );
    await drag.moveBy(const Offset(0, 30));
    await drag.moveBy(const Offset(0, 60));
    await tester.pump();
    final before = listOffset(tester);
    expect(before, greaterThan(0));

    await tester.runAsync(() => timeline(tester).loadOlder());
    await settle(tester);
    expect(shown(tester), hasLength(55));
    expect(listOffset(tester), before);
    await drag.moveBy(const Offset(0, 40));
    await tester.pump();
    expect(listOffset(tester), before + 40);
    await drag.up();
  });

  testWidgets('翻到早页后新消息不挤掉中间一条，删去早页原话不会再显示', (tester) async {
    await openApp(tester);
    final id = await seedConversation(tester, [
      for (var index = 1; index <= 55; index++)
        (MessageRole.user, '第 $index 条'),
    ]);
    await openDiscussion(tester, id);
    await waitFor(tester, find.text('第 55 条', findRichText: true));
    expect(shown(tester), hasLength(50));
    expect(timeline(tester).hasOlder, isTrue);
    await tester.runAsync(() => timeline(tester).loadOlder());
    await settle(tester);
    expect(shown(tester), hasLength(55));
    final repo = scope!.testing.conversations;
    final first = shown(tester).first;
    await tester.runAsync(() async {
      await repo.append(id, role: MessageRole.user, content: '第 56 条');
      await repo.deleteMessage(first.id);
    });
    await settle(tester);
    expect(shown(tester).map((message) => message.content), [
      for (var index = 2; index <= 56; index++) '第 $index 条',
    ]);
    expect(timeline(tester).hasOlder, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手动查找关闭后只订阅先前展开的区间，继续翻页仍能读完整段', (tester) async {
    await openApp(tester);
    final id = await seedConversation(tester, [
      for (var index = 1; index <= 110; index++)
        (MessageRole.user, '历史第 $index 条'),
    ]);
    await openDiscussion(tester, id);
    await waitFor(tester, find.text('历史第 110 条', findRichText: true));
    await tester.runAsync(() => timeline(tester).loadOlder());
    await settle(tester);
    expect(shown(tester).first.content, '历史第 11 条');
    await openSearch(tester);
    await typeQuery(tester, '历史第 1 条');
    await waitFor(tester, find.text('第 1 处 / 共 1 处'));
    expect(shown(tester), hasLength(110));
    await tester.tap(find.byKey(const ValueKey('discussion-search-close')));
    await settle(tester);
    expect(shown(tester), hasLength(100));
    await tester.runAsync(
      () => scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '历史第 111 条',
      ),
    );
    await settle(tester);
    expect(shown(tester).map((m) => m.content), [
      for (var index = 11; index <= 111; index++) '历史第 $index 条',
    ]);
    expect(timeline(tester).hasOlder, isTrue);
    await tester.runAsync(() => timeline(tester).loadOlder());
    await settle(tester);
    expect(shown(tester), hasLength(111));
    expect(shown(tester).first.content, '历史第 1 条');
    expect(timeline(tester).hasOlder, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏下打开查找条不溢出，命中照常显示', (tester) async {
    await openApp(tester, size: const Size(320, 700));
    final id = await seedConversation(tester, const [
      (MessageRole.user, '窄屏里的第一条消息，带苹果。'),
      (MessageRole.assistant, '窄屏里的回答。'),
    ]);
    await openDiscussion(tester, id);
    await waitFor(
      tester,
      find.textContaining('窄屏里的第一条消息，带苹果。', findRichText: true),
      rounds: 480,
    );

    await openSearch(tester);
    await typeQuery(tester, '苹果');
    await waitFor(tester, find.text('第 1 处 / 共 1 处'), rounds: 480);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭查找后回到原来的列表与滚动位置', (tester) async {
    await openApp(tester, size: const Size(390, 700));
    final id = await seedConversation(tester, [
      (MessageRole.user, '最上面的一条：最早这条里有查找用的词。'),
      for (var index = 1; index <= 12; index++)
        (
          index.isEven ? MessageRole.assistant : MessageRole.user,
          '第 $index 条填充消息，用来把列表撑长一点。',
        ),
      (MessageRole.user, '最下面的一条，没有关键词。'),
    ]);
    await openDiscussion(tester, id);
    await waitFor(
      tester,
      find.textContaining('最下面的一条，没有关键词。', findRichText: true),
      rounds: 480,
    );

    final controller = tester
        .widget<ListView>(find.byType(ListView).first)
        .controller!;
    controller.jumpTo(160);
    await tester.pump(const Duration(milliseconds: 100));
    final before = listOffset(tester);
    expect(before, greaterThan(0));

    await openSearch(tester);
    await typeQuery(tester, '最早这条');
    await waitFor(tester, find.text('第 1 处 / 共 1 处'), rounds: 480);
    // 命中在最早一条：跳转会离开原来的位置。跳转要看消息载入之后的布局，等它真
    // 的滚开，不按固定时长猜；滚开之后再走一小段，让跳转停稳。
    await pumpUntilTrue(
      tester,
      () => (listOffset(tester) - before).abs() > 0.5,
      description: '等待列表从原来的位置滚开',
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(listOffset(tester), isNot(closeTo(before, 0.5)));
    expect(highlighted(tester).single.message.content, contains('最早这条'));

    await tester.tap(find.byKey(const ValueKey('discussion-search-close')));
    await waitForGone(
      tester,
      find.byKey(const ValueKey('discussion-search-field')),
      rounds: 480,
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(listOffset(tester), closeTo(before, 0.5));
    expect(highlighted(tester), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
