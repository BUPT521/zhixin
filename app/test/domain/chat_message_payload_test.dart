import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/memory_draft.dart';
import 'package:zhixin/domain/rules/notices.dart';

/// 一条带齐各类字段的回答：来源、提示、记忆卡片、建议、引用与回执。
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
  nextSteps: const [
    ChatNextStep(
      id: 's1',
      title: '用抽球问题练习条件概率',
      note: '分别写出已知条件与要求的事件，能独立写对两题。',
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
  acceptedTitles: const {'用抽球问题练习条件概率'},
  acceptedStepIds: const {'s1'},
  operations: const [
    ChatOperationReceipt(receiptId: 'receipt-12', text: '已添加安排：用抽球问题练习条件概率'),
  ],
  usedPages: const [
    ChatUsedPage(materialId: 'mat-1', pageNo: 7),
    ChatUsedPage(materialId: 'mat-2', pageNo: 3),
  ],
);

void main() {
  test('仅含新版字段的消息仍可原样保存', () {
    const raw = '{"future":{"items":[null,false,2]},"optional":null}';
    final payload = ChatMessagePayload.decode(raw)!;
    expect(jsonDecode(payload.encode()!), jsonDecode(raw));
  });

  test('切换聚焦、处理提案和转存笔记时保留各层未知键，已清除的字段不再写回', () {
    final data = sample().toJson();
    data['question_id'] = 'old';
    data['question_proposals'] = [
      <String, Object?>{'id': 'p', 'stem': '题干'},
    ];
    const extra = {
      'future': [1, null],
    };
    data['extension'] = extra;
    const groups = [
      'question_proposals',
      'citations',
      'memory_items',
      'operations',
      'used_pages',
      'next_steps',
    ];
    for (final key in groups) {
      ((data[key] as List).first as Map)['extension'] = extra;
    }
    ((data['memory_items'] as List).first as Map)['previous_state'] = {
      'content': '旧内容',
      'extension': extra,
    };
    final payload = ChatMessagePayload.decode(jsonEncode(data))!
        .focusedOn(attemptId: 'a')
        .memoryItemStatus('m0', MemoryCardStatus.dismissed)!;
    final updated = payload
        .copyWith(
          questionProposals: [
            payload.questionProposals.single.copyWith(acceptedQuestionId: 'q'),
          ],
        )
        .noteSaved(materialId: 'm', receiptId: 'r', title: '笔记');
    final result = jsonDecode(updated.encode()!) as Map;
    expect(result.containsKey('question_id'), isFalse);
    expect(result['attempt_id'], 'a');
    expect(result['note_material_id'], 'm');
    expect(result['extension'], extra);
    for (final key in groups) {
      expect(result[key].first['extension'], extra, reason: key);
    }
    final memory = result['memory_items'].first as Map;
    expect(memory.containsKey('receipt_id'), isFalse);
    expect(memory['previous_state']['extension'], extra);
    expect(result['question_proposals'].first['accepted_question_id'], 'q');
  });

  test('结构化补充编码之后能原样读回', () {
    final payload = sample();
    final restored = ChatMessagePayload.decode(payload.encode())!;
    expect(restored.fromModel, isTrue);
    expect(restored.notices, [Notice.answerTruncated]);
    final item = restored.memoryItems.single;
    expect(item.id, 'm0');
    expect(item.isPinned, isTrue);
    expect(item.source, MemorySource.user);
    expect(item.status, MemoryCardStatus.accepted);
    expect(item.receiptId, 'receipt-12');
    final step = restored.nextSteps.single;
    expect(step.id, 's1');
    expect(step.note, '分别写出已知条件与要求的事件，能独立写对两题。');
    expect(restored.citations.single.materialTitle, '概率论讲义');
    expect(restored.isStepHandled('s1', '用抽球问题练习条件概率'), isTrue);
    expect(restored.operations.single.text, '已添加安排：用抽球问题练习条件概率');
    expect(restored.usedPages.map((page) => page.pageKey), [
      ('mat-1', 7),
      ('mat-2', 3),
    ]);
    // 再编码一次与第一次相同，复制路径不会改变无关字段。
    expect(restored.encode(), payload.encode());
  });

  test('额度用完的原因随回答保存，复制路径与旧消息都能读回', () {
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

    // 建议状态复制整条补充，额度原因不能在这一步丢掉。
    expect(payload.acceptedStep('复习错题', stepId: 's1').quotaReason, 'points');
    expect(payload.dismissedStep('复习错题').quotaReason, 'points');

    // 旧消息没有这一项；空值也不写进 JSON。
    final noReason = ChatMessagePayload.decode(
      jsonEncode({'model_failed': true, 'model_failure': 'quotaExhausted'}),
    )!;
    expect(noReason.quotaReason, isNull);
    expect(noReason.encode(), isNot(contains('model_quota_reason')));
    expect(const ChatMessagePayload(quotaReason: 'points').isEmpty, isFalse);
  });

  test('读回接续页时丢掉没有材料或页码的条目', () {
    final payload = ChatMessagePayload.decode(
      jsonEncode({
        'used_pages': [
          {'material_id': 'mat-1', 'page_no': 2},
          {'material_id': '', 'page_no': 3},
          {'page_no': 4},
          {'material_id': 'mat-2', 'page_no': 'x'},
        ],
      }),
    )!;
    expect(payload.usedPages.single.materialId, 'mat-1');
    expect(payload.usedPages.single.pageNo, 2);
  });

  test('旧消息只有标题与编号时按原有口径判断建议是否已处理', () {
    final payload = ChatMessagePayload.decode(
      jsonEncode({
        'model': false,
        'next_steps': [
          {'id': 's2', 'title': '复习错题', 'minutes': 5},
        ],
        'accepted': ['复习错题'],
      }),
    )!;
    expect(payload.fromModel, isFalse);
    expect(payload.nextSteps.single.id, 's2');
    expect(payload.isStepHandled('s2', '复习错题'), isTrue);

    final byId = ChatMessagePayload.decode(
      jsonEncode({
        'next_steps': [
          {'id': 's2', 'title': '复习错题'},
        ],
        'dismissed_ids': ['s2'],
      }),
    )!;
    expect(byId.isStepHandled('s2', '复习错题'), isTrue);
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
      content: '改后的一条',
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
    expect(restored.encode(), deferred.encode());

    // 没有编号的旧提案按题干定位；没有暂缓时不写多余额度。
    const legacy = ChatMessagePayload(
      questionProposals: [ChatQuestionProposal(id: '', stem: '旧题')],
    );
    final legacyDeferred = legacy.deferQuestionProposal('', stem: '旧题')!;
    expect(legacyDeferred.questionProposals.single.deferred, isTrue);
    expect(legacy.encode(), isNot(contains('deferred')));
    final legacyRenamed = legacy.renameQuestionProposalStem(
      '',
      '旧题改写',
      stem: '旧题',
    )!;
    expect(legacyRenamed.questionProposals.single.stem, '旧题改写');
    expect(legacyRenamed.questionProposals.single.deferred, isFalse);
  });
}
