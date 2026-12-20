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

    expect(find.text('建议记住'), findsOneWidget);
    expect(find.text('待确认'), findsOneWidget);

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
}
