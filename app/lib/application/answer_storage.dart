import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/material_repository.dart';
import '../data/repository/memory_repository.dart';
import '../domain/models/buddy_protocol.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/chat_message_payload.dart';
import '../domain/models/evidence.dart';
import '../domain/models/material.dart';
import '../domain/models/memory.dart';
import '../domain/rules/content_identity.dart';
import '../domain/rules/notices.dart';
import 'answer_outcome.dart';
import 'answer_pipeline.dart';
import 'buddy_actions.dart';
import 'memory_view.dart';
import 'service_runtime.dart';

Future<List<Citation>> verifiedAnswerCitations(
  MaterialRepository materials,
  BuddyContext facts,
  BuddyReply answer,
) async {
  final drafts = answer.citations;
  final sources = _citationSources(facts, answer.providedSources);
  final pages = <(String, int), MaterialPage?>{};
  final result = <Citation>[];
  for (final draft in uniqueById(drafts, (draft) => draft.contentId)) {
    final key = (draft.materialId, draft.pageNo);
    final source = sources[key];
    if (source == null) continue;
    if (!pages.containsKey(key)) {
      pages[key] = await materials.page(draft.materialId, draft.pageNo);
    }
    final page = pages[key];
    if (page == null ||
        _normalize(page.content) != _normalize(source.content)) {
      continue;
    }
    final verified = _normalize(page.content).contains(_normalize(draft.quote));
    result.add(
      Citation(
        materialId: draft.materialId,
        pageNo: draft.pageNo,
        quote: draft.quote,
        verified: verified,
        materialTitle: source.materialTitle,
      ),
    );
  }
  return result;
}

Map<(String, int), CitationSource> _citationSources(
  BuddyContext facts,
  List<CitationSource> provided,
) {
  final sources = <(String, int), CitationSource>{};
  void add(
    String materialId,
    int pageNo,
    String content, {
    String? title,
    String? version,
  }) {
    sources.putIfAbsent(
      (materialId, pageNo),
      () => CitationSource(
        materialId: materialId,
        pageNo: pageNo,
        content: content,
        materialTitle: title,
        sourceVersion: version,
      ),
    );
  }

  if (facts.materialPage case final page?) {
    add(
      page.materialId,
      page.pageNo,
      page.content,
      title: facts.material?.title,
    );
  }
  for (final hit in facts.materialHits) {
    add(hit.materialId, hit.pageNo, hit.content, title: hit.materialTitle);
  }
  for (final source in provided) {
    add(
      source.materialId,
      source.pageNo,
      source.content,
      title: source.materialTitle,
      version: source.sourceVersion,
    );
  }
  return sources;
}

String _normalize(String text) => text.replaceAll(RegExp(r'\s+'), '').trim();

/// 把模型给出的下一步建议整理成消息里保存的形式；同一份建议只保留第一次出现。
///
/// 讨论与作答都按建议内容去重，编号按去重后的次序生成；两条路径的编号与条数
/// 因此一致，不会把同一条建议列两遍。
List<ChatNextStep> answerSteps(Iterable<NextStepDraft> nextSteps) => [
  for (final (index, step) in uniqueById(
    nextSteps,
    (step) => step.contentId,
  ).indexed)
    ChatNextStep(
      id: 's${index + 1}',
      title: step.title,
      note: step.note,
      estimatedMinutes: step.estimatedMinutes,
      questionId: step.questionId,
      materialId: step.materialId,
      pageNo: step.pageNo,
    ),
];

/// 从消息里读出仍然有效的记忆卡：已驳回的不出现，已记下的只在回执仍有效时出现。
///
/// 讨论与作答原先各写一遍这段过滤，作答一侧还会把状态不明的卡片当成待确认；
/// 现在两边共用这一条，状态不明、已驳回或回执已撤销的都不再出现，撤销之后
/// 两边展示的卡片一致。没有卡片时不读回执表。
Future<List<MemoryItemView>> memoryItemsInMessages(
  List<ChatMessage> messages,
  Future<Set<String>> Function() activeReceiptIds,
) async {
  final stored = <({String messageId, MemoryDraft draft})>[];
  for (final message in messages) {
    if (message.role != MessageRole.assistant) continue;
    for (final item in message.payload?.memoryItems ?? const <MemoryDraft>[]) {
      if (item.status == MemoryCardStatus.dismissed) continue;
      stored.add((messageId: message.id, draft: item));
    }
  }
  if (stored.isEmpty) return const [];
  final active = await activeReceiptIds();
  final result = <MemoryItemView>[];
  for (final entry in stored) {
    final item = entry.draft;
    if (item.status == MemoryCardStatus.accepted) {
      if (item.receiptId == null || !active.contains(item.receiptId)) {
        continue;
      }
    } else if (item.status != MemoryCardStatus.pending) {
      continue;
    }
    result.add(MemoryItemView.message(messageId: entry.messageId, draft: item));
  }
  return result;
}

Future<({ChatMessage message, AnswerOutcome outcome})> saveUserMemories({
  required ChatMessage assistantMessage,
  required AnswerOutcome outcome,
  required List<MemoryDraft> cards,
  required WriteTransactions transactions,
  required MemoryRepository memories,
  required ActionReceiptRepository receipts,
  required ConversationRepository conversations,
  required ServiceRuntime runtime,
  required int requestEpoch,
  required String? goalId,
  required String? materialId,
  required List<MemorySkip> skipped,
}) async {
  final conversationId = assistantMessage.conversationId;
  final userMemoryDrafts = cards
      .where((card) => card.source == MemorySource.user && !card.tooLong)
      .toList();
  if (userMemoryDrafts.isNotEmpty) {
    try {
      final refreshed = await transactions.run((txn) async {
        ensureAnswerEpoch(runtime, requestEpoch);
        final applied = await applyMemoryDrafts(
          transactions: transactions,
          memories: memories,
          receipts: receipts,
          drafts: userMemoryDrafts,
          sourceKind: MemorySourceKind.user,
          sourceId: assistantMessage.id,
          goalId: goalId,
          materialId: materialId,
          conversationId: conversationId,
          transaction: txn,
          clock: runtime.policy.clock,
        );
        skipped.addAll(applied.skipped);
        final byDraft = Map<MemoryDraft, AppliedChange>.identity();
        for (final change in applied.changes) {
          final draft = change.draft;
          if (draft != null) byDraft[draft] = change;
        }
        for (final entry in userMemoryDrafts) {
          final change = byDraft[entry];
          await conversations.updatePayload(
            assistantMessage.id,
            (payload) =>
                payload.memoryItemStatus(
                  entry.id,
                  change == null
                      ? MemoryCardStatus.dismissed
                      : MemoryCardStatus.accepted,
                  receiptId: change?.receiptId,
                ) ??
                payload,
            transaction: txn,
          );
        }
        return conversations.messageById(assistantMessage.id, transaction: txn);
      });
      if (refreshed != null) assistantMessage = refreshed;
    } catch (_) {
      ensureAnswerEpoch(runtime, requestEpoch);
      outcome = outcome.copyWith(
        notices: [...outcome.notices, Notice.memorySaveFailed],
      );
      final persisted = await conversations.updatePayload(
        assistantMessage.id,
        (payload) => payload.withNotice(Notice.memorySaveFailed),
      );
      if (persisted != null) assistantMessage = persisted;
    }
  }

  return (message: assistantMessage, outcome: outcome);
}
