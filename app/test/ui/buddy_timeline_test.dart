import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/application/memory_view.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/buddy_timeline.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/markdown_text.dart'
    show StreamingWaitingIndicator;
import 'package:zhixin/ui/shared/streaming_markdown.dart';

MemoryItemView memory({
  MemoryCardStatus status = MemoryCardStatus.pending,
  String? receiptId,
}) {
  return MemoryItemView.message(
    messageId: 'msg-1',
    draft: MemoryDraft(
      id: 'memory-1',
      isPinned: true,
      content: '讲解概率时先用具体例子。',
      source: MemorySource.inferred,
      status: status,
      receiptId: receiptId,
    ),
  );
}

ChatMessage message({String content = '条件概率怎么算？'}) {
  return ChatMessage(
    id: 'msg-1',
    conversationId: 'conv-1',
    role: MessageRole.user,
    content: content,
  );
}

class FakeTimeline extends BuddyTimelineAdapter {
  FakeTimeline(
    this.entries, {
    this.scrollable = false,
    this.hasOlder = false,
    this.emptyState,
    this.bottomClearance,
    this.controller,
  });

  @override
  final List<BuddyTimelineEntry> entries;
  @override
  final bool scrollable;
  @override
  final bool hasOlder;
  @override
  final Widget? emptyState;
  @override
  final ValueNotifier<double>? bottomClearance;
  @override
  final ScrollController? controller;

  var loaded = 0;
  var accepted = 0;
  var dismissed = 0;
  var undone = 0;

  @override
  Future<void> loadOlder() async => loaded++;

  @override
  String imagePath(String stored) => stored;

  @override
  void acceptMemory(MemoryItemView item) => accepted++;

  @override
  void dismissMemory(MemoryItemView item) => dismissed++;

  @override
  void undoMemory(MemoryItemView item) => undone++;
}

Widget wrap(Widget child, {bool scrollable = false}) {
  return MaterialApp(
    theme: zhixinTheme,
    builder: (context, child) =>
        forui.FTheme(data: zhixinForuiTheme, child: child!),
    home: Scaffold(
      // 倒序时间线自己就是滚动区，另外两条路径放在可滚动的测试宿主里。
      body: scrollable ? child : SingleChildScrollView(child: child),
    ),
  );
}

/// 一段文字当前的透明度。
double _opacityOf(WidgetTester tester, Finder finder) => tester
    .widget<FadeTransition>(
      find.ancestor(of: finder, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

ChatMessage reply(String id, String content) => ChatMessage(
  id: id,
  conversationId: 'conv-1',
  role: MessageRole.assistant,
  content: content,
);

void main() {
  testWidgets('输入条高度连续变化时保留已有消息，只调整倒序列表底部留白', (tester) async {
    final clearance = ValueNotifier(76.0);
    addTearDown(clearance.dispose);
    final timeline = FakeTimeline(
      [BuddyMessageEntry(message: reply('answer', '**第一段**\n\n第二段'))],
      scrollable: true,
      bottomClearance: clearance,
    );
    await tester.pumpWidget(
      wrap(BuddyTimeline(adapter: timeline), scrollable: true),
    );
    final finder = find.byType(DiscussionMessage);
    final original = tester.widget<DiscussionMessage>(finder);
    final bottom = tester.getBottomLeft(finder).dy;
    for (final height in [90.0, 120.0, 76.0]) {
      clearance.value = height;
      await tester.pump();
      expect(tester.widget<DiscussionMessage>(finder), same(original));
      expect(
        tester.getBottomLeft(finder).dy,
        closeTo(bottom + 76 - height, 0.1),
      );
    }
  });

  testWidgets('待确认的记忆卡片沿用共用的确认与忽略操作', (tester) async {
    final timeline = FakeTimeline([BuddyMemoryEntry(memory())]);
    await tester.pumpWidget(wrap(BuddyTimeline(adapter: timeline)));

    expect(find.byKey(const ValueKey('memory-compact-strip')), findsOneWidget);
    expect(find.text('讲解概率时先用具体例子。'), findsOneWidget);

    await tester.tap(find.text('记下'));
    expect(timeline.accepted, 1);
    await tester.tap(find.text('不记'));
    expect(timeline.dismissed, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('已记下的记忆卡片可以撤销', (tester) async {
    final timeline = FakeTimeline([
      BuddyMemoryEntry(
        memory(status: MemoryCardStatus.accepted, receiptId: 'r9'),
      ),
    ]);
    await tester.pumpWidget(wrap(BuddyTimeline(adapter: timeline)));

    expect(find.textContaining('已记下：'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    expect(timeline.undone, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('失败说明与恢复入口排在记忆卡片之后', (tester) async {
    var retried = 0;
    final timeline = FakeTimeline([
      BuddyMemoryEntry(memory()),
      BuddyNoticeEntry(
        message: '模型调用失败，回答已经保存。',
        actions: [
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: () => retried++,
            child: const Text('重试这次回答'),
          ),
        ],
      ),
    ]);
    await tester.pumpWidget(wrap(BuddyTimeline(adapter: timeline)));

    expect(find.text('模型调用失败，回答已经保存。'), findsOneWidget);
    // 说明出现时按高度展开并淡入，等它展开再点里面的动作。
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('重试这次回答'));
    expect(retried, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('讨论的倒序时间线在顶部给出读取较早消息', (tester) async {
    final timeline = FakeTimeline(
      [BuddyMessageEntry(message: message())],
      scrollable: true,
      hasOlder: true,
    );
    await tester.pumpWidget(
      wrap(BuddyTimeline(adapter: timeline), scrollable: true),
    );

    expect(find.text('条件概率怎么算？'), findsOneWidget);
    await tester.tap(find.text('读取较早讨论'));
    expect(timeline.loaded, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('追加的消息淡入并上移，已经显示的消息不重播', (tester) async {
    final entries = <BuddyTimelineEntry>[
      BuddyMessageEntry(message: message(content: '第一条')),
    ];
    final timeline = FakeTimeline(entries, scrollable: true);
    Widget host() => wrap(BuddyTimeline(adapter: timeline), scrollable: true);

    await tester.pumpWidget(host());
    expect(_opacityOf(tester, find.text('第一条')), 1, reason: '第一次拿到的整屏内容不播进入');

    entries.add(BuddyMessageEntry(message: reply('msg-2', '第二条')));
    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 40));

    expect(_opacityOf(tester, find.text('第一条')), 1);
    expect(_opacityOf(tester, find.text('第二条')), lessThan(1));

    await tester.pumpAndSettle();
    expect(_opacityOf(tester, find.text('第二条')), 1);
  });

  testWidgets('读取更早的消息插在前面时不再播进入动画', (tester) async {
    final entries = <BuddyTimelineEntry>[
      BuddyMessageEntry(message: message(content: '较新的一条')),
    ];
    final timeline = FakeTimeline(entries, scrollable: true);
    Widget host() => wrap(BuddyTimeline(adapter: timeline), scrollable: true);

    await tester.pumpWidget(host());
    entries.insert(0, BuddyMessageEntry(message: reply('msg-0', '更早的一条')));
    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 40));

    expect(_opacityOf(tester, find.text('更早的一条')), 1);
    expect(_opacityOf(tester, find.text('较新的一条')), 1);
    await tester.pumpAndSettle();
  });

  testWidgets('帮助卡开始生成时淡入，生成完换成正文不重播', (tester) async {
    final streaming = ValueNotifier<String>('');
    addTearDown(streaming.dispose);
    final adapter = FakeTimeline([]);
    Widget help({required bool generating, String? text}) => wrap(
      BuddyTimelineEntryView(
        adapter: adapter,
        entry: BuddyHelpEntry(
          generating: generating,
          text: text,
          streaming: streaming,
        ),
      ),
    );

    await tester.pumpWidget(help(generating: true));
    await tester.pump(const Duration(milliseconds: 40));
    expect(_opacityOf(tester, find.text('搭子的帮助')), lessThan(1));

    // 生成期间转圈一直在转，不能用 pumpAndSettle 等它停。
    await tester.pump(const Duration(milliseconds: 300));
    expect(_opacityOf(tester, find.text('搭子的帮助')), 1);

    await tester.pumpWidget(help(generating: false, text: '先看定义，再看例题。'));
    await tester.pump(const Duration(milliseconds: 40));
    expect(
      _opacityOf(tester, find.text('搭子的帮助')),
      1,
      reason: '生成结束换成保存后的正文时不再从透明开始',
    );

    await tester.pumpWidget(help(generating: true));
    await tester.pump(const Duration(milliseconds: 40));
    expect(
      _opacityOf(tester, find.text('搭子的帮助')),
      lessThan(1),
      reason: '下一次求助开始生成时重新淡入',
    );
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('帮助卡在等待与生成中随阶段显示思考与查阅资料提示', (tester) async {
    final streaming = ValueNotifier<String>('');
    final phase = ValueNotifier<AnswerPhase>(AnswerPhase.thinking);
    final settling = ValueNotifier<bool>(false);
    addTearDown(streaming.dispose);
    addTearDown(phase.dispose);
    addTearDown(settling.dispose);
    final adapter = FakeTimeline([]);

    await tester.pumpWidget(
      wrap(
        BuddyTimelineEntryView(
          adapter: adapter,
          entry: BuddyHelpEntry(
            generating: true,
            streaming: streaming,
            phase: phase,
            settling: settling,
          ),
        ),
      ),
    );
    expect(find.text('正在思考'), findsOneWidget);

    phase.value = AnswerPhase.reading;
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('正在查阅资料'), findsOneWidget);

    streaming.value = '先理清条件概率的定义。';
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('先理清条件概率的定义。', findRichText: true), findsOneWidget);
    expect(find.text('正在查阅资料'), findsOneWidget);

    settling.value = true;
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('正在查阅资料'), findsNothing);
  });

  testWidgets('学习页帮助卡收尾沿用生成中的正文与已排好的段落', (tester) async {
    const answer = '第一段讲思路。\n\n第二段给结论。';
    final streaming = ValueNotifier<String>(answer);
    addTearDown(streaming.dispose);
    final adapter = FakeTimeline([]);
    Widget help({required bool generating, String? text}) => wrap(
      BuddyTimelineEntryView(
        adapter: adapter,
        entry: BuddyHelpEntry(
          generating: generating,
          text: text,
          streaming: streaming,
        ),
      ),
    );

    await tester.pumpWidget(help(generating: true));
    await tester.pump(const Duration(milliseconds: 400));
    final lead = find.text('第一段讲思路。', findRichText: true);
    final bodyFinder = find.ancestor(
      of: lead,
      matching: find.byType(StreamingMarkdownBody),
    );
    final body = tester.state(bodyFinder);
    final paragraph = tester.renderObject(lead);

    await tester.pumpWidget(help(generating: false, text: answer));
    await tester.pump();
    expect(tester.state(bodyFinder), same(body));
    expect(tester.renderObject(lead), same(paragraph));
    await tester.pumpAndSettle();
  });

  testWidgets('时间线从流式切换到正式消息时不重播整条进入并平滑显示附带动作', (tester) async {
    final streaming = ValueNotifier<String>('整理好的回答正文。');
    addTearDown(streaming.dispose);
    final entries = <BuddyTimelineEntry>[
      BuddyMessageEntry(message: message(content: '请问怎么做？')),
      BuddyStreamingEntry(streaming),
    ];
    final timeline = FakeTimeline(entries, scrollable: true);
    Widget host() => wrap(BuddyTimeline(adapter: timeline), scrollable: true);

    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 300));

    entries
      ..removeLast()
      ..add(BuddyMessageEntry(message: reply('msg-2', '整理好的回答正文。')));
    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 30));

    final settledFinder = find.ancestor(
      of: find.textContaining('整理好的回答正文。', findRichText: true),
      matching: find.byType(DiscussionMessage),
    );
    final settledWidget = tester.widget<DiscussionMessage>(settledFinder);
    expect(settledWidget.justSettled, isTrue);
    expect(_opacityOf(tester, settledFinder), 1);

    final copyFade = tester.widget<FadeTransition>(
      find.descendant(of: settledFinder, matching: find.byType(FadeTransition)),
    );
    expect(copyFade.opacity.value, lessThan(1));

    await tester.pump(const Duration(milliseconds: 300));
    expect(copyFade.opacity.value, 1);
  });

  testWidgets('流式回答收尾交给正式消息时沿用同一个正文与已排好的段落', (tester) async {
    const answer = '第一段讲思路。\n\n第二段给结论。';
    final streaming = ValueNotifier<String>(answer);
    addTearDown(streaming.dispose);
    // 已经见过的说明排在回答后面时，仍然认得出接替气泡的是哪条回答。
    const notice = BuddyNoticeEntry(message: '这次回答没有引用材料。', failed: false);
    final entries = <BuddyTimelineEntry>[
      BuddyMessageEntry(message: message(content: '请问怎么做？')),
      BuddyStreamingEntry(streaming),
      notice,
    ];
    final timeline = FakeTimeline(entries, scrollable: true);
    Widget host() => wrap(BuddyTimeline(adapter: timeline), scrollable: true);

    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 400));
    final answerBody = find.ancestor(
      of: find.text('第一段讲思路。', findRichText: true),
      matching: find.byType(StreamingMarkdownBody),
    );
    final body = tester.state(answerBody);
    final paragraph = tester.renderObject(
      find.text('第一段讲思路。', findRichText: true),
    );

    entries[1] = BuddyMessageEntry(message: reply('msg-2', answer));
    await tester.pumpWidget(host());
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(tester.state(answerBody), same(body));
    expect(
      tester.renderObject(find.text('第一段讲思路。', findRichText: true)),
      same(paragraph),
    );
    expect(
      tester
          .widget<DiscussionMessage>(
            find.ancestor(
              of: find.text('第一段讲思路。', findRichText: true),
              matching: find.byType(DiscussionMessage),
            ),
          )
          .justSettled,
      isTrue,
    );

    // 之后的重建继续用接过来的正文键，正文不会再换一份。
    await tester.pumpWidget(host());
    expect(tester.state(answerBody), same(body));
    await tester.pumpAndSettle();
  });

  testWidgets('讨论列表留住滑出视口的长回答，短消息照常回收，常驻名额有上限', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    String long(int index) =>
        '第 $index 条长回答。${'这一句用来把回答撑长，确认滑出视口之后仍然留在列表里。' * 16}';
    final entries = <BuddyTimelineEntry>[
      for (var index = 0; index < 12; index++) ...[
        BuddyMessageEntry(
          message: ChatMessage(
            id: 'u$index',
            conversationId: 'conv-1',
            role: MessageRole.user,
            content: '短问题 $index',
          ),
        ),
        BuddyMessageEntry(message: reply('a$index', long(index))),
      ],
    ];
    final timeline = FakeTimeline(
      entries,
      scrollable: true,
      controller: controller,
    );
    await tester.pumpWidget(
      wrap(BuddyTimeline(adapter: timeline), scrollable: true),
    );
    await tester.pumpAndSettle();
    Finder newest({bool skipOffstage = true}) => find.textContaining(
      '第 11 条长回答',
      findRichText: true,
      skipOffstage: skipOffstage,
    );
    expect(newest(), findsOneWidget);

    // 倒序列表的偏移越大越靠近较早的消息。
    controller.jumpTo(1600);
    await tester.pumpAndSettle();
    expect(newest(), findsNothing);
    expect(newest(skipOffstage: false), findsOneWidget);
    expect(find.text('短问题 11', skipOffstage: false), findsNothing);

    while (controller.position.pixels < controller.position.maxScrollExtent) {
      controller.jumpTo(
        (controller.position.pixels + 400).clamp(
          0,
          controller.position.maxScrollExtent,
        ),
      );
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('第 0 条长回答', findRichText: true), findsOneWidget);
    // 一路翻到最早，最先留下的那条超出名额后放回列表回收。
    expect(newest(skipOffstage: false), findsNothing);
    final mounted = find
        .textContaining('条长回答', findRichText: true, skipOffstage: false)
        .evaluate()
        .length;
    expect(mounted, lessThanOrEqualTo(10));
  });

  testWidgets('打开讨论时长回答先排最后几段，向上补齐时末段位置不动', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    String paragraph(int index) => '第 $index 段讲解，先把条件写清楚，再一步步推出结论。';
    final entries = <BuddyTimelineEntry>[
      BuddyMessageEntry(
        message: reply(
          'answer',
          [for (var index = 0; index < 60; index++) paragraph(index)]
              .join('\n\n'),
        ),
      ),
    ];
    final timeline = FakeTimeline(
      entries,
      scrollable: true,
      controller: controller,
    );
    await tester.pumpWidget(
      wrap(BuddyTimeline(adapter: timeline), scrollable: true),
    );
    final last = find.text(paragraph(59), findRichText: true);
    final first = find.text(
      paragraph(0),
      findRichText: true,
      skipOffstage: false,
    );
    expect(last, findsOneWidget);
    expect(first, findsNothing);
    final bottom = tester.getBottomLeft(last);

    var frames = 0;
    while (first.evaluate().isEmpty) {
      await tester.pump();
      frames++;
      expect(frames, lessThan(10));
    }
    expect(tester.getBottomLeft(last).dy, closeTo(bottom.dy, 0.01));
    expect(controller.position.pixels, 0);
  });

  testWidgets('帮助卡流式追加时不重建 DiscussionCard 且生成期间跳过 AnimatedSize', (
    tester,
  ) async {
    final streaming = ValueNotifier<String>('');
    addTearDown(streaming.dispose);
    final adapter = FakeTimeline([]);
    Widget help({required bool generating, String? text}) => wrap(
      BuddyTimelineEntryView(
        adapter: adapter,
        entry: BuddyHelpEntry(
          generating: generating,
          text: text,
          streaming: streaming,
        ),
      ),
    );

    await tester.pumpWidget(help(generating: true));
    await tester.pump();
    final cardFinder = find.byType(DiscussionCard);
    expect(cardFinder, findsOneWidget);
    expect(tester.widget<DiscussionCard>(cardFinder).status, isNull);
    // StreamingWaitingIndicator 内部的 AnimatedLabel 自带 AnimatedSize，
    // 这里核对的是 DiscussionCard 自身没有把等待指示包进 AnimatedSize。
    expect(
      find.ancestor(
        of: find.byType(StreamingWaitingIndicator),
        matching: find.descendant(
          of: cardFinder,
          matching: find.byType(AnimatedSize),
        ),
      ),
      findsNothing,
    );

    streaming.value = '第一句';
    await tester.pump();
    final firstNonEmptyCard = tester.widget<DiscussionCard>(cardFinder);
    expect(firstNonEmptyCard.status, '正在生成');

    streaming.value = '第一句，第二句';
    await tester.pump();
    expect(tester.widget<DiscussionCard>(cardFinder), same(firstNonEmptyCard));
    streaming.value = '第一句，第二句，第三句';
    await tester.pump();
    expect(tester.widget<DiscussionCard>(cardFinder), same(firstNonEmptyCard));

    await tester.pumpWidget(help(generating: false, text: '第一句，第二句，第三句'));
    await tester.pump();
    expect(
      find.descendant(of: cardFinder, matching: find.byType(AnimatedSize)),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
  });
}
