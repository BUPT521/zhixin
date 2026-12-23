import 'dart:convert';

import '../rules/notices.dart';
import '../rules/uuid_v5.dart';
import 'json_extras.dart';
import 'material.dart';
import 'memory_draft.dart';

/// 一条消息的结构化补充（01 `message.structured_json`）。
class ChatMessagePayload {
  const ChatMessagePayload({
    this.extras = const {},
    this.questionId,
    this.attemptId,
    this.fromModel,
    this.stopped = false,
    this.interrupted = false,
    this.modelFailed = false,
    this.failureName,
    this.quotaReason,
    this.notices = const [],
    this.memoryItems = const [],
    this.citations = const [],
    this.questionProposals = const [],
    this.operations = const [],
    this.usedPages = const [],
    this.noteMaterialId,
    this.noteReceiptId,
  });

  final Map<String, Object?> extras;

  /// 消息聚焦的题目主键；schema 42 起聚焦信息只存在 `structured_json` 里。
  final String? questionId;

  /// 消息聚焦的作答主键；schema 42 起聚焦信息只存在 `structured_json` 里。
  final String? attemptId;
  final bool? fromModel;
  final bool stopped;
  final bool interrupted;
  final bool modelFailed;
  final String? failureName;
  final String? quotaReason;
  final List<Notice> notices;
  final List<MemoryDraft> memoryItems;
  final List<Citation> citations;
  final List<ChatQuestionProposal> questionProposals;
  final List<ChatOperationReceipt> operations;
  final List<ChatUsedPage> usedPages;

  /// 这条消息转存成的笔记（材料）主键；为空表示还没有转存。
  ///
  /// 与 [noteReceiptId] 一起记在消息载荷里，重开讨论后仍能认出“已转存”，
  /// 不会再存出一份同样的笔记。
  final String? noteMaterialId;

  /// 转存笔记的回执；回执撤销或过期之后可以重新转存。
  final String? noteReceiptId;

  bool get isEmpty =>
      extras.isEmpty &&
      questionId == null &&
      attemptId == null &&
      fromModel == null &&
      !stopped &&
      !interrupted &&
      !modelFailed &&
      failureName == null &&
      quotaReason == null &&
      noteMaterialId == null &&
      noteReceiptId == null &&
      notices.isEmpty &&
      memoryItems.isEmpty &&
      citations.isEmpty &&
      questionProposals.isEmpty &&
      operations.isEmpty &&
      usedPages.isEmpty;

  MemoryDraft? memoryItem(String itemId) {
    for (final item in memoryItems) {
      if (item.id == itemId) return item;
    }
    return null;
  }

  ChatMessagePayload withNotice(Notice notice) =>
      notices.contains(notice) ? this : copyWith(notices: [...notices, notice]);

  /// 记下本条消息聚焦的题目与作答，其余结构化补充不变。
  ChatMessagePayload focusedOn({String? questionId, String? attemptId}) =>
      ChatMessagePayload(
        extras: extras,
        questionId: questionId,
        attemptId: attemptId,
        fromModel: fromModel,
        stopped: stopped,
        interrupted: interrupted,
        modelFailed: modelFailed,
        failureName: failureName,
        quotaReason: quotaReason,
        notices: notices,
        memoryItems: memoryItems,
        citations: citations,
        questionProposals: questionProposals,
        operations: operations,
        usedPages: usedPages,
        noteMaterialId: noteMaterialId,
        noteReceiptId: noteReceiptId,
      );

  /// 记下这条消息转存成的笔记与回执，改动回执按同一条路径展示与撤销。
  ChatMessagePayload noteSaved({
    required String materialId,
    required String receiptId,
    required String title,
  }) => copyWith(
    noteMaterialId: materialId,
    noteReceiptId: receiptId,
    operations: [
      for (final receipt in operations)
        if (receipt.receiptId != receiptId) receipt,
      ChatOperationReceipt(receiptId: receiptId, text: '转存为笔记：$title'),
    ],
  );

  /// 暂缓一条题目提案：只在消息载荷里记下暂缓，消息与提案本身保留。
  ///
  /// 已收入题库的提案不改；找不到对应提案时返回空，由调用方给出“不明确”的说明。
  ChatMessagePayload? deferQuestionProposal(String proposalId, {String? stem}) {
    final trimmedStem = (stem ?? '').trim();
    final items = <ChatQuestionProposal>[];
    var found = false;
    for (final item in questionProposals) {
      final matches = proposalId.isNotEmpty
          ? item.id == proposalId
          : item.stem == trimmedStem;
      if (!matches || item.acceptedQuestionId != null) {
        items.add(item);
        continue;
      }
      found = true;
      items.add(item.deferred ? item : item.copyWith(deferred: true));
    }
    if (!found) return null;
    return copyWith(questionProposals: items);
  }

  /// 改写一条尚未处理的题目提案的题干；已收入或已暂缓的提案不改。
  ChatMessagePayload? renameQuestionProposalStem(
    String proposalId,
    String newStem, {
    String? stem,
  }) {
    final trimmedStem = (stem ?? '').trim();
    final nextStem = newStem.trim();
    final items = <ChatQuestionProposal>[];
    var found = false;
    for (final item in questionProposals) {
      final matches = proposalId.isNotEmpty
          ? item.id == proposalId
          : item.stem == trimmedStem;
      if (!matches || item.acceptedQuestionId != null || item.deferred) {
        items.add(item);
        continue;
      }
      found = true;
      items.add(item.copyWith(stem: nextStem));
    }
    if (!found) return null;
    return copyWith(questionProposals: items);
  }

  /// 从一条尚未处理的题目提案里移除误挂的题图；已收入或已暂缓的提案不改。
  ChatMessagePayload? removeQuestionProposalImage(
    String proposalId,
    String imageHash, {
    String? stem,
  }) {
    final trimmedStem = (stem ?? '').trim();
    final items = <ChatQuestionProposal>[];
    var found = false;
    for (final item in questionProposals) {
      final matches = proposalId.isNotEmpty
          ? item.id == proposalId
          : item.stem == trimmedStem;
      if (!matches ||
          item.acceptedQuestionId != null ||
          item.deferred ||
          !item.imageHashes.contains(imageHash)) {
        items.add(item);
        continue;
      }
      found = true;
      items.add(
        item.copyWith(
          imageHashes: [
            for (final hash in item.imageHashes)
              if (hash != imageHash) hash,
          ],
        ),
      );
    }
    if (!found) return null;
    return copyWith(questionProposals: items);
  }

  ChatMessagePayload? memoryItemStatus(
    String itemId,
    MemoryCardStatus status, {
    String? content,
    String? receiptId,
  }) {
    final items = <MemoryDraft>[];
    var found = false;
    for (final item in memoryItems) {
      if (item.id != itemId) {
        items.add(item);
        continue;
      }
      found = true;
      items.add(
        item.copyWith(
          content: content,
          status: status,
          receiptId: receiptId,
          clearReceiptId: receiptId == null,
        ),
      );
    }
    if (!found) return null;
    return copyWith(memoryItems: items);
  }

  /// 加一条建议标签提案（B21）：`kind = tag`、`status = pending`。
  ///
  /// 同编号的提案已经存在时整条替换；其余提案（含本版本不认识的种类与状态）
  /// 原样保留，写回时不会丢字段。
  ChatMessagePayload addTagProposal({
    required String id,
    required List<String> tags,
  }) {
    final normalized = [
      for (final tag in tags)
        if (tag.trim().isNotEmpty) tag.trim(),
    ];
    return copyWith(
      proposals: [
        for (final entry in otherProposals)
          if (entry['id'] != id) entry,
        {
          'id': id,
          'kind': 'tag',
          'status': 'pending',
          'input': {'tags': normalized},
        },
      ],
    );
  }

  /// 处理一条建议标签提案：接受写 `accepted`，忽略写 `dismissed`。
  ///
  /// 接受时由调用方在标签写库后传入回执编号，记进 `receipt_id`；忽略时清掉
  /// 旧的结果与回执。找不到这条提案时返回空，由调用方给出说明。
  ChatMessagePayload? resolveTagProposal(
    String id, {
    required bool accepted,
    String? receiptId,
  }) {
    final entries = [for (final entry in otherProposals) entry];
    var found = false;
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      if (entry['id'] != id || entry['kind'] != 'tag') continue;
      found = true;
      final next = <String, Object?>{
        ...entry,
        'status': accepted ? 'accepted' : 'dismissed',
      };
      if (accepted) {
        if (receiptId != null) next['receipt_id'] = receiptId;
      } else {
        next.remove('result');
        next.remove('receipt_id');
      }
      entries[index] = next;
    }
    if (!found) return null;
    return copyWith(proposals: entries);
  }

  ChatMessagePayload copyWith({
    List<Notice>? notices,
    List<MemoryDraft>? memoryItems,
    List<ChatQuestionProposal>? questionProposals,
    List<ChatOperationReceipt>? operations,
    List<Map<String, Object?>>? proposals,
    String? noteMaterialId,
    String? noteReceiptId,
  }) {
    var nextExtras = extras;
    if (proposals != null) {
      nextExtras = {
        for (final entry in extras.entries)
          if (entry.key != 'proposals') entry.key: entry.value,
        if (proposals.isNotEmpty) 'proposals': proposals,
      };
    }
    return ChatMessagePayload(
      extras: nextExtras,
      questionId: questionId,
      attemptId: attemptId,
      fromModel: fromModel,
      stopped: stopped,
      interrupted: interrupted,
      modelFailed: modelFailed,
      failureName: failureName,
      quotaReason: quotaReason,
      notices: notices ?? this.notices,
      memoryItems: memoryItems ?? this.memoryItems,
      citations: citations,
      questionProposals: questionProposals ?? this.questionProposals,
      operations: operations ?? this.operations,
      usedPages: usedPages,
      noteMaterialId: noteMaterialId ?? this.noteMaterialId,
      noteReceiptId: noteReceiptId ?? this.noteReceiptId,
    );
  }

  static String _pageRef(String id, int number) =>
      'material_page/${materialPageId(id, number)}';

  Map<String, Object?> _page(Map<String, Object?> raw) {
    final id = raw.remove('material_id');
    if (id is String && id.isNotEmpty && raw['page_no'] is int) {
      raw['ref'] = _pageRef(id, raw['page_no'] as int);
    }
    return raw;
  }

  List<Map<String, Object?>> get otherProposals =>
      switch (extras['proposals']) {
        final List entries =>
          entries.whereType<Map<String, Object?>>().toList(),
        _ => const [],
      };

  /// 消息里保存的全部提案，按 `kind`、`status` 原样读回。
  ///
  /// 本版本认识的种类由 [questionProposals]、[memoryItems] 与 [operations]
  /// 渲染；认不出的种类与状态只用来做只读展示，写回时仍按原始 JSON 保留。
  List<ChatProposal> get proposals => [
    for (final entry in otherProposals) ?ChatProposal.fromJson(entry),
  ];

  /// 本版本没有专属卡片可以渲染的提案：未知 `kind` 或未知 `status`。
  ///
  /// 界面按 A2 把未知 `kind` 显示为“需要新版本处理”的只读灰卡，未知
  /// `status` 按只读已处理展示，两者都不提供操作按钮。
  List<ChatProposal> get unsupportedProposals => [
    for (final proposal in proposals)
      if (!proposal.kindKnown || !proposal.statusKnown) proposal,
  ];

  /// 消息里的建议标签提案（B21），由题目页的批改卡片读取与处理。
  List<ChatProposal> get tagProposals => [
    for (final proposal in proposals)
      if (proposal.kind == 'tag') proposal,
  ];

  List<Map<String, Object?>> _proposals() {
    final saved = [
      for (final entry in otherProposals) Map<String, Object?>.of(entry),
    ];
    Map<String, Object?>? take(Object? id) {
      if (id == null) return null;
      final index = saved.indexWhere((entry) => entry['id'] == id);
      return index < 0 ? null : saved.removeAt(index);
    }

    final result = <Map<String, Object?>>[];
    void add(
      Object? id,
      String kind,
      Object? status,
      Map<String, Object?> input, {
      String? table,
      String? target,
      String? receipt,
    }) {
      final original = take(id);
      final proposal = <String, Object?>{
        ...?original,
        'id': id,
        'kind': kind,
        'status': status,
        'input': input,
      };
      if (target != null) proposal['result'] = {'table': table, 'id': target};
      if (receipt != null) proposal['receipt_id'] = receipt;
      if (status != 'accepted') {
        proposal.remove('receipt_id');
        proposal.remove('result');
      }
      result.add(proposal);
    }

    for (final q in questionProposals) {
      final input = q.toJson()
        ..remove('id')
        ..remove('accepted_question_id')
        ..remove('deferred')
        ..remove('material_id')
        ..remove('page_no');
      input['about'] ??= [
        if (q.materialId case final id?)
          q.pageNo == null ? 'material/$id' : _pageRef(id, q.pageNo!),
      ];
      add(
        q.id,
        'question',
        q.acceptedQuestionId != null
            ? 'accepted'
            : q.deferred
            ? 'deferred'
            : 'pending',
        input,
        table: 'question',
        target: q.acceptedQuestionId,
      );
    }
    for (final m in memoryItems) {
      final input = m.toJson()
        ..remove('id')
        ..remove('status')
        ..remove('receipt_id');
      add(
        m.id,
        'memory',
        m.status.value,
        input,
        table: 'memory',
        target: m.status == MemoryCardStatus.accepted ? m.targetId : null,
        receipt: m.receiptId,
      );
    }
    for (final op in operations) {
      final note = op.receiptId == noteReceiptId;
      add(
        op.receiptId,
        note ? 'note' : 'operation',
        'accepted',
        op.toJson()..remove('receipt_id'),
        table: 'material',
        target: note ? noteMaterialId : null,
        receipt: op.receiptId,
      );
    }
    if (noteMaterialId != null &&
        !operations.any((op) => op.receiptId == noteReceiptId)) {
      add(
        noteReceiptId ?? noteMaterialId,
        'note',
        'accepted',
        {'text': '转存为笔记'},
        table: 'material',
        target: noteMaterialId,
        receipt: noteReceiptId,
      );
    }
    return [...result, ...saved];
  }

  Map<String, Object?> toJson() {
    final proposals = _proposals();
    return {
      ...extras,
      if (proposals.isNotEmpty) 'proposals': proposals,
      if (fromModel != null) 'model': fromModel,
      if (stopped) 'stopped': true,
      if (interrupted) 'interrupted': true,
      if (modelFailed) 'model_failed': true,
      if (modelFailed && failureName != null) 'model_failure': failureName,
      if (modelFailed && quotaReason != null) 'model_quota_reason': quotaReason,
      if (notices.isNotEmpty)
        'notices': [for (final notice in notices) notice.value],
      if (citations.isNotEmpty)
        'citations': [
          for (final citation in citations) _page(citation.toJson()),
        ],
      if (usedPages.isNotEmpty)
        'used_pages': [for (final page in usedPages) _page(page.toJson())],
    };
  }

  String? encode() => isEmpty ? null : jsonEncode(toJson());

  static ChatMessagePayload? decode(
    String? raw, {
    Map<String, (String, int)> pages = const {},
  }) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return fromJson({
        for (final entry in decoded.entries)
          if (entry.key is String) entry.key as String: entry.value,
      }, pages: pages);
    } on FormatException {
      return null;
    }
  }

  static ChatMessagePayload fromJson(
    Map<String, Object?> source, {
    Map<String, (String, int)> pages = const {},
  }) {
    final map = {...source};
    for (final key in ['citations', 'used_pages']) {
      if (map[key] case final List values) {
        map[key] = [
          for (final item in values)
            if (item is Map)
              {
                ...item,
                if (pages[item['ref']] case final location?)
                  'material_id': location.$1,
              },
        ];
      }
    }
    if (map['proposals'] case final List values) {
      for (final proposal in values.whereType<Map>()) {
        final input = proposal['input'];
        if (input is! Map) continue;
        final result = proposal['result'];
        final target = result is Map ? result['id'] : null;
        final status = proposal['status'];
        if (!const [
          'pending',
          'deferred',
          'accepted',
          'dismissed',
        ].contains(status)) {
          continue;
        }
        void push(String key, Map data) {
          map[key] = [if (map[key] case final List previous) ...previous, data];
        }

        switch (proposal['kind']) {
          case 'question':
            if (status == 'dismissed') continue;
            final refs = input['about'];
            final ref = refs is List ? refs.firstOrNull : null;
            push('question_proposals', {
              ...input,
              'id': proposal['id'],
              'deferred': status == 'deferred',
              'accepted_question_id': target,
              if (pages[ref] case final page?) ...{
                'material_id': page.$1,
                'page_no': page.$2,
              },
              if (ref is String && ref.startsWith('material/'))
                'material_id': ref.substring(9),
            });
          case 'memory':
            push('memory_items', {
              ...input,
              'id': proposal['id'],
              'status': status,
              'receipt_id': proposal['receipt_id'],
            });
          case 'note':
          case 'operation':
            if (proposal['kind'] == 'note') {
              map['note_material_id'] = target;
              map['note_receipt_id'] = proposal['receipt_id'];
            }
            push('operations', {
              ...input,
              'receipt_id': proposal['receipt_id'],
            });
        }
      }
    }
    final rawNotices = map['notices'];
    final rawCitations = map['citations'];
    final rawQuestions = map['question_proposals'];
    return ChatMessagePayload(
      extras: jsonExtras(map, const {
        'help_kind',
        'review_help',
        'question_id',
        'attempt_id',
        'model',
        'stopped',
        'interrupted',
        'model_failed',
        'model_failure',
        'model_quota_reason',
        'notices',
        'memory_items',
        'next_steps',
        'citations',
        'question_proposals',
        'accepted',
        'accepted_ids',
        'dismissed',
        'dismissed_ids',
        'operations',
        'used_pages',
        'note_material_id',
        'note_receipt_id',
      }),
      questionId: map['question_id'] is String
          ? map['question_id'] as String
          : null,
      attemptId: map['attempt_id'] is String
          ? map['attempt_id'] as String
          : null,
      fromModel: map['model'] is bool ? map['model'] as bool : null,
      stopped: map['stopped'] == true,
      interrupted: map['interrupted'] == true,
      modelFailed: map['model_failed'] == true,
      failureName: map['model_failure'] is String
          ? map['model_failure'] as String
          : null,
      quotaReason: switch (map['model_quota_reason']) {
        final String value when value.trim().isNotEmpty => value.trim(),
        _ => null,
      },
      notices: [
        if (rawNotices is List)
          for (final value in rawNotices) ?noticeFromValue(value?.toString()),
      ],
      memoryItems: MemoryDraft.decodeList(map['memory_items']),
      citations: [
        if (rawCitations is List)
          for (final value in rawCitations) Citation.fromJson(value),
      ],
      questionProposals: [
        if (rawQuestions is List)
          for (final value in rawQuestions)
            ?ChatQuestionProposal.fromJson(value),
      ],
      operations: [
        if (map['operations'] case final List raw)
          for (final value in raw)
            if (value is Map &&
                value['receipt_id'] is String &&
                value['text'] is String)
              ChatOperationReceipt(
                extras: jsonExtras(value, const {'receipt_id', 'text'}),
                receiptId: value['receipt_id'] as String,
                text: value['text'] as String,
              ),
      ],
      usedPages: [
        if (map['used_pages'] case final List raw)
          for (final value in raw) ?ChatUsedPage.fromJson(value),
      ],
      noteMaterialId: map['note_material_id'] is String
          ? map['note_material_id'] as String
          : null,
      noteReceiptId: map['note_receipt_id'] is String
          ? map['note_receipt_id'] as String
          : null,
    );
  }
}

/// 一条结构化的 AI 提案（清单 B13）。
///
/// 写进 `structured_json.proposals[]` 的每一项都长这样：`id`、`kind`、
/// `status`、`input`、`result` 与 `receipt_id`。本版本认识的种类与状态由
/// [ChatMessagePayload.questionProposals]、[ChatMessagePayload.memoryItems] 与
/// [ChatMessagePayload.operations] 渲染；认不出的种类与状态用这里读回的原始值
/// 做只读展示，写回时仍按原始 JSON 保留，不因本版本不认识而丢弃。
class ChatProposal {
  const ChatProposal({
    required this.id,
    required this.kind,
    required this.status,
    this.input,
    this.result,
    this.receiptId,
  });

  /// 本版本认识的提案种类；`tag` 由题目页的批改卡片处理，不在讨论页画灰卡。
  static const Set<String> knownKinds = {
    'question',
    'memory',
    'note',
    'operation',
    'tag',
  };

  /// 本版本认识的提案状态。
  static const Set<String> knownStatuses = {
    'pending',
    'deferred',
    'accepted',
    'dismissed',
  };

  final String id;
  final String kind;
  final String status;

  /// 模型给出的内容，原样保留；界面只在它是对象或字符串时读一句摘要。
  final Object? input;

  /// 接受后写入的结果对象，例如 `{"table": "question", "id": "…"}`。
  final Map<String, Object?>? result;
  final String? receiptId;

  bool get kindKnown => knownKinds.contains(kind);
  bool get statusKnown => knownStatuses.contains(status);

  /// 卡片上能读的一行摘要：取 `input` 里常见的文字键，没有就不写。
  String get summary {
    final value = input;
    if (value is String) return value.trim();
    if (value is Map) {
      for (final key in const ['text', 'title', 'stem', 'content', 'summary']) {
        final text = value[key];
        if (text is String && text.trim().isNotEmpty) return text.trim();
      }
    }
    return '';
  }

  static ChatProposal? fromJson(Object? value) {
    if (value is! Map) return null;
    final id = value['id'];
    final kind = value['kind'];
    final status = value['status'];
    if (id is! String || kind is! String || status is! String) return null;
    final result = value['result'];
    return ChatProposal(
      id: id,
      kind: kind,
      status: status,
      input: value['input'],
      result: result is Map
          ? {
              for (final entry in result.entries)
                if (entry.key is String) entry.key as String: entry.value,
            }
          : null,
      receiptId: value['receipt_id'] is String
          ? value['receipt_id'] as String
          : null,
    );
  }
}

class ChatQuestionProposal {
  const ChatQuestionProposal({
    this.extras = const {},
    required this.id,
    this.imageHashes = const [],
    this.pageNo,
    this.materialId,
    required this.stem,
    this.referenceSolution = '',
    this.suggestedTags = const [],
    this.acceptedQuestionId,
    this.deferred = false,
  });

  final Map<String, Object?> extras;
  final String id;
  final List<String> imageHashes;
  final int? pageNo;
  final String? materialId;
  final String stem;
  final String referenceSolution;
  final List<String> suggestedTags;
  final String? acceptedQuestionId;

  /// 用户暂缓之后不再等待确认；消息与提案保留，重开讨论仍然收起。
  final bool deferred;

  ChatQuestionProposal copyWith({
    String? stem,
    List<String>? imageHashes,
    bool? deferred,
    String? acceptedQuestionId,
  }) => ChatQuestionProposal(
    extras: extras,
    id: id,
    imageHashes: imageHashes ?? this.imageHashes,
    pageNo: pageNo,
    materialId: materialId,
    stem: stem ?? this.stem,
    referenceSolution: referenceSolution,
    suggestedTags: suggestedTags,
    acceptedQuestionId: acceptedQuestionId ?? this.acceptedQuestionId,
    deferred: deferred ?? this.deferred,
  );

  Map<String, Object?> toJson() => {
    ...extras,
    'id': id,
    if (imageHashes.isNotEmpty) 'image_hashes': imageHashes,
    if (pageNo != null) 'page_no': pageNo,
    if (materialId != null) 'material_id': materialId,
    'stem': stem,
    if (referenceSolution.isNotEmpty) 'reference_solution': referenceSolution,
    if (suggestedTags.isNotEmpty) 'suggested_tags': suggestedTags,
    if (acceptedQuestionId != null) 'accepted_question_id': acceptedQuestionId,
    if (deferred) 'deferred': true,
  };

  static ChatQuestionProposal? fromJson(Object? value) {
    if (value is! Map) return null;
    final stem = value['stem'];
    if (stem is! String || stem.trim().isEmpty) return null;
    final tags = <String>[];
    if (value['suggested_tags'] case final List raw) {
      for (final t in raw) {
        if (t is String && t.trim().isNotEmpty) tags.add(t.trim());
      }
    }
    return ChatQuestionProposal(
      extras: jsonExtras(value, const {
        'id',
        'image_hashes',
        'page_no',
        'material_id',
        'stem',
        'reference_solution',
        'suggested_tags',
        'accepted_question_id',
        'deferred',
      }),
      imageHashes: value['image_hashes'] is List
          ? (value['image_hashes'] as List).whereType<String>().toList()
          : const [],
      pageNo: value['page_no'] is int ? value['page_no'] as int? : null,
      materialId: value['material_id'] is String
          ? value['material_id'] as String?
          : null,
      id: value['id'] as String? ?? '',
      stem: stem.trim(),
      referenceSolution: (value['reference_solution'] as String? ?? '').trim(),
      suggestedTags: tags,
      acceptedQuestionId: value['accepted_question_id'] as String?,
      deferred: value['deferred'] == true,
    );
  }
}

class ChatOperationReceipt {
  const ChatOperationReceipt({
    this.extras = const {},
    required this.receiptId,
    required this.text,
  });

  final Map<String, Object?> extras;
  final String receiptId;
  final String text;

  Map<String, Object?> toJson() => {
    ...extras,
    'receipt_id': receiptId,
    'text': text,
  };
}

class ChatUsedPage {
  const ChatUsedPage({
    this.extras = const {},
    required this.materialId,
    required this.pageNo,
  });

  final Map<String, Object?> extras;
  final String materialId;
  final int pageNo;

  (String, int) get pageKey => (materialId, pageNo);

  Map<String, Object?> toJson() => {
    ...extras,
    'material_id': materialId,
    'page_no': pageNo,
  };

  static ChatUsedPage? fromJson(Object? value) {
    if (value is! Map) return null;
    final materialId = value['material_id'];
    final pageNo = value['page_no'];
    final hasMaterial = materialId is String && materialId.isNotEmpty;
    if ((!hasMaterial && value['ref'] is! String) || pageNo is! int) {
      return null;
    }
    return ChatUsedPage(
      extras: jsonExtras(value, const {'material_id', 'page_no'}),
      materialId: materialId is String ? materialId : '',
      pageNo: pageNo,
    );
  }
}
