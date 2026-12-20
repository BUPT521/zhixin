import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show MaterialPageRoute;
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/shared/streaming_markdown.dart';

import 'workspace_support.dart';

/// 先把这一轮帮助的正文流式交给页面，停到用例放行后才结束。
class _HeldHelpAi implements BuddyAi {
  _HeldHelpAi(this.replies)
    : entered = List.generate(replies.length, (_) => Completer<void>()),
      release = List.generate(replies.length, (_) => Completer<void>());

  final List<String> replies;
  final List<Completer<void>> entered;
  final List<Completer<void>> release;
  var calls = 0;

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
    final index = calls++;
    final answer = replies[index];
    onText?.call(answer);
    entered[index].complete();
    await release[index].future;
    return BuddyReply(text: answer);
  }
}

Future<void> _openLearning(
  WidgetTester tester, {
  required BuddyAi ai,
  required String stem,
}) async {
  await openApp(tester, ai: ai, size: const Size(390, 1400));
  final questionId = (await tester.runAsync(
    () => scope!.chat.learning.capture(stem: stem),
  ))!;
  final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
  navigator.push(
    MaterialPageRoute<void>(
      builder: (_) => LearningPage(questionId: questionId),
    ),
  );
  await settle(tester);
}

/// 等界面出现目标控件：帮助的保存、读取与收尾窗口有真实异步，不能只靠
/// pumpAndSettle；流式期间页面上还有转圈，也不能等所有动画结束。
Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var round = 0; round < 240; round++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
  }
}

Finder _bodyOf(Finder text) =>
    find.ancestor(of: text, matching: find.byType(StreamingMarkdownBody));

void main() {
  registerWorkspaceTests();

  testWidgets('提示卡收尾沿用生成中的正文与已排好的段落，旧提示留在原位', (tester) async {
    const first = '第一步先找等量关系。\n\n把两边的同类项合并，再把系数化成一。';
    const second = '第二步代入原式验算。\n\n两边结果相同，说明这个解满足原方程。';
    final ai = _HeldHelpAi([first, second]);
    await _openLearning(tester, ai: ai, stem: '提示卡收尾原地落定');

    final firstLead = find.text('第一步先找等量关系。', findRichText: true);
    final firstTail = find.text('把两边的同类项合并，再把系数化成一。', findRichText: true);

    await tester.tap(find.text('要提示 L1'));
    await tester.pump();
    await _waitFor(tester, firstLead);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('正在生成'), findsOneWidget);
    final firstBody = tester.state(_bodyOf(firstLead));
    final firstLeadParagraph = tester.renderObject(firstLead);
    final firstTailParagraph = tester.renderObject(firstTail);

    ai.release[0].complete();
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('正在生成'), findsNothing);
    expect(tester.state(_bodyOf(firstLead)), same(firstBody));
    expect(tester.renderObject(firstLead), same(firstLeadParagraph));
    expect(tester.renderObject(firstTail), same(firstTailParagraph));

    // 下一级还在生成时，已经交付的提示仍留在原位，正文不跟着重建。
    await tester.tap(find.text('要提示 L2'));
    await tester.pump();
    final secondLead = find.text('第二步代入原式验算。', findRichText: true);
    await _waitFor(tester, secondLead);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('正在生成'), findsOneWidget);
    expect(firstLead, findsOneWidget);
    expect(tester.state(_bodyOf(firstLead)), same(firstBody));
    expect(tester.renderObject(firstLead), same(firstLeadParagraph));
    final secondBody = tester.state(_bodyOf(secondLead));
    final secondParagraph = tester.renderObject(secondLead);

    ai.release[1].complete();
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('正在生成'), findsNothing);
    expect(find.byKey(const ValueKey('learning-hint-card-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-hint-card-2')), findsOneWidget);
    expect(tester.state(_bodyOf(firstLead)), same(firstBody));
    expect(tester.renderObject(firstLead), same(firstLeadParagraph));
    expect(tester.state(_bodyOf(secondLead)), same(secondBody));
    expect(tester.renderObject(secondLead), same(secondParagraph));
    expect(tester.takeException(), isNull);
  });

  testWidgets('检查卡收尾沿用生成中的正文与已排好的段落', (tester) async {
    const answer = '先写等量关系。\n\n再解出未知数并验算。';
    final ai = _HeldHelpAi([answer]);
    await _openLearning(tester, ai: ai, stem: '检查卡收尾原地落定');

    await tester.enterText(
      find
          .descendant(of: find.byType(LearningPage), matching: editableFields())
          .first,
      '第一行写条件\n第二行写结论',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-check-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('confirm-check-line')));
    await tester.pump();

    final lead = find.text('先写等量关系。', findRichText: true);
    final tail = find.text('再解出未知数并验算。', findRichText: true);
    await _waitFor(tester, lead);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('正在检查'), findsOneWidget);
    final body = tester.state(_bodyOf(lead));
    final leadParagraph = tester.renderObject(lead);
    final tailParagraph = tester.renderObject(tail);

    ai.release[0].complete();
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('正在检查'), findsNothing);
    expect(find.text('检查第 2 行'), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-check-card')), findsOneWidget);
    expect(tester.state(_bodyOf(lead)), same(body));
    expect(tester.renderObject(lead), same(leadParagraph));
    expect(tester.renderObject(tail), same(tailParagraph));
    expect(tester.takeException(), isNull);
  });
}
