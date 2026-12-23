import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 发送这条消息失败的两种位置：问题还没有写进记录时保留输入，写进记录之后
/// 保留问题并把恢复入口交给“重试这次回答”。
class _FailingDiscussion extends DiscussionService {
  _FailingDiscussion(DiscussionService inner)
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

  /// 已经写入记录的问题由这个开关决定：真时先落库再失败，假时一进就失败。
  bool saveBeforeFailing = false;

  @override
  Future<ChatResult> reply({
    String? conversationId,
    String text = '',
    List<String> imagePaths = const [],
    bool repeatLast = false,
    String? materialId,
    int? pageNo,
    String? goalId,
    List<Tag> tags = const [],
    String? questionId,
    String? attemptId,
    Set<String> broughtIdentities = const {},
    void Function(ChatMessage message)? onUserMessage,
    void Function(String text)? onPartial,
    LlmCancelToken? cancelToken,
  }) async {
    if (!saveBeforeFailing) throw StateError('测试注入：发送没有完成');
    final id = conversationId ?? await conversations.create(title: text.trim());
    final message = await conversations.append(
      id,
      role: MessageRole.user,
      content: text.trim(),
    );
    onUserMessage?.call(message);
    throw StateError('测试注入：回答没有完成');
  }
}

void main() {
  registerWorkspaceTests();

  Future<void> replaceDiscussion(
    WidgetTester tester,
    _FailingDiscussion fake,
  ) async {
    final current = scope!.services;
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
  }

  Future<void> openNewDiscussion(WidgetTester tester) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => const DiscussionPage(startNew: true),
      ),
    );
    await settle(tester);
  }

  Finder composerField() => find.descendant(
    of: find.byType(DiscussionPage),
    matching: find.byWidgetPredicate(
      (widget) => widget is EditableText && !widget.readOnly,
    ),
  );

  testWidgets('问题没有写进记录就失败时保留输入，提示里不提供重试这次回答', (tester) async {
    await openApp(tester);
    final fake = _FailingDiscussion(scope!.chat.discussion);
    await replaceDiscussion(tester, fake);
    await openNewDiscussion(tester);
    await tester.enterText(composerField(), '这一问会失败');
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(tester, find.textContaining('发送这条消息没有完成'));
    await settle(tester);

    expect(find.textContaining('输入的文字和图片还在页面上'), findsOneWidget);
    expect(find.text('重试这次回答'), findsNothing, reason: '问题没保存，重试无从接续');
    expect(
      tester.widget<EditableText>(composerField()).controller.text,
      '这一问会失败',
    );
    // 没有写进记录，也就没有新讨论；发送按钮回到可点状态。
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records, hasLength(0), reason: '问题没有写进记录');
    expect(find.bySemanticsLabel('发送'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本页提问还没写进讨论就失败，返回材料仍可编辑原问题', (tester) async {
    await openApp(tester);
    await replaceDiscussion(tester, _FailingDiscussion(scope!.chat.discussion));
    final id = await tester.runAsync(() async {
      final service = scope!.library.material;
      final id = await service.create(title: '函数');
      await service.addPage(materialId: id, pageNo: 1, content: '导数的定义');
      return id;
    });
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => MaterialDetailPage(materialId: id!),
          ),
        );
    await waitFor(tester, find.text('就这一页提问'));
    await settle(tester);
    await tester.tap(find.text('就这一页提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final field = find.descendant(
      of: find.byKey(const ValueKey('material-ask-panel')),
      matching: find.byType(EditableText),
    );
    const question = '这里为什么要取极限？';
    await tester.enterText(field, question);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(tester, find.textContaining('发送这条消息没有完成'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(tester.widget<EditableText>(field).controller.text, question);
    expect(tester.takeException(), isNull);
  });

  testWidgets('问题已经写进记录后回答失败，重试入口带用户去登录', (tester) async {
    await openApp(tester);
    final fake = _FailingDiscussion(scope!.chat.discussion)
      ..saveBeforeFailing = true;
    await replaceDiscussion(tester, fake);
    await openNewDiscussion(tester);
    await tester.enterText(composerField(), '这一问会存下来');
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(tester, find.textContaining('发送这条消息没有完成'));
    await settle(tester);

    // 问题已经落库并显示，输入框随发送清空，失败说明指出可以重试这次回答。
    expect(find.textContaining('问题已经保存在这条讨论里'), findsOneWidget);
    expect(find.text('这一问会存下来'), findsWidgets);
    expect(
      tester.widget<EditableText>(composerField()).controller.text,
      isEmpty,
    );
    final retry = find.text('重试这次回答');
    expect(retry, findsOneWidget);

    // 没有登录时不重复请求，先去账号页；回来之后输入区仍可用。
    await tester.tap(retry);
    await settle(tester);
    expect(find.byType(AccountPage), findsOneWidget);
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
