import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/memory_draft.dart';
import 'package:zhixin/domain/rules/notices.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

/// 一条带齐各类字段的回答：来源、记忆卡片、引用与回执。
ChatMessagePayload sample() => ChatMessagePayload(
  fromModel: true,
  notices: const [Notice.answerTruncated],
  memoryItems: const [
    MemoryDraft(
      id: 'm0',
      content: '讲解概率时先用具体例子。',
      isPinned: true,
      validUntil: null,
      source: MemorySource.user,
      status: MemoryCardStatus.accepted,
      receiptId: 'receipt-12',
    ),
  ],
  citations: const [
    Citation(
      materialId: 'mat-1',
      pageNo: 7,
      quote: '条件概率是已知一个事件发生时，另一个事件发生的概率。',
      verified: true,
      materialTitle: '概率论讲义',
    ),
  ],
  operations: const [
    ChatOperationReceipt(receiptId: 'receipt-12', text: '已添加安排：用抽球问题练习条件概率'),
  ],
  usedPages: const [
    ChatUsedPage(materialId: 'mat-1', pageNo: 7),
    ChatUsedPage(materialId: 'mat-2', pageNo: 3),
  ],
);

String pageRefFor(String materialId, int pageNo) =>
    'material_page/${materialPageId(materialId, pageNo)}';

void main() {
  test('追问图片只保留所属消息编号，修改其他卡片时不丢失，旧载荷不补编号', () {
    const payload = ChatMessagePayload(followupImageSourceId: 'source');
    expect(payload.isEmpty, isFalse);
    final restored = ChatMessagePayload.decode(payload.encode())!;
    expect(restored.copyWith().followupImageSourceId, 'source');
    expect(restored.toJson(), {'followup_image_source_id': 'source'});
    for (final id in [null, ' ', 12]) {
      final invalid = ChatMessagePayload.fromJson({
        'followup_image_source_id': id,
      });
      expect(invalid.followupImageSourceId, isNull);
      expect(invalid.isEmpty, isTrue);
    }
    expect(ChatMessagePayload.fromJson({}).followupImageSourceId, isNull);
  });

  test('仅含新版字段的消息仍可原样保存', () {
    const raw = '{"future":{"items":[null,false,2]},"optional":null}';
    final payload = ChatMessagePayload.decode(raw)!;
    expect(jsonDecode(payload.encode()!), jsonDecode(raw));
  });

  test('处理提案和转存笔记时保留各层未知键，已清除的字段不再写回', () {
    const extra = {
      'future': [1, null],
    };
    final payload = ChatMessagePayload.decode(
      jsonEncode({
        'question_id': 'old',
        'attempt_id': 'a',
        'extension': extra,
        'proposals': [
          {
            'id': 'q1',
            'kind': 'question',
            'status': 'pending',
            'input': {'stem': '题干', 'about': <String>[]},
            'extension': extra,
          },
          {
            'id': 'm0',
            'kind': 'memory',
            'status': 'accepted',
            'input': {'content': '内容', 'is_pinned': true},
            'receipt_id': 'receipt-12',
            'extension': extra,
          },
        ],
      }),
    )!;
    final updated = payload
        .memoryItemStatus('m0', MemoryCardStatus.dismissed)!
        .noteSaved(materialId: 'm', receiptId: 'r', title: '笔记');
    final result = jsonDecode(updated.encode()!) as Map;
    expect(result.containsKey('question_id'), isFalse);
    expect(result.containsKey('attempt_id'), isFalse, reason: 'B20 停止写入这两个键');
    expect(result['extension'], extra);
    final proposals = (result['proposals'] as List).cast<Map>();
    final question = proposals.firstWhere(
      (proposal) => proposal['kind'] == 'question',
    );
    expect(question['extension'], extra);
    final memory = proposals.firstWhere(
      (proposal) => proposal['kind'] == 'memory',
    );
    expect(memory['extension'], extra);
    expect(memory['status'], 'dismissed');
    expect(memory.containsKey('receipt_id'), isFalse);
    final note = proposals.firstWhere((proposal) => proposal['kind'] == 'note');
    expect((note['result'] as Map)['id'], 'm');
  });

  test('结构化补充编码之后能原样读回', () {
    final payload = sample();
    final restored = ChatMessagePayload.decode(
      payload.encode(),
      pages: {
        for (final page in payload.usedPages)
          pageRefFor(page.materialId, page.pageNo): (
            page.materialId,
            page.pageNo,
          ),
      },
    )!;
    expect(restored.fromModel, isTrue);
    expect(restored.notices, [Notice.answerTruncated]);
    final item = restored.memoryItems.single;
    expect(item.id, 'm0');
    expect(item.isPinned, isTrue);
    expect(item.source, MemorySource.user);
    expect(item.status, MemoryCardStatus.accepted);
    expect(item.receiptId, 'receipt-12');
    expect(restored.citations.single.materialTitle, '概率论讲义');
    expect(restored.operations.single.text, '已添加安排：用抽球问题练习条件概率');
    expect(restored.usedPages.map((page) => page.pageKey), [
      ('mat-1', 7),
      ('mat-2', 3),
    ]);
    // 再编码一次与第一次相同，复制路径不会改变无关字段。
    expect(jsonDecode(restored.encode()!), jsonDecode(payload.encode()!));
  });

  test('引用与使用页的 ref 是页主键，读回时按页主键补材料编号', () {
    final payload = sample();
    final json = jsonDecode(payload.encode()!) as Map<String, Object?>;
    // 01 §1 的对象引用：`material_page/<页主键>`，不再带材料编号与页码坐标。
    expect(
      (json['citations']! as List).single,
      containsPair('ref', 'material_page/${materialPageId('mat-1', 7)}'),
    );
    expect(
      (json['used_pages']! as List).first,
      containsPair('ref', 'material_page/${materialPageId('mat-1', 7)}'),
    );
    // 读回时按页主键换回材料编号与页码，引用卡片才能跳转。
    final restored = ChatMessagePayload.decode(
      payload.encode(),
      pages: {
        for (final page in payload.usedPages)
          pageRefFor(page.materialId, page.pageNo): (
            page.materialId,
            page.pageNo,
          ),
      },
    )!;
    expect(restored.citations.single.materialId, 'mat-1');
    expect(restored.citations.single.pageNo, 7);
  });

  test('额度原因随回答保存，未提供原因时不输出空字段', () {
    final payload = ChatMessagePayload.decode(
      jsonEncode({
        'model': false,
        'model_failed': true,
        'model_failure': 'quotaExhausted',
        'model_quota_reason': 'points',
      }),
    )!;
    expect(payload.quotaReason, 'points');
    expect(ChatMessagePayload.decode(payload.encode())?.quotaReason, 'points');

    // 复制整条补充时，额度原因不能在这一步丢掉。
    expect(payload.copyWith(notices: const []).quotaReason, 'points');

    // 额度耗尽但服务没有提供具体原因。
    final noReason = ChatMessagePayload.decode(
      jsonEncode({'model_failed': true, 'model_failure': 'quotaExhausted'}),
    )!;
    expect(noReason.quotaReason, isNull);
    expect(noReason.encode(), isNot(contains('model_quota_reason')));
    expect(const ChatMessagePayload(quotaReason: 'points').isEmpty, isFalse);
  });

  test('引用、接续页和题目提案只使用页主键还原材料', () {
    final ref = pageRefFor('mat-1', 2);
    final rows = [
      {'ref': ref, 'page_no': 2},
      {'material_id': 'mat-2', 'page_no': 5},
      {'ref': 'material_page/mat-2/5', 'page_no': 5},
    ];
    final payload = ChatMessagePayload.decode(
      jsonEncode({
        'used_pages': rows,
        'citations': rows,
        'proposals': [
          {
            'id': 'q1',
            'kind': 'question',
            'status': 'pending',
            'input': {'stem': '题干', 'material_id': 'mat-2', 'page_no': 5},
          },
        ],
      }),
      pages: {ref: ('mat-1', 2)},
    )!;
    expect(payload.usedPages.single.pageKey, ('mat-1', 2));
    expect(payload.citations.single.materialId, 'mat-1');
    expect(payload.questionProposals.single.materialId, isNull);
    expect(payload.questionProposals.single.pageNo, isNull);
  });

  test('消息丢弃废止字段，保留合法载荷与未知扩展', () {
    final payload = ChatMessagePayload.decode(
      jsonEncode({
        'model': false,
        'help_kind': 'hint',
        'review_help': true,
        'next_steps': [
          {'id': 's2', 'title': '复习错题', 'minutes': 5},
        ],
        'accepted': ['复习错题'],
        'accepted_ids': ['s2'],
        'dismissed': ['另一件事'],
        'dismissed_ids': ['s3'],
        'future': {'items': <Object?>[]},
      }),
    )!;
    expect(payload.fromModel, isFalse);
    expect(payload.extras['future'], {'items': <Object?>[]});
    expect(payload.extras.keys, isNot(contains('next_steps')));

    final result =
        jsonDecode(payload.copyWith(notices: const []).encode()!) as Map;
    for (final dead in [
      'help_kind',
      'review_help',
      'next_steps',
      'accepted',
      'accepted_ids',
      'dismissed',
      'dismissed_ids',
    ]) {
      expect(result, isNot(contains(dead)), reason: '$dead 已停写');
    }
    expect(result['future'], {'items': <Object?>[]});
  });

  test('未知 kind 的提案原样保留，并按只读卡片的数据读出', () {
    final payload = ChatMessagePayload.decode(
      jsonEncode({
        'proposals': [
          {
            'id': 'tag-1',
            'kind': 'course_link',
            'status': 'pending',
            'input': {'title': '关联到课程'},
            'result': {'table': 'question', 'id': 'q-1'},
            'receipt_id': 'r-1',
            'future': {'depth': 2},
          },
        ],
      }),
    )!;

    final proposal = payload.unsupportedProposals.single;
    expect(proposal.id, 'tag-1');
    expect(proposal.kind, 'course_link');
    expect(proposal.kindKnown, isFalse);
    expect(proposal.statusKnown, isTrue);
    expect(proposal.summary, '关联到课程');
    expect(proposal.result, {'table': 'question', 'id': 'q-1'});
    expect(proposal.receiptId, 'r-1');

    // 读→改→写：未知 kind、input 与未知键都原样保留，不会被拆掉。
    final result = jsonDecode(payload.encode()!) as Map;
    final saved = (result['proposals'] as List).single as Map;
    expect(saved['kind'], 'course_link');
    expect(saved['status'], 'pending');
    expect(saved['input'], {'title': '关联到课程'});
    expect(saved['result'], {'table': 'question', 'id': 'q-1'});
    expect(saved['receipt_id'], 'r-1');
    expect(saved['future'], {'depth': 2});
  });

  test('未知 status 的提案只读保留，不拆成认识的卡片', () {
    final payload = ChatMessagePayload.decode(
      jsonEncode({
        'proposals': [
          {
            'id': 'm-9',
            'kind': 'memory',
            'status': 'archived',
            'input': {'content': '已归档的一条记忆'},
          },
        ],
      }),
    )!;

    expect(payload.memoryItems, isEmpty, reason: '未知状态不拆成记忆卡片');
    final proposal = payload.unsupportedProposals.single;
    expect(proposal.status, 'archived');
    expect(proposal.statusKnown, isFalse);
    expect(proposal.kindKnown, isTrue);
    expect(proposal.summary, '已归档的一条记忆');

    final result = jsonDecode(payload.encode()!) as Map;
    final saved = (result['proposals'] as List).single as Map;
    expect(saved['status'], 'archived');
    expect(saved['input'], {'content': '已归档的一条记忆'});
  });

  test('建议标签提案按 kind=tag、status 写入与处理', () {
    const payload = ChatMessagePayload(fromModel: true);
    final added = payload.addTagProposal(
      id: 'tag-1',
      tags: [' 代数 ', '', '恒等变形'],
    );
    final pending = added.tagProposals.single;
    expect(pending.kind, 'tag');
    expect(pending.status, 'pending');
    expect(pending.input, {
      'tags': ['代数', '恒等变形'],
    });
    expect(added.unsupportedProposals, isEmpty, reason: 'tag 是本版本认识的种类');

    // 同编号再加一次按整条更新，不重复出现。
    final replaced = added.addTagProposal(id: 'tag-1', tags: ['概率']);
    expect(replaced.tagProposals.single.input, {
      'tags': ['概率'],
    });
    expect(replaced.tagProposals, hasLength(1));

    final accepted = replaced.resolveTagProposal(
      'tag-1',
      accepted: true,
      receiptId: 'r-9',
    )!;
    final acceptedProposal = accepted.tagProposals.single;
    expect(acceptedProposal.status, 'accepted');
    expect(acceptedProposal.receiptId, 'r-9');

    final dismissed = accepted.resolveTagProposal('tag-1', accepted: false)!;
    final dismissedProposal = dismissed.tagProposals.single;
    expect(dismissedProposal.status, 'dismissed');
    expect(dismissedProposal.receiptId, isNull);
    expect(dismissedProposal.result, isNull);

    // 找不到提案时不改消息。
    expect(accepted.resolveTagProposal('missing', accepted: true), isNull);
    // 写回后仍是 proposals 列表里的同一条，未知键不丢。
    final result = jsonDecode(accepted.encode()!) as Map;
    final saved = (result['proposals'] as List).single as Map;
    expect(saved['kind'], 'tag');
    expect(saved['status'], 'accepted');
    expect(saved['receipt_id'], 'r-9');
  });

  test('记忆卡片更新只动命中的一条，没有命中时不改消息', () {
    final payload = sample();
    final dismissed = payload.memoryItemStatus(
      'm0',
      MemoryCardStatus.dismissed,
    )!;
    expect(dismissed.memoryItems.single.status, MemoryCardStatus.dismissed);
    expect(dismissed.memoryItems.single.receiptId, isNull);
    expect(
      payload.memoryItemStatus('missing', MemoryCardStatus.dismissed),
      isNull,
    );
  });

  test('记忆草案序列化一套，超过上限不写', () {
    const draft = MemoryDraft(
      id: 'm3',
      content: '本周晚上只有半小时。',
      isPinned: true,
      source: MemorySource.inferred,
    );
    final restored = MemoryDraft.fromJson(draft.toJson())!;
    expect(restored.id, 'm3');
    expect(restored.content, '本周晚上只有半小时。');
    expect(restored.isPinned, isTrue);
    expect(restored.toJson(), draft.toJson());
    expect(draft.tooLong, isFalse);
    expect(
      MemoryDraft(content: '长' * (memoryContentLimit + 1)).tooLong,
      isTrue,
    );

    // 字数与表的 CHECK 一样按码位算：表情在 UTF-16 里占两个码元，按码元数会
    // 把一条 2000 字的记忆误判成超长。
    expect(MemoryDraft(content: '😀' * memoryContentLimit).tooLong, isFalse);
    expect(
      MemoryDraft(content: '😀' * (memoryContentLimit + 1)).tooLong,
      isTrue,
    );

    // 修改与删除要能随消息存回：动作、目标编号与原文都进序列化。
    const edited = MemoryDraft(
      action: MemoryCardAction.update,
      targetId: 'memory-1',
      previousContent: '原来的一条',
      previous: MemoryDraftSnapshot(content: '原来的一条'),
      content: '改后的一条',
    );
    expect(
      MemoryDraft.fromJson(edited.toJson()..remove('previous_state')),
      isNull,
    );
    expect(
      MemoryDraft.fromJson({
        ...edited.toJson(),
        'previous_state': {'content': '原来的一条'},
      }),
      isNull,
    );
    expect(
      MemoryDraft.fromJson({...edited.toJson(), 'action': 'unknown'}),
      isNull,
    );
    final reread = MemoryDraft.fromJson(edited.toJson())!;
    expect(reread.action, MemoryCardAction.update);
    expect(reread.targetId, 'memory-1');
    expect(reread.previousContent, '原来的一条');

    // 取消常驻、清除有效期与生成时的完整状态都要随消息存回。
    final snapshot = MemoryDraftSnapshot(
      content: '原来的一条',
      isPinned: true,
      validUntil: DateTime.utc(2030),
    );
    final rereadState = MemoryDraft.fromJson(
      MemoryDraft(
        action: MemoryCardAction.update,
        targetId: 'memory-1',
        content: '改后的一条',
        isPinned: false,
        previous: snapshot,
      ).toJson(),
    )!;
    expect(rereadState.isPinned, isFalse);
    expect(rereadState.validUntil, isNull);
    expect(rereadState.previous!.isPinned, isTrue);
    expect(rereadState.previous!.validUntil, DateTime.utc(2030));

    const removed = MemoryDraft(
      action: MemoryCardAction.delete,
      targetId: 'memory-1',
      previous: MemoryDraftSnapshot(content: '原来的一条'),
      content: '原来的一条',
    );
    final removedAgain = MemoryDraft.fromJson(removed.toJson())!;
    expect(removedAgain.action, MemoryCardAction.delete);
    expect(removedAgain.tooLong, isFalse, reason: '删除不按正文长度拦截');
  });

  test('题目提案的题干改写与暂缓随消息保存，已收入或已暂缓的提案不再改', () {
    const payload = ChatMessagePayload(
      questionProposals: [
        ChatQuestionProposal(id: 'q1', stem: '旧题干', pageNo: 1),
        ChatQuestionProposal(
          id: 'q2',
          stem: '另一题',
          acceptedQuestionId: 'question-1',
        ),
        ChatQuestionProposal(id: 'q3', stem: '第三题'),
      ],
    );

    final renamed = payload.renameQuestionProposalStem('q1', '  新题干  ')!;
    expect(renamed.questionProposals.first.stem, '新题干');
    expect(
      payload.questionProposals.first.stem,
      '旧题干',
      reason: '改写返回新载荷，不改原对象',
    );
    expect(
      renamed.renameQuestionProposalStem('q2', '已收入的题'),
      isNull,
      reason: '已收入题库的提案不再改题干',
    );
    expect(
      renamed.renameQuestionProposalStem('missing', '新题干'),
      isNull,
      reason: '找不到提案时不改消息',
    );

    final deferred = renamed.deferQuestionProposal('q1')!;
    expect(deferred.questionProposals.first.deferred, isTrue);
    expect(
      deferred.renameQuestionProposalStem('q1', '再改一次'),
      isNull,
      reason: '已暂缓的提案不再改题干',
    );
    expect(
      deferred.deferQuestionProposal('q2'),
      isNull,
      reason: '已收入题库的提案不再标暂缓',
    );
    final again = deferred.deferQuestionProposal('q1')!;
    expect(again.questionProposals.first.deferred, isTrue, reason: '重复暂缓保持原结论');

    final restored = ChatMessagePayload.decode(deferred.encode())!;
    expect(restored.questionProposals.first.stem, '新题干');
    expect(restored.questionProposals.first.deferred, isTrue);
    expect(restored.questionProposals[1].acceptedQuestionId, 'question-1');
    expect(restored.questionProposals[1].deferred, isFalse);
    expect(restored.questionProposals[2].stem, '第三题');
    expect(jsonDecode(restored.encode()!), jsonDecode(deferred.encode()!));
    expect(payload.deferQuestionProposal(''), isNull);
    expect(payload.renameQuestionProposalStem('', '空编号'), isNull);
  });
}
