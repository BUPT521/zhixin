import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 可以控制首读失败与整段查找的返回时机，普通分页仍走实际的订阅。
class _FlakyWatchDiscussion extends DiscussionService {
  _FlakyWatchDiscussion(DiscussionService inner, {required this.failFirst})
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
  final bool failFirst;
  final searches = <Completer<ConversationView>>[];

  @override
  Stream<ConversationView> watchConversation(
    String id, {
    int? expandedLimit,
    String? throughMessageId,
    bool searchHistory = false,
  }) {
    watches++;
    if (failFirst && watches == 1) {
      return Stream<ConversationView>.error(StateError('测试注入：读取讨论失败'));
    }
    if (searchHistory) {
      final read = Completer<ConversationView>();
      searches.add(read);
      return Stream.fromFuture(read.future);
    }
    return super.watchConversation(
      id,
      expandedLimit: expandedLimit,
      throughMessageId: throughMessageId,
      searchHistory: searchHistory,
    );
  }
}

void main() {
  registerWorkspaceTests();

  Future<(_FlakyWatchDiscussion, String)> openWithFake(
    WidgetTester tester, {
    required bool failFirst,
  }) async {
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
    final fake = _FlakyWatchDiscussion(
      current.chat.discussion,
      failFirst: failFirst,
    );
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
    return (fake, conversationId);
  }

  testWidgets('读取讨论失败时写明保留状态，重试之后读回已经保存的消息', (tester) async {
    final (fake, _) = await openWithFake(tester, failFirst: true);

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

  testWidgets('输入后才订阅完整讨论，连续输入共用一次，关闭后迟到的结果不进入下次查找', (tester) async {
    final (fake, id) = await openWithFake(tester, failFirst: false);
    await waitFor(tester, find.text('先保存下来的问题'));
    final result = (await tester.runAsync(() => fake.conversationView(id)))!;
    final field = find.byKey(const ValueKey('discussion-search-field'));
    Future<void> open() async {
      await tester.tap(discussionMoreMenu());
      await settle(tester);
      await tester.tap(find.text('查找讨论'));
      await settle(tester);
    }

    await open();
    expect(fake.searches, isEmpty);
    for (final word in ['先', '保存', '问题']) {
      await tester.enterText(field, word);
      await tester.pump();
    }
    expect(fake.searches, hasLength(1));
    await tester.tap(find.byKey(const ValueKey('discussion-search-close')));
    await settle(tester);
    await open();
    await tester.enterText(field, '问题');
    await tester.pump();
    expect(fake.searches, hasLength(2));
    fake.searches.first.complete(result);
    await settle(tester);
    expect(find.text('第 1 处 / 共 1 处'), findsNothing);
    fake.searches.last.completeError(StateError('测试注入：整段查找失败'));
    await waitFor(tester, find.text('重试'));
    expect(find.text('先保存下来的问题'), findsWidgets);
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(fake.searches, hasLength(3));
    fake.searches.last.complete(result);
    await waitFor(tester, find.text('第 1 处 / 共 1 处'));
    await tester.enterText(field, '');
    await settle(tester);
    expect(fake.watches, 7); // 首屏，三次查找，关闭、失败与清空时各恢复一次分页。
    expect(tester.takeException(), isNull);
  });
}
