import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/application/answer_storage.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/domain/models/action_receipt.dart' show ReceiptState;
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/material.dart';

import '../support/test_db.dart';

ChatMessage _assistantMessage(List<MemoryDraft> items) => ChatMessage(
  id: 'msg-1',
  conversationId: 'conv-1',
  role: MessageRole.assistant,
  content: '回答',
  payload: ChatMessagePayload(memoryItems: items),
);

void main() {
  test('记忆卡只保留待确认与回执仍有效的已记下，撤销和未知状态都不出现', () async {
    const pending = MemoryDraft(id: 'm1', content: '待确认');
    const acceptedActive = MemoryDraft(
      id: 'm2',
      content: '已记下',
      status: MemoryCardStatus.accepted,
      receiptId: 'receipt-active',
    );
    const acceptedReverted = MemoryDraft(
      id: 'm3',
      content: '已经撤销',
      status: MemoryCardStatus.accepted,
      receiptId: 'receipt-old',
    );
    const acceptedWithoutReceipt = MemoryDraft(
      id: 'm4',
      content: '缺回执',
      status: MemoryCardStatus.accepted,
    );
    const dismissed = MemoryDraft(
      id: 'm5',
      content: '不记',
      status: MemoryCardStatus.dismissed,
    );
    const unknown = MemoryDraft(
      id: 'm6',
      content: '状态不明',
      status: MemoryCardStatus.unknown,
    );
    final messages = [
      const ChatMessage(
        id: 'user-1',
        conversationId: 'conv-1',
        role: MessageRole.user,
        content: '记一下',
        payload: ChatMessagePayload(memoryItems: [pending]),
      ),
      _assistantMessage(const [
        pending,
        acceptedActive,
        acceptedReverted,
        acceptedWithoutReceipt,
        dismissed,
        unknown,
      ]),
    ];

    final active = await memoryItemsInMessages(
      messages,
      (ids) async => {
        for (final id in ids)
          id: id == 'receipt-active'
              ? ReceiptState.active
              : ReceiptState.reverted,
      },
    );
    expect(active.map((item) => item.draft.id), ['m1', 'm2', 'm3', 'm4']);
    expect(active[0].pending, isTrue);
    expect(active[1].applied, isTrue);
    expect(active[1].receiptState, ReceiptState.active);
    expect(active[1].canUndo, isTrue);
    expect(active[1].messageId, 'msg-1');
    expect(active[2].receiptState, ReceiptState.reverted);
    expect(active[2].canUndo, isFalse);
    expect(active[3].receiptState, ReceiptState.expired);
    expect(active[3].canUndo, isFalse);

    final afterExpiry = await memoryItemsInMessages(
      messages,
      (ids) async => {for (final id in ids) id: ReceiptState.expired},
    );
    expect(afterExpiry.map((item) => item.draft.id), ['m1', 'm2', 'm3', 'm4']);
    expect(afterExpiry[1].receiptState, ReceiptState.expired);
    expect(afterExpiry[1].canUndo, isFalse);
  });

  test('没有待确认或已记下的记忆卡时不读回执表', () async {
    final items = await memoryItemsInMessages(
      const [],
      (_) async => throw StateError('没有卡片时不应读取回执'),
    );
    expect(items, isEmpty);
  });

  test('引文核对按页面当前原文判断，未知材料与已改动的页面不保留', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final materials = MaterialRepository(db);
    final materialId = await materials.create(title: '概率论讲义');
    await materials.addPage(
      materialId: materialId,
      pageNo: 3,
      content: '条件概率的定义',
    );
    await materials.addPage(
      materialId: materialId,
      pageNo: 4,
      content: '独立重复试验',
    );

    final facts = BuddyContext(
      now: DateTime(2026, 11, 6, 20, 30),
      materialHits: [
        MaterialHit(
          materialId: materialId,
          materialTitle: '概率论讲义',
          pageNo: 3,
          content: '条件概率的定义',
          snippetText: '条件概率……',
        ),
      ],
    );
    final reply = BuddyReply(
      text: '按定义计算。',
      providedSources: [
        CitationSource(
          materialId: materialId,
          pageNo: 4,
          content: '独立重复试验',
          materialTitle: '概率论讲义',
        ),
      ],
      citations: [
        CitationDraft(materialId: materialId, pageNo: 3, quote: '条件概率'),
        CitationDraft(materialId: materialId, pageNo: 3, quote: '条件概率'),
        CitationDraft(materialId: materialId, pageNo: 3, quote: '贝叶斯公式'),
        CitationDraft(materialId: materialId, pageNo: 4, quote: '独立重复'),
        CitationDraft(materialId: 'mat-unknown', pageNo: 1, quote: '没有来源'),
      ],
    );

    final citations = await verifiedAnswerCitations(materials, facts, reply);
    expect(citations, hasLength(3));
    expect(citations[0].quote, '条件概率');
    expect(citations[0].verified, isTrue);
    expect(citations[0].materialTitle, '概率论讲义');
    expect(citations[1].quote, '贝叶斯公式');
    expect(citations[1].verified, isFalse, reason: '当前页没有这句原文，只标为未核对');
    expect(citations[2].quote, '独立重复');
    expect(citations[2].verified, isTrue);

    // 模型读到的来源内容与当前页面不一致：说明页面已改过，这条引用不再保留。
    final staleFacts = BuddyContext(
      now: DateTime(2026, 11, 6, 20, 30),
      materialHits: [
        MaterialHit(
          materialId: materialId,
          materialTitle: '概率论讲义',
          pageNo: 3,
          content: '旧版定义',
          snippetText: '旧版……',
        ),
      ],
    );
    final stale = await verifiedAnswerCitations(
      materials,
      staleFacts,
      BuddyReply(
        text: '按旧定义计算。',
        citations: [
          CitationDraft(materialId: materialId, pageNo: 3, quote: '旧版定义'),
        ],
      ),
    );
    expect(stale, isEmpty);
  });

  test('全空白引文不会被误判为核对通过', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final materials = MaterialRepository(db);
    final materialId = await materials.create(title: '概率论讲义');
    await materials.addPage(
      materialId: materialId,
      pageNo: 1,
      content: '条件概率的定义',
    );
    final facts = BuddyContext(
      now: DateTime(2026, 11, 6, 20, 30),
      materialHits: [
        MaterialHit(
          materialId: materialId,
          materialTitle: '概率论讲义',
          pageNo: 1,
          content: '条件概率的定义',
          snippetText: '条件概率……',
        ),
      ],
    );
    final citations = await verifiedAnswerCitations(
      materials,
      facts,
      BuddyReply(
        text: '测试空白引文。',
        citations: [
          CitationDraft(materialId: materialId, pageNo: 1, quote: '   '),
        ],
      ),
    );
    expect(citations.single.verified, isFalse);
  });
}
