import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';

import 'workspace_support.dart';

/// 回答下方的复制动作：正文写进剪贴板，按钮短暂改成已复制，两秒后回到复制；
/// 讨论与已经保存的回答都不因此改动。
void main() {
  registerWorkspaceTests();

  testWidgets('回答下的复制把正文写进剪贴板，按钮短暂显示已复制再恢复', (tester) async {
    await openApp(tester, size: const Size(390, 900));
    final copied = <String>[];
    var attempts = 0;
    final messenger = tester.binding.defaultBinaryMessenger;
    // 剪贴板是平台能力，用例只关心写进去的正文，因此在这里接住调用。
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (++attempts == 1) {
          throw PlatformException(code: 'clipboard_unavailable');
        }
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    const answer = '先乘后加，再算括号里的部分。';
    final conversationId = (await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(title: '运算顺序');
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '为什么先乘除后加减？',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.assistant,
        content: answer,
      );
      return id;
    }))!;
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(conversationId: conversationId),
          ),
        );
    await settle(tester);
    final reply = find.bySemanticsLabel('复制回答');
    final copy = find.descendant(of: reply, matching: find.text('复制'));
    final done = find.descendant(of: reply, matching: find.text('已复制'));
    expect(copy, findsOneWidget);

    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(find.text('复制失败，请重试'), findsOneWidget);
    expect(done, findsNothing);
    expect(copied, isEmpty);
    await clearToasts(tester);

    await tester.tap(copy);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(copied, [answer]);
    expect(find.text('已复制回答'), findsOneWidget, reason: '复制之后给一句短提示');
    expect(done, findsOneWidget);
    expect(copy, findsNothing);

    // 两秒之后按钮回到可再复制一次的状态。
    await tester.pump(const Duration(seconds: 2));
    expect(copy, findsOneWidget);
    expect(done, findsNothing);
    final stored = await tester.runAsync(
      () => scope!.testing.conversations.messages(conversationId),
    );
    expect(stored!.last.content, answer, reason: '复制不改动已保存的回答');
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });
}
