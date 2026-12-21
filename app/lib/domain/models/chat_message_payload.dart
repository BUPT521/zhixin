import 'dart:convert';

import '../rules/notices.dart';
import 'json_extras.dart';
import 'material.dart';
import 'memory_draft.dart';

/// 一条消息的结构化补充（01 `message.structured_json`）。
class ChatMessagePayload {
  const ChatMessagePayload({
    this.extras = const {},
    this.helpKind,
    this.reviewHelp = false,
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
    this.nextSteps = const [],
    this.citations = const [],
    this.questionProposals = const [],
    this.acceptedTitles = const <String>{},
    this.acceptedStepIds = const <String>{},
    this.dismissedTitles = const <String>{},
    this.dismissedStepIds = const <String>{},
    this.operations = const [],
    this.usedPages = const [],
    this.noteMaterialId,
    this.noteReceiptId,
  });

  final Map<String, Object?> extras;
  final String? helpKind;
  final bool reviewHelp;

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
  final List<ChatNextStep> nextSteps;
  final List<Citation> citations;
  final List<ChatQuestionProposal> questionProposals;
  final Set<String> acceptedTitles;
  final Set<String> acceptedStepIds;
  final Set<String> dismissedTitles;
  final Set<String> dismissedStepIds;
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
      !reviewHelp &&
      helpKind == null &&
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
      nextSteps.isEmpty &&
      citations.isEmpty &&
      questionProposals.isEmpty &&
      acceptedTitles.isEmpty &&
      acceptedStepIds.isEmpty &&
      dismissedTitles.isEmpty &&
      dismissedStepIds.isEmpty &&
      operations.isEmpty &&
      usedPages.isEmpty;

  bool isStepHandled(String stepId, String title) =>
      acceptedStepIds.isNotEmpty || dismissedStepIds.isNotEmpty
      ? acceptedStepIds.contains(stepId) || dismissedStepIds.contains(stepId)
      : acceptedTitles.contains(title) || dismissedTitles.contains(title);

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
        helpKind: helpKind,
        reviewHelp: reviewHelp,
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
        nextSteps: nextSteps,
        citations: citations,
        questionProposals: questionProposals,
        acceptedTitles: acceptedTitles,
        acceptedStepIds: acceptedStepIds,
        dismissedTitles: dismissedTitles,
        dismissedStepIds: dismissedStepIds,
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

  ChatMessagePayload acceptedStep(
    String title, {
    String? stepId,
    String? receiptId,
  }) {
    final receipts = receiptId == null
        ? operations
        : [
            for (final receipt in operations)
              if (receipt.receiptId != receiptId) receipt,
            ChatOperationReceipt(receiptId: receiptId, text: '已添加事项：$title'),
          ];
    return copyWith(
      operations: receipts,
      acceptedTitles: {...acceptedTitles, title},
      acceptedStepIds: stepId == null
          ? acceptedStepIds
          : {...acceptedStepIds, stepId},
    );
  }

  ChatMessagePayload dismissedStep(String title, {String? stepId}) => copyWith(
    dismissedTitles: {...dismissedTitles, title},
    dismissedStepIds: stepId == null
        ? dismissedStepIds
        : {...dismissedStepIds, stepId},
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

  ChatMessagePayload? memoryItemStatus(
    String itemId,
    MemoryCardStatus status, {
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
          status: status,
          receiptId: receiptId,
          clearReceiptId: receiptId == null,
        ),
      );
    }
    if (!found) return null;
    return copyWith(memoryItems: items);
  }

  ChatMessagePayload copyWith({
    List<Notice>? notices,
    List<MemoryDraft>? memoryItems,
    List<ChatQuestionProposal>? questionProposals,
    List<ChatOperationReceipt>? operations,
    Set<String>? acceptedTitles,
    Set<String>? acceptedStepIds,
    Set<String>? dismissedTitles,
    Set<String>? dismissedStepIds,
    String? noteMaterialId,
    String? noteReceiptId,
  }) => ChatMessagePayload(
    extras: extras,
    helpKind: helpKind,
    reviewHelp: reviewHelp,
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
    nextSteps: nextSteps,
    citations: citations,
    questionProposals: questionProposals ?? this.questionProposals,
    acceptedTitles: acceptedTitles ?? this.acceptedTitles,
    acceptedStepIds: acceptedStepIds ?? this.acceptedStepIds,
    dismissedTitles: dismissedTitles ?? this.dismissedTitles,
    dismissedStepIds: dismissedStepIds ?? this.dismissedStepIds,
    operations: operations ?? this.operations,
    usedPages: usedPages,
    noteMaterialId: noteMaterialId ?? this.noteMaterialId,
    noteReceiptId: noteReceiptId ?? this.noteReceiptId,
  );

  Map<String, Object?> toJson() => {
    ...extras,
    if (helpKind != null) 'help_kind': helpKind,
    if (reviewHelp) 'review_help': true,
    if (questionId != null) 'question_id': questionId,
    if (attemptId != null) 'attempt_id': attemptId,
    if (fromModel != null) 'model': fromModel,
    if (stopped) 'stopped': true,
    if (interrupted) 'interrupted': true,
    if (modelFailed) 'model_failed': true,
    if (modelFailed && failureName != null) 'model_failure': failureName,
    if (modelFailed && quotaReason != null) 'model_quota_reason': quotaReason,
    if (notices.isNotEmpty)
      'notices': [for (final notice in notices) notice.value],
    if (memoryItems.isNotEmpty)
      'memory_items': [for (final item in memoryItems) item.toJson()],
    if (nextSteps.isNotEmpty)
      'next_steps': [for (final step in nextSteps) step.toJson()],
    if (citations.isNotEmpty)
      'citations': [for (final citation in citations) citation.toJson()],
    if (questionProposals.isNotEmpty)
      'question_proposals': [for (final q in questionProposals) q.toJson()],
    if (acceptedTitles.isNotEmpty) 'accepted': acceptedTitles.toList(),
    if (acceptedStepIds.isNotEmpty) 'accepted_ids': acceptedStepIds.toList(),
    if (dismissedTitles.isNotEmpty) 'dismissed': dismissedTitles.toList(),
    if (dismissedStepIds.isNotEmpty) 'dismissed_ids': dismissedStepIds.toList(),
    if (operations.isNotEmpty)
      'operations': [for (final receipt in operations) receipt.toJson()],
    if (usedPages.isNotEmpty)
      'used_pages': [for (final page in usedPages) page.toJson()],
    if (noteMaterialId != null) 'note_material_id': noteMaterialId,
    if (noteReceiptId != null) 'note_receipt_id': noteReceiptId,
  };

  String? encode() => isEmpty ? null : jsonEncode(toJson());

  static ChatMessagePayload? decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return _fromMap({
        for (final entry in decoded.entries)
          if (entry.key is String) entry.key as String: entry.value,
      });
    } on FormatException {
      return null;
    }
  }

  static ChatMessagePayload _fromMap(Map<String, Object?> map) {
    final rawNotices = map['notices'];
    final rawCitations = map['citations'];
    final rawSteps = map['next_steps'];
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
      reviewHelp: map['review_help'] == true,
      helpKind: map['help_kind'] is String ? map['help_kind'] as String : null,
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
      nextSteps: [
        if (rawSteps is List)
          for (final (index, value) in rawSteps.indexed)
            ?ChatNextStep.fromJson(value, index: index),
      ],
      citations: [
        if (rawCitations is List)
          for (final value in rawCitations) Citation.fromJson(value),
      ],
      questionProposals: [
        if (rawQuestions is List)
          for (final value in rawQuestions)
            ?ChatQuestionProposal.fromJson(value),
      ],
      acceptedTitles: _stringSet(map['accepted']),
      acceptedStepIds: _stringSet(map['accepted_ids']),
      dismissedTitles: _stringSet(map['dismissed']),
      dismissedStepIds: _stringSet(map['dismissed_ids']),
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

  static Set<String> _stringSet(Object? raw) => {
    if (raw is List)
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
  };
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
    bool? deferred,
    String? acceptedQuestionId,
  }) => ChatQuestionProposal(
    extras: extras,
    id: id,
    imageHashes: imageHashes,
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

class ChatNextStep {
  const ChatNextStep({
    this.extras = const {},
    required this.id,
    this.pageNo,
    this.materialId,
    this.questionId,
    required this.title,
    this.note,
  });

  final Map<String, Object?> extras;
  final String id;
  final int? pageNo;
  final String? materialId;
  final String? questionId;
  final String title;
  final String? note;

  static ChatNextStep? fromJson(Object? value, {required int index}) {
    if (value is! Map) return null;
    final title = value['title'];
    if (title is! String || title.trim().isEmpty) return null;
    final id = value['id'];
    final note = value['note'];
    return ChatNextStep(
      extras: jsonExtras(value, const {
        'id',
        'page_no',
        'material_id',
        'question_id',
        'title',
        'note',
      }),
      pageNo: value['page_no'] is int ? value['page_no'] as int? : null,
      materialId: value['material_id'] is String
          ? value['material_id'] as String?
          : null,
      questionId: value['question_id'] is String
          ? value['question_id'] as String?
          : null,
      id: id is String && id.isNotEmpty ? id : 's${index + 1}',
      title: title.trim(),
      note: note is String ? note.trim() : null,
    );
  }

  Map<String, Object?> toJson() => {
    ...extras,
    'id': id,
    if (pageNo != null) 'page_no': pageNo,
    if (materialId != null) 'material_id': materialId,
    if (questionId != null) 'question_id': questionId,
    'title': title,
    if (note != null) 'note': note,
  };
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
    if (materialId is! String || materialId.isEmpty || pageNo is! int) {
      return null;
    }
    return ChatUsedPage(
      extras: jsonExtras(value, const {'material_id', 'page_no'}),
      materialId: materialId,
      pageNo: pageNo,
    );
  }
}
