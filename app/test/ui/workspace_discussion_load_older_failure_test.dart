import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 读取较早一页失败的讨论服务：首读照常给最近一页，往前翻页时抛出异常。
class _FailingOlderDiscussion extends DiscussionService {
  _FailingOlderDiscussion(DiscussionService inner)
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

  @override
  Future<({List<ChatMessage> messages, bool hasOlder})> historyPage(
    String id, {
    String? beforeMessageId,
    int limit = 50,
  }) async => throw StateError('测试注入：读取较早讨论失败');
}

void main() {
  registerWorkspaceTests();

  testWidgets('翻看较早讨论失败时保留已经看到的消息，提示可以再点一次', (tester) async {
    await openApp(tester);
    final conversationId = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(title: '长讨论');
      for (var index = 0; index < 60; index++) {
        await scope!.testing.conversations.append(
          id,
          role: index.isEven ? MessageRole.user : MessageRole.assistant,
          content: '第 $index 条消息',
        );
      }
      return id;
    }))!;
    final current = scope!.services;
    final fake = _FailingOlderDiscussion(current.chat.discussion);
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
    await settle(tester);
    expect(find.text('第 59 条消息', findRichText: true), findsOneWidget);

    // 滚动到最早的一端：列表据此请求更早一页，这一页的读取在替身里失败。
    await tester.drag(find.byType(ListView), const Offset(0, 5000));
    await tester.pump(const Duration(milliseconds: 300));
    // 失败说明挂在时间线结尾（最新一条之后），翻回最新一条才能看到它。
    await tester.drag(find.byType(ListView), const Offset(0, -6000));
    await waitFor(tester, find.textContaining('读取较早讨论没有完成'));
    await settle(tester);

    expect(find.textContaining('已经看到的消息保持不变'), findsOneWidget);
    expect(find.textContaining('可以再点一次读取较早讨论'), findsOneWidget);
    expect(find.byType(forui.FCircularProgress), findsNothing);
    // 失败不丢已经显示的消息，仍停在最新一条附近。
    expect(find.text('第 59 条消息', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
