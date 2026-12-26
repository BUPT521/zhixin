import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 首读失败的讨论订阅：第一次推一条错误，重试之后按正常订阅读回消息。
class _FlakyWatchDiscussion extends DiscussionService {
  _FlakyWatchDiscussion(DiscussionService inner)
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
        assets: inner.assets,
        cache: inner.cache,
      );

  int watches = 0;

  @override
  Stream<ConversationView> watchConversation(
    String id, {
    List<ChatMessage> olderMessages = const [],
    String? throughMessageId,
    bool searchHistory = false,
  }) {
    watches++;
    if (watches == 1) {
      return Stream<ConversationView>.error(StateError('测试注入：读取讨论失败'));
    }
    return super.watchConversation(
      id,
      olderMessages: olderMessages,
      throughMessageId: throughMessageId,
      searchHistory: searchHistory,
    );
  }
}

void main() {
  registerWorkspaceTests();

  testWidgets('读取讨论失败时写明保留状态，重试之后读回已经保存的消息', (tester) async {
    await openApp(tester);
    final conversationId = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(
        title: '读取失败的讨论',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '先保存下来的问题',
      );
      return id;
    }))!;
    final current = scope!.services;
    final fake = _FlakyWatchDiscussion(current.chat.discussion);
    scope!.testing.replaceServices(
      AppServices(
        chat: ChatServices(
          discussion: fake,
          learning: current.chat.learning,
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
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(conversationId: conversationId),
          ),
        );

    // 首读失败不再停在骨架屏：说明里写清哪一步没有完成、已有内容是否还在。
    await waitFor(tester, find.textContaining('读取这条讨论没有完成'));
    await settle(tester);
    expect(find.text('读取这条讨论没有完成，请重试。'), findsOneWidget);
    expect(find.byType(forui.FCircularProgress), findsNothing);
    expect(fake.watches, 1);

    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await waitFor(tester, find.text('先保存下来的问题'));
    await settle(tester);

    // 重新订阅之后消息读回来了，失败说明与重试入口一起收起。
    expect(fake.watches, 2);
    expect(find.textContaining('读取这条讨论没有完成'), findsNothing);
    expect(find.text('先保存下来的问题'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
