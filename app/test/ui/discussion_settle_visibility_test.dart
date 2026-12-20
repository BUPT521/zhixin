import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/features/buddy_timeline.dart';
import 'package:zhixin/ui/features/discussion_composer.dart';
import 'package:zhixin/ui/features/discussion_message.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 先流式显示一段带粗体与尾部署名的长回答，停在收尾之前等待用例放行。
///
/// 真机上键盘占住下半屏时，正式回答之后出现的题目占位卡会把整段正文顶到
/// 可视区之外；这里复现同样的视口，核对收尾后仍能看到回答正文而不是只剩复制按钮。
class _StreamingAnswerAi implements BuddyAi {
  static const answer =
      '**先乘后加**\n\n'
      '乘法是加法的简便运算，先算乘除相当于先合并同类的量，再与不同类的量叠加，'
      '这也符合运算层级由高到低的顺序。\n\n'
      '例如计算 12+3×4 时，应先算 3×4=12，再算 12+12=24；'
      '如果按从左到右先加，则会得到 60，原式表达的数量关系就改变了。\n\n'
      '这套约定让同一串算式得到一致结果，也让多项式、面积与工程公式的书写'
      '不必层层加括号。\n\n'
      '——验收';

  final Completer<void> entered = Completer<void>();
  final Completer<void> release = Completer<void>();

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
    onText?.call(answer);
    if (!entered.isCompleted) entered.complete();
    await release.future;
    return const BuddyReply(text: answer);
  }
}

/// 时间线里还在生成的那条回答。
final Finder _liveReply = find.byWidgetPredicate(
  (widget) => widget is DiscussionMessage && widget.live != null,
);

void main() {
  registerWorkspaceTests();

  testWidgets('键盘展开时回答收尾仍把正文留在可视区，而不是只露出题目卡和复制按钮', (tester) async {
    final ai = _StreamingAnswerAi();
    await openApp(tester, ai: ai, size: const Size(390, 844));

    final composer = find.descendant(
      of: find.byKey(const ValueKey('now-composer-input')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(composer, '为什么先乘除后加减？请用三行回答。');
    await tester.pump();
    // 相当于真机输入法仍展开时直接点发送，页面只剩键盘上方的可用高度。
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await tester.pump();

    for (var round = 0; round < 500 && !ai.entered.isCompleted; round++) {
      await tester.pump(const Duration(milliseconds: 20));
      await advanceAsync(
        tester,
        scope!.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
    expect(ai.entered.isCompleted, isTrue);
    for (var frame = 0; frame < 30; frame++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(_liveReply, findsOneWidget);
    final streamed = find.textContaining('乘法是加法', findRichText: true);
    expect(streamed, findsOneWidget);

    ai.release.complete();
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(_liveReply, findsNothing);

    final answer = find.byWidgetPredicate(
      (widget) =>
          widget is DiscussionMessage &&
          widget.message.role == MessageRole.assistant &&
          widget.message.content.contains('先乘后加'),
    );
    expect(answer, findsOneWidget);
    expect(find.byType(BuddyTimeline), findsOneWidget);

    // 正文而不是只有末尾复制入口需要落在时间线的可视区域中，且位于输入条上方。
    final timeline = tester.getRect(find.byType(BuddyTimeline));
    final body = tester.getRect(
      find.textContaining('乘法是加法', findRichText: true),
    );
    final heading = tester.getRect(
      find.textContaining('先乘后加', findRichText: true),
    );
    final composerRect = tester.getRect(find.byType(DiscussionComposer));
    expect(heading.top, greaterThanOrEqualTo(timeline.top));
    expect(body.bottom, lessThanOrEqualTo(composerRect.top));
    expect(body.top, greaterThanOrEqualTo(timeline.top));
    expect(tester.takeException(), isNull);
  });
}
