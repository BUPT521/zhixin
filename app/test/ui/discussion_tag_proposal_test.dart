// 讨论页对批改建议标签的只读兜底：批改消息里的 kind=tag 提案由题目页采用或
// 忽略，从讨论页打开含这条批改的求助线程时也要看得到，且不在这里写库。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/ui/features/discussion_cards.dart' show TagProposalCard;
import 'package:zhixin/ui/features/discussion_page.dart';

import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  /// 造一条带建议标签提案的批改消息，并从讨论页打开这条讨论。
  Future<void> openTagConversation(WidgetTester tester) async {
    await openApp(tester, size: const Size(390, 900));
    final id = await tester.runAsync(() async {
      final conversation = await scope!.testing.conversations.create(
        title: '建议标签兜底',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.assistant,
        content: '批改完成，这道题可以加两个标签。',
        payload: const ChatMessagePayload(
          extras: {
            'proposals': [
              {
                'id': 'tag-1',
                'kind': 'tag',
                'status': 'pending',
                'input': {
                  'tags': ['概率', '条件概率'],
                },
              },
            ],
          },
        ),
      );
      return conversation;
    });
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: id),
      ),
    );
    await settle(tester);
  }

  testWidgets('批改消息里的建议标签在讨论页只读展示，不提供采用与忽略', (tester) async {
    await openTagConversation(tester);

    expect(find.byType(TagProposalCard), findsOneWidget);
    expect(find.text('建议标签'), findsOneWidget);
    expect(find.text('建议标签：概率、条件概率'), findsOneWidget);
    expect(find.text('在题目页确认'), findsOneWidget);
    // 只读卡片：讨论页不提供采用、忽略与撤销，也不显示需要新版本处理的灰卡。
    expect(find.text('采用'), findsNothing);
    expect(find.text('忽略'), findsNothing);
    expect(find.text('撤销'), findsNothing);
    expect(find.text('需要新版本处理'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
