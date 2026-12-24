import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 生成中的回答：先交付半句正文再停住，等用户按停止；
/// 也按调用次序交付被截断的回答与完整的回答，用来走重试。
class _ScriptedAnswerAi implements BuddyAi {
  _ScriptedAnswerAi({this.hangUntilCancelled = false, this.retryGate});

  final bool hangUntilCancelled;
  final Completer<void>? retryGate;
  final entered = Completer<void>();
  int calls = 0;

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
    calls++;
    if (!entered.isCompleted) entered.complete();
    if (hangUntilCancelled) {
      // 半句正文已经显示在界面上，此时用户按停止：请求以取消收尾。
      onText?.call('写到一半的回答');
      await cancelToken!.whenCancelled;
      throw const LlmException(LlmFailure.cancelled, '用户停止生成');
    }
    if (calls == 2) await retryGate?.future;
    return calls == 1
        ? const BuddyReply(text: '先写半句回答', truncated: true)
        : const BuddyReply(text: '补全后的回答');
  }
}

/// 没有可用的模型配置：调用直接按未配置失败，重试时读不到配置也失败。
class _UnconfiguredAi implements BuddyAi {
  @override
  Future<Result<LlmConfig?>> config() async => const Success(null);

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
  }) async => throw const LlmException(LlmFailure.notConfigured, '还没有登录知新服务');
}

void main() {
  registerWorkspaceTests();

  Finder composerField() => find.descendant(
    of: find.byType(DiscussionPage),
    matching: find.byWidgetPredicate(
      (widget) => widget is EditableText && !widget.readOnly,
    ),
  );

  Future<void> sendText(WidgetTester tester, String text) async {
    await tester.enterText(composerField(), text);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
  }

  testWidgets('生成中按停止后保留提问，重试入口先带没有登录的用户去账号页', (tester) async {
    final ai = _ScriptedAnswerAi(hangUntilCancelled: true);
    await openApp(tester, ai: ai);
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => const DiscussionPage(startNew: true),
          ),
        );
    await settle(tester);

    await sendText(tester, '这一问生成到一半');
    await waitFor(tester, find.bySemanticsLabel('停止生成'));
    // 半句正文已经流式显示在界面上，这时才按停止。
    await waitFor(tester, find.textContaining('写到一半的回答', findRichText: true));
    await tester.tap(find.bySemanticsLabel('停止生成'));
    await waitFor(tester, find.textContaining('已停止生成'));
    await settle(tester);
    expect(find.textContaining('这次没有生成回答'), findsNothing);

    // 停止不算失败：问题留在讨论里，输入区回到可以继续提问的状态。
    expect(find.bySemanticsLabel('停止生成'), findsNothing);
    expect(find.bySemanticsLabel('发送'), findsOneWidget);
    expect(find.text('这一问生成到一半'), findsWidgets);
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    final id = records!.single.id;
    final history = await tester.runAsync(
      () => scope!.chat.discussion.history(id),
    );
    expect(history, hasLength(2));
    expect(history!.first.content, '这一问生成到一半');
    expect(history.last.content, '写到一半的回答');
    expect(history.last.stopped, isTrue);
    expect(history.last.payload!.modelFailed, isFalse);

    // 没有登录时“重试这次回答”先去账号页，不重复发起请求。
    final retry = find.text('重试这次回答');
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await settle(tester);
    expect(find.byType(AccountPage), findsOneWidget);
    expect(ai.calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('回答被截断后登录并重试，新回答接在原来的提问之后', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final retryGate = Completer<void>();
    final ai = _ScriptedAnswerAi(retryGate: retryGate);
    final server = FakeServer();
    await openApp(
      tester,
      ai: ai,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    final id = await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: 'retry@example.test',
        password: 'password123',
        code: '123456',
      );
      expect(await scope!.modelReady(), isTrue);
      return scope!.chat.discussion.createConversation(title: '证明等式');
    });
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(conversationId: id),
          ),
        );
    await settle(tester);

    await sendText(tester, '把这一步证明补完');
    await waitFor(tester, find.textContaining('回答被截断'));
    await settle(tester);
    expect(find.textContaining('先写半句回答'), findsWidgets);
    final retry = find.text('重试这次回答');
    expect(retry, findsOneWidget);

    await tester.tap(retry);
    try {
      await waitFor(tester, find.bySemanticsLabel('停止生成'));
      await tester.enterText(composerField(), '下一问先留在草稿里');
      await tester.pump();
      expect(find.bySemanticsLabel('发送'), findsNothing);
    } finally {
      retryGate.complete();
    }
    await waitFor(tester, find.textContaining('补全后的回答'));
    await settle(tester);
    expect(find.bySemanticsLabel('发送'), findsOneWidget);
    expect(
      tester.widget<EditableText>(composerField()).controller.text,
      '下一问先留在草稿里',
    );

    // 重试沿用原问题，新的回答接在后面，截断说明与恢复入口一起收起。
    expect(ai.calls, 2);
    expect(find.text('重试这次回答'), findsNothing);
    expect(
      find.textContaining('回答被截断'),
      findsOneWidget,
      reason: '原来那条回答仍带着截断标记',
    );
    expect(find.textContaining('补全后的回答'), findsWidgets);
    final history = await tester.runAsync(
      () => scope!.chat.discussion.history(id!),
    );
    expect(history!.map((message) => message.content), [
      '把这一步证明补完',
      '先写半句回答',
      '补全后的回答',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重试这次回答失败时保留原来的问题与回答，仍可再点一次', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    await openApp(
      tester,
      ai: _UnconfiguredAi(),
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    final id = await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: 'retry-fail@example.test',
        password: 'password123',
        code: '123456',
      );
      expect(await scope!.modelReady(), isTrue);
      return scope!.chat.discussion.createConversation(title: '没有可用的模型');
    });
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(conversationId: id),
          ),
        );
    await settle(tester);

    // 首次回答因为读不到模型配置没有生成正文，恢复入口在回答下方。
    await sendText(tester, '这一问没有模型可用');
    await waitFor(tester, find.textContaining('这次没有生成回答'));
    await settle(tester);
    final retry = find.text('重试这次回答');
    expect(retry, findsOneWidget);

    // 登录状态在，重试真的发起了；重新回答失败时原来的问题与回答都不改动。
    await tester.tap(retry);
    await waitFor(tester, find.textContaining('重新回答失败'));
    await settle(tester);
    expect(find.textContaining('原来的问题与回答没有改动'), findsOneWidget);
    expect(find.text('重试这次回答'), findsOneWidget, reason: '失败之后仍可再点一次');
    final history = await tester.runAsync(
      () => scope!.chat.discussion.history(id!),
    );
    expect(history!.map((message) => message.content), ['这一问没有模型可用', '']);
    expect(tester.takeException(), isNull);
  });
}
