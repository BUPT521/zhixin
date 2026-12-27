import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/buddy_actions.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/application/memory_view.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/buddy_timeline.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/ui_harness.dart';

/// 时间线只实现必需操作时的默认行为、各条内容的身份，以及讨论摘要的写法。
///
/// 讨论页与学习页各自实现 [BuddyTimelineAdapter] 的一部分操作；没实现的那部分
/// 走默认值，页面上不额外出现入口，也不在点按时改任何状态。
class _MinimalAdapter extends BuddyTimelineAdapter {
  @override
  final List<BuddyTimelineEntry> entries = const [];

  @override
  String imagePath(String stored) => stored;

  @override
  void acceptMemory(MemoryItemView item) {}

  @override
  void dismissMemory(MemoryItemView item) {}

  @override
  void undoMemory(MemoryItemView item) {}
}

ChatMessage message({
  String id = 'msg-1',
  MessageRole role = MessageRole.user,
  String content = '条件概率怎么算？',
  List<String> imageHashes = const [],
}) => ChatMessage(
  id: id,
  conversationId: 'conv-1',
  role: role,
  content: content,
  imageHashes: imageHashes,
);

PendingQuestionProposal proposal({
  String messageId = 'm1',
  String proposalId = 'p1',
  String stem = '求极限',
}) => PendingQuestionProposal(
  messageId: messageId,
  proposalId: proposalId,
  draft: QuestionProposalDraft(stem: stem),
);

void main() {
  test('只实现必需方法时，可选操作一律按不提供处理', () async {
    final adapter = _MinimalAdapter();
    final anchor = GlobalKey();
    final one = proposal();
    final change = const AppliedChange(receiptId: 'r1', text: '记下了这条偏好');

    expect(adapter.emptyState, isNull, reason: '没有给空态时由页面自己决定显示什么');
    expect(adapter.scrollable, isFalse);
    expect(adapter.hasOlder, isFalse);
    expect(adapter.loadingOlder, isFalse);
    await adapter.loadOlder();
    expect(adapter.controller, isNull);
    expect(adapter.highlightChanges, isNull);
    expect(adapter.highlightedMessageId, isNull);
    expect(adapter.highlightedPhrase, isNull);
    expect(adapter.messageKey('m1'), isNull);
    adapter.adoptMessageKey('m1', anchor);
    expect(adapter.revealAll, isFalse);
    expect(adapter.bottomClearance, isNull);
    adapter.openCitation(
      const Citation(
        materialId: 'mat-1',
        pageNo: 2,
        quote: '原文',
        verified: true,
      ),
    );
    expect(adapter.onSaveAsNote, isNull);
    expect(adapter.onAddToQuestion, isNull);
    expect(adapter.isNoteSaved(message()), isFalse);

    adapter.acceptProposal(one);
    adapter.deferProposal(one);
    adapter.editProposalStem(one);
    adapter.appendProposal(one);
    await adapter.acceptProposals([one]);
    adapter.openQuestion(const Question(id: 'q1', stem: '求极限'));
    adapter.createItemForQuestion(const Question(id: 'q2', stem: '求导数'));
    adapter.undoChange(change);
    expect(adapter.imagePath('hash-1'), 'hash-1');
  });

  test('每条内容的身份按编号拼出，换一次读取不会重播进入动画', () {
    final streaming = ValueNotifier<String>('');
    addTearDown(streaming.dispose);
    final draft = QuestionProposalDraft(stem: '求极限');
    final one = proposal(stem: '求极限');
    final proposalId = one.proposalId;
    final tagProposal = ChatProposal(
      id: 'tag-1',
      kind: 'tag',
      status: 'pending',
    );

    expect(BuddyMessageEntry(message: message()).identity, 'message:msg-1');
    expect(BuddyStreamingEntry(streaming).identity, 'streaming');
    expect(
      BuddyHelpEntry(streaming: streaming, text: '讲解').identity,
      'help',
      reason: '学习页同时只有一条帮助，换一条求助是同一块内容换正文',
    );
    expect(
      BuddyTagProposalEntry(
        messageId: 'm1',
        index: 2,
        proposal: tagProposal,
      ).identity,
      'tag-proposal:m1:2:tag-1',
    );
    expect(
      BuddyProposalEntry(one).identity,
      'proposal:m1:$proposalId:${draft.contentId}',
    );
    final second = proposal(proposalId: 'p2', stem: '求导');
    final group = BuddyProposalGroupEntry([one, second]).identity;
    expect(group, 'proposals:m1:$proposalId,m1:p2');
    expect(
      BuddyProposalGroupEntry([proposal(stem: '改过的题干'), second]).identity,
      group,
    );
    expect(BuddyProposalGroupEntry([one]).identity, isNot(group));
    expect(
      BuddyUnsupportedProposalEntry(
        messageId: 'm1',
        index: 3,
        proposal: tagProposal,
      ).identity,
      'unsupported-proposal:m1:3:tag-1',
    );
    expect(
      BuddyQuestionEntry(const Question(id: 'q1', stem: '求极限')).identity,
      'question:q1',
    );
    expect(
      BuddyChangesEntry(const [
        AppliedChange(receiptId: 'r1', text: '记下一条'),
        AppliedChange(receiptId: 'r2', text: '记下两条'),
      ]).identity,
      'changes:r1,r2',
    );
    expect(BuddyNoticeEntry(message: '这次没有写入').identity, 'notice:这次没有写入');
  });

  testWidgets('讨论摘要压平空白，按角色写出说话人', (tester) async {
    await tester.pumpWidget(
      pageHost(
        Column(
          children: [
            ChatMessagePreview(
              message: message(content: '第一段\n\n第二段   后面还有一句'),
            ),
            ChatMessagePreview(
              message: message(
                id: 'msg-2',
                role: MessageRole.assistant,
                content: '',
              ),
            ),
          ],
        ),
        scaffold: true,
      ),
    );

    // 换行与连续空白压成一个空格，消息前的“你：”标明是用户说的。
    expect(find.text('你：第一段 第二段 后面还有一句'), findsOneWidget);
    expect(find.text('$buddyName：[空消息]'), findsOneWidget);

    await tester.pumpWidget(
      pageHost(
        Column(
          children: [
            ChatMessagePreview(
              message: message(
                id: 'msg-3',
                content: '',
                imageHashes: const ['hash-1'],
              ),
            ),
            ChatMessagePreview(
              message: message(
                id: 'msg-4',
                role: MessageRole.unknown,
                content: '系统提示',
              ),
            ),
          ],
        ),
        scaffold: true,
      ),
    );

    // 只有题图时写“[图片]”，未知角色写成“系统”。
    expect(find.text('你：[图片]'), findsOneWidget);
    expect(find.text('系统：系统提示'), findsOneWidget);
  });

  testWidgets('摘要超过八十个字符时截断并接省略号', (tester) async {
    final long = '甲' * 100;
    await tester.pumpWidget(
      pageHost(
        ChatMessagePreview(message: message(content: long)),
        scaffold: true,
      ),
    );

    expect(find.text('你：${'甲' * 80}…'), findsOneWidget);
    expect(find.textContaining('甲' * 81), findsNothing);
  });
}
