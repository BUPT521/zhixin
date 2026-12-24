import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/action_receipt.dart' show ReceiptState;
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import 'workspace_support.dart';

/// 按用例需要交付记忆建议或停住不回的模型替身。
class _CardAi implements BuddyAi {
  _CardAi({this.memories = const [], this.hangUntilCancelled = false});

  final List<MemoryDraft> memories;
  final bool hangUntilCancelled;
  final entered = Completer<void>();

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
    if (!entered.isCompleted) entered.complete();
    if (hangUntilCancelled) {
      // 先交付半句正文，再停住等取消：界面据此显示“正在生成”与停止生成。
      onText?.call('写到一半的提示');
      await cancelToken!.whenCancelled;
      throw const LlmException(LlmFailure.cancelled, '用户停止生成');
    }
    return BuddyReply(text: '先看这条提示', memories: memories);
  }
}

void main() {
  registerWorkspaceTests();

  Future<void> pushLearning(WidgetTester tester, Widget page) async {
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    await settle(tester);
  }

  /// 等界面出现目标控件；等不到时把当时界面上的文字列进失败信息。
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 240; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
    final texts = [
      for (final widget in tester.allWidgets.whereType<Text>())
        if (widget.data != null) widget.data!,
    ];
    fail('等待界面出现超时：$finder；当时的文字：$texts');
  }

  Future<void> waitForGone(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 240; i++) {
      if (finder.evaluate().isEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  testWidgets('求助里的记忆建议可以记下、撤销与不记', (tester) async {
    final ai = _CardAi(
      memories: const [
        MemoryDraft(content: '第 8 题在放缩处卡住'),
        MemoryDraft(content: '本周晚上只有半小时', isPinned: true),
      ],
    );
    await openApp(tester, ai: ai, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '复习记忆建议'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.byKey(const ValueKey('learning-hint-button')));
    await waitFor(tester, find.text('先看这条提示'));
    await settle(tester);
    final loaded = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(loaded.memoryItems, hasLength(2), reason: '求助返回的记忆建议要存进消息');
    // 记忆建议排在提示下面，滚动到紧凑条再操作。
    final list = find.byKey(const ValueKey('learning-scroll'));
    for (
      var i = 0;
      i < 20 &&
          find.byKey(const ValueKey('memory-compact-strip')).evaluate().isEmpty;
      i++
    ) {
      await tester.drag(list, const Offset(0, -300));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      find.byKey(const ValueKey('memory-compact-strip')),
      findsNWidgets(2),
    );

    // 记下第一条：卡片换成回执行，记忆里出现这一条。
    await tester.ensureVisible(find.text('记下').first);
    await tester.tap(find.text('记下').first);
    await waitFor(tester, find.text('已记下：第 8 题在放缩处卡住'));
    await settle(tester);
    var rows = (await tester.runAsync(() => scope!.testing.memories.list()))!;
    expect(rows.map((row) => row.content), ['第 8 题在放缩处卡住']);

    // 撤销之后记忆撤回，历史事实行保留并标明“已撤销”，撤销按钮收起。
    await tester.tap(find.text('撤销'));
    await waitFor(tester, find.byKey(const ValueKey('receipt-strip-reverted')));
    await settle(tester);
    rows = (await tester.runAsync(() => scope!.testing.memories.list()))!;
    expect(rows, isEmpty);
    expect(find.text('已记下：第 8 题在放缩处卡住'), findsOneWidget);
    expect(find.text('已撤销'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);

    // 不记只收起这一条紧凑条，不写入记忆。
    final secondCard = find.ancestor(
      of: find.text('本周晚上只有半小时'),
      matching: find.byKey(const ValueKey('memory-compact-strip')),
    );
    await tester.ensureVisible(secondCard);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: secondCard, matching: find.text('不记')),
    );
    await waitForGone(tester, find.text('本周晚上只有半小时'));
    await settle(tester);
    final afterDismiss = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(afterDismiss.memoryItems, hasLength(1));
    expect(afterDismiss.memoryItems.single.receiptState, ReceiptState.reverted);
    expect(afterDismiss.memoryItems.single.canUndo, isFalse);
    final statuses = {
      for (final item
          in afterDismiss.recentMessages.single.payload!.memoryItems)
        item.content: item.status,
    };
    expect(statuses['第 8 题在放缩处卡住'], MemoryCardStatus.accepted);
    expect(statuses['本周晚上只有半小时'], MemoryCardStatus.dismissed);
    rows = (await tester.runAsync(() => scope!.testing.memories.list()))!;
    expect(rows, isEmpty);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('停止生成保留半句正文，这次回答不计入用到提示', (tester) async {
    final ai = _CardAi(hangUntilCancelled: true);
    await openApp(tester, ai: ai, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '生成到一半停下'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.byKey(const ValueKey('learning-hint-button')));
    await waitFor(tester, find.byKey(const ValueKey('learning-stop-help')));
    expect(find.text('正在生成'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-stop-help')));
    await waitFor(tester, find.textContaining('已停止生成'));
    await settle(tester);

    expect(find.text('正在生成'), findsNothing);
    expect(find.textContaining('这次没有生成回答'), findsNothing);
    expect(find.byKey(const ValueKey('learning-stop-help')), findsNothing);
    final view = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    // 停止的这次求助不算有效交付：不记用到提示，也不写批改结论。
    expect(view.openAttempt!.usedHint, isFalse);
    expect(view.openAttempt!.submitted, isFalse);
    final message = view.recentMessages.single;
    expect(message.payload!.modelFailed, isFalse);
    expect(message.stopped, isTrue);
    expect(message.content, '写到一半的提示');
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });
}
