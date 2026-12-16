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

List<ChatNextStep> answerSteps(List<NextStepDraft> nextSteps) => [
  for (final (index, step) in nextSteps.indexed)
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
