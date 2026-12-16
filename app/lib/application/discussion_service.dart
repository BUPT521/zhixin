import 'dart:convert';

import '../ai/ai_chat_service.dart';
import '../ai/buddy_prompt.dart';
import '../ai/llm_client.dart';
import '../ai/llm_config.dart';
import '../data/asset_store.dart';
import '../data/db/question_undo.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/attempt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/material_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/question_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/chat_message_payload.dart';
import '../domain/models/conversation.dart';
import '../domain/models/evidence.dart';
import '../domain/models/material.dart';
import '../domain/models/memory.dart';
import '../domain/models/question.dart';
import '../domain/models/study.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/content_identity.dart';
import '../domain/rules/notices.dart';
import '../domain/rules/uuid_v7.dart';
import 'answer_outcome.dart';
import 'answer_pipeline.dart';
import 'buddy_actions.dart';
import 'buddy_answer.dart';
import 'context_request.dart';
import 'context_service.dart';
import 'memory_scope_service.dart';
import 'memory_view.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'used_pages.dart';
import 'user_failure.dart';

/// 一次讨论回答的结果：用户消息、搭子回答、状态、跳过记忆与提取产物。
class ChatResult {
  const ChatResult({
    required this.userMessage,
    required this.assistantMessage,
    required this.outcome,
    this.skipped = const [],
    this.nextSteps = const [],
    this.citations = const [],
    this.questionProposals = const [],
  });

  final ChatMessage userMessage;
  final ChatMessage assistantMessage;
  final AnswerOutcome outcome;
  final List<MemorySkip> skipped;
  final List<NextStepDraft> nextSteps;
  final List<Citation> citations;
  final List<QuestionProposalDraft> questionProposals;

  String get reply => outcome.text;
  bool get fromModel => outcome.fromModel;
  bool get stopped => outcome.stopped;
  bool get interrupted => outcome.interrupted;
  bool get modelFailed => outcome.modelFailed;
  List<Notice> get notices => outcome.notices;
}

class PendingSuggestion {
  const PendingSuggestion({
    required this.messageId,
    required this.stepId,
    required this.draft,
  });

  final String messageId;
  final String stepId;
  final NextStepDraft draft;
}

class AcceptedSuggestion {
  const AcceptedSuggestion({required this.item, required this.receiptId});

  final PlanItem item;
  final String receiptId;
}

/// 单流对话工作区的一屏（ADR-0121）：讨论、关联题目、消息、建议、记忆卡与回执。
class ConversationView {
  const ConversationView({
    required this.record,
    required this.goals,
    required this.messages,
    required this.hasOlder,
    this.questions = const [],
    this.pending = const [],
    this.memoryItems = const [],
    this.changes = const [],
  });

  final ConversationRecord? record;
  final List<LearningGoal> goals;
  final List<ChatMessage> messages;
  final bool hasOlder;
  final List<Question> questions;
  final List<PendingSuggestion> pending;
  final List<MemoryItemView> memoryItems;
  final List<AppliedChange> changes;
}

/// 单流对话工作区主服务（ADR-0121 / ADR-0123）。
class DiscussionService {
  DiscussionService({
    required this.conversations,
    this.questions,
    this.attempts,
    required this.ai,
    required this.context,
    required this.memoryScope,
    required this.memories,
    required this.receipts,
    required this.tasks,
    required this.materials,
    required this.runtime,
    required this.transactions,
    required this.cleanupAttachmentPaths,
    AssetStore? assets,
    AttachmentCache? cache,
  }) : assets = assets ?? AssetStore(),
       cache = cache ?? AttachmentCache(filesDir: () => runtime.filesDir);

  final ConversationRepository conversations;
  final QuestionRepository? questions;
  final AttemptRepository? attempts;
  final BuddyAi ai;
  final ContextService context;
  final MemoryScopeService memoryScope;
  final MemoryRepository memories;
  final ActionReceiptRepository receipts;
  final TaskRepository tasks;
  final MaterialRepository materials;
  final ServiceRuntime runtime;
  final AssetStore assets;
  final AttachmentCache cache;
  final WriteTransactions transactions;
  final Future<void> Function(Iterable<String> paths) cleanupAttachmentPaths;

  Future<List<ConversationRecord>> records({
    String? goalId,
    String? materialId,
    bool openOnly = false,
    int? limit = 200,
    ({String updatedAt, String id})? after,
  }) => conversations.list(
    goalId: goalId,
    materialId: materialId,
    openOnly: openOnly,
    limit: limit,
    after: after,
  );

  Future<ConversationRecord?> byId(String id) => conversations.byId(id);

  Stream<ConversationView> watchConversation(
    String id, {
    List<ChatMessage> olderMessages = const [],
  }) => runtime.watch(
    tables: ScreenTables.conversation,
    read: () => conversationView(id, olderMessages: olderMessages),
  );

  Future<ConversationView> conversationView(
    String id, {
    List<ChatMessage> olderMessages = const [],
  }) async {
    final questionsRepo = questions;
    final (record, goals, page, linkedQuestions) = await (
      conversations.byId(id),
      tasks.activeGoals(),
      conversations.historyPage(id),
      questionsRepo == null
          ? Future<List<Question>>.value(const <Question>[])
          : questionsRepo.ofConversation(id),
    ).wait;
    final messages = mergeOlderMessages(olderMessages, page.messages);
    final (memoryItems, changes) = await (
      memoryItemsFromMessages(messages),
      changesFromMessages(messages),
    ).wait;
    return ConversationView(
      record: record,
      goals: goals,
      messages: messages,
      hasOlder: page.hasOlder,
      questions: linkedQuestions,
      pending: pendingSuggestions(messages),
      memoryItems: memoryItems,
      changes: changes,
    );
  }

  static List<ChatMessage> mergeOlderMessages(
    List<ChatMessage> older,
    List<ChatMessage> latest,
  ) {
    final seen = <String>{};
    return [
      for (final message in older)
        if (seen.add(message.id)) message,
      for (final message in latest)
        if (seen.add(message.id)) message,
    ];
  }

  Future<List<ChatMessage>> history(String id) => _promptHistory(id);

  Future<List<ChatMessage>> _promptHistory(
    String conversationId, {
    String? beforeMessageId,
  }) async {
    final recent = <ChatMessage>[];
    var used = 0;
    String? before = beforeMessageId;
    while (used < buddyHistoryCharBudget) {
      final page = await conversations.historyPage(
        conversationId,
        beforeMessageId: before,
        limit: 50,
      );
      if (page.messages.isEmpty) break;
      recent.insertAll(0, page.messages);
      for (final message in page.messages) {
        used += message.content.trim().isEmpty ? 7 : message.content.length + 1;
      }
      if (!page.hasOlder) break;
      before = page.messages.first.id;
    }
    final first = await conversations.firstUserMessage(conversationId);
    if (first == null || recent.any((message) => message.id == first.id)) {
      return recent;
    }
    if (beforeMessageId != null && first.id.compareTo(beforeMessageId) >= 0) {
      return recent;
    }
    return [first, ...recent];
  }

  Future<({List<ChatMessage> messages, bool hasOlder})> historyPage(
    String id, {
    String? beforeMessageId,
    int limit = 50,
  }) => conversations.historyPage(
    id,
    beforeMessageId: beforeMessageId,
    limit: limit,
  );

  Future<List<ChatMessage>> messagesForSearch(String conversationId) =>
      conversations.messages(conversationId);

  Future<String> createConversation({
    String? title,
    String? goalId,
    String? materialId,
  }) => conversations.create(
    title: title,
    goalId: goalId,
    materialId: materialId,
  );

  Future<ChatResult> reply({
    String? conversationId,
    String text = '',
    List<String> imagePaths = const [],
    bool repeatLast = false,
    String? materialId,
    int? pageNo,
    String? goalId,
    String? questionId,
    String? attemptId,
    Set<String> broughtIdentities = const {},
    void Function(ChatMessage message)? onUserMessage,
    void Function(String text)? onPartial,
    LlmCancelToken? cancelToken,
  }) {
    if (conversationId == null) {
      if (repeatLast) throw const UserFailure('新讨论没有可以重新回答的问题');
      return _openConversation(
        text: text,
        imagePaths: imagePaths,
        materialId: materialId,
        pageNo: pageNo,
        goalId: goalId,
        questionId: questionId,
        attemptId: attemptId,
        broughtIdentities: broughtIdentities,
        onUserMessage: onUserMessage,
        onPartial: onPartial,
        cancelToken: cancelToken,
      );
    }
    if (repeatLast) {
      return _repeatLast(
        conversationId: conversationId,
        pageNo: pageNo,
        onPartial: onPartial,
        cancelToken: cancelToken,
      );
    }
    return _continueConversation(
      conversationId: conversationId,
      text: text,
      imagePaths: imagePaths,
      pageNo: pageNo,
      questionId: questionId,
      attemptId: attemptId,
      broughtIdentities: broughtIdentities,
      onUserMessage: onUserMessage,
      onPartial: onPartial,
      cancelToken: cancelToken,
    );
  }

  Future<ChatResult> _openConversation({
    required String text,
    required List<String> imagePaths,
    required String? materialId,
    required int? pageNo,
    required String? goalId,
    required String? questionId,
    required String? attemptId,
    required Set<String> broughtIdentities,
    required void Function(ChatMessage message)? onUserMessage,
    required void Function(String text)? onPartial,
    required LlmCancelToken? cancelToken,
  }) async {
    final trimmed = text.trim();
    final paths = _cleanPaths(imagePaths);
    if (trimmed.isEmpty && paths.isEmpty) {
      throw const UserFailure('请输入问题或添加图片');
    }
    final id = await conversations.create(
      goalId: goalId,
      materialId: materialId,
    );
    return _continueConversation(
      conversationId: id,
      text: trimmed,
      imagePaths: paths,
      pageNo: pageNo,
      questionId: questionId,
      attemptId: attemptId,
      broughtIdentities: broughtIdentities,
      onUserMessage: onUserMessage,
      onPartial: onPartial,
      cancelToken: cancelToken,
    );
  }

  Future<ChatResult> _continueConversation({
    required String conversationId,
    required String text,
    required List<String> imagePaths,
    int? pageNo,
    String? questionId,
    String? attemptId,
    required Set<String> broughtIdentities,
    required void Function(ChatMessage message)? onUserMessage,
    required void Function(String text)? onPartial,
    required LlmCancelToken? cancelToken,
  }) async {
    final requestEpoch = runtime.dataEpoch;
    final trimmed = text.trim();
    final paths = _cleanPaths(imagePaths);
    if (trimmed.isEmpty && paths.isEmpty) {
      throw const UserFailure('请输入消息内容或添加图片');
    }
    final record = await conversations.byId(conversationId);
    if (record == null) throw const UserFailure('未找到这条讨论');
    final needsReopen = !record.open;

    final before = await _promptHistory(conversationId);
    final ingested = await cache.ingest(paths);
    late final ChatMessage userMessage;
    try {
      userMessage = await transactions.run((txn) async {
        ensureAnswerEpoch(runtime, requestEpoch);
        if (needsReopen) {
          await conversations.reopen(conversationId, transaction: txn);
        }
        for (final item in ingested.pending) {
          await assets.putBytes(txn.executor, item.hash, item.bytes);
        }
        return conversations.append(
          conversationId,
          role: MessageRole.user,
          questionId: questionId,
          attemptId: attemptId,
          content: trimmed,
          imageHashes: ingested.refs,
          transaction: txn,
        );
      });
    } finally {
      ingested.markSettled();
    }
    onUserMessage?.call(userMessage);
    return _answer(
      conversationId: conversationId,
      record: record,
      text: trimmed,
      imageRefs: ingested.refs,
      hasImages: paths.isNotEmpty,
      pageNo: pageNo,
      questionId: questionId,
      attemptId: attemptId,
      history: before,
      requestEpoch: requestEpoch,
      userMessage: userMessage,
      broughtIdentities: broughtIdentities,
      onPartial: onPartial,
      cancelToken: cancelToken,
    );
  }

  Future<ChatResult> _repeatLast({
    required String conversationId,
    int? pageNo,
    required void Function(String text)? onPartial,
    required LlmCancelToken? cancelToken,
  }) async {
    final requestEpoch = runtime.dataEpoch;
    final record = await conversations.byId(conversationId);
    if (record == null) throw const UserFailure('未找到这条讨论');
    if (!record.open) await conversations.reopen(conversationId);
    final read = await readModelConfig(
      ai,
      recordFailure: runtime.recordFailure,
    );
    final config = read.config;
    if (config == null || !config.isConfigured) {
      throw const LlmException(LlmFailure.notConfigured, '还没有登录知新服务');
    }
    final userMessage = await conversations.lastUserMessage(conversationId);
    if (userMessage == null) {
      throw const UserFailure('这条讨论还没有可以重新回答的问题');
    }
    return _answer(
      conversationId: conversationId,
      record: record,
      text: userMessage.content,
      imageRefs: userMessage.imageHashes,
      hasImages: userMessage.hasImages,
      pageNo: pageNo,
      questionId: userMessage.questionId,
      attemptId: userMessage.attemptId,
      reusedPageKeys: await _usedPagesOfLatestAnswer(conversationId),
      history: await _promptHistory(
        conversationId,
        beforeMessageId: userMessage.id,
      ),
      requestEpoch: requestEpoch,
      userMessage: userMessage,
      config: config,
      onPartial: onPartial,
      cancelToken: cancelToken,
    );
  }

  Future<ChatResult> _answer({
    required String conversationId,
    required ConversationRecord record,
    required String text,
    required List<String> imageRefs,
    required bool hasImages,
    int? pageNo,
    String? questionId,
    String? attemptId,
    required List<ChatMessage> history,
    required int requestEpoch,
    required ChatMessage userMessage,
    Set<String> broughtIdentities = const {},
    List<(String, int)> reusedPageKeys = const [],
    LlmConfig? config,
    void Function(String text)? onPartial,
    LlmCancelToken? cancelToken,
  }) async {
    final resolved = await memoryScope.resolve(conversationId, record: record);
    Question? activeQuestion;
    Attempt? activeAttempt;
    if (questionId != null && questions != null) {
      activeQuestion = await questions!.load(questionId);
    }
    if (attemptId != null && attempts != null) {
      activeAttempt = await attempts!.byId(attemptId);
    }

    final facts = await context.load(
      ContextRequest(
        question: activeQuestion,
        attempt: activeAttempt,
        mode: BuddyMode.chat,
        goalId: resolved.goalId,
        materialId: record.materialId,
        pageNo: pageNo ?? activeQuestion?.pageNo,
        conversationId: conversationId,
        query: text,
        broughtIdentities: broughtIdentities,
        reusedPageKeys: reusedPageKeys,
      ),
    );
    final earlierImages = imageRefs.isNotEmpty
        ? const <String>[]
        : (history.reversed
                  .where(
                    (message) =>
                        message.role == MessageRole.user && message.hasImages,
                  )
                  .firstOrNull
                  ?.imageHashes ??
              const <String>[]);
    final sentImages = imageRefs.isNotEmpty ? imageRefs : earlierImages;

    final run = await runAnswer(
      ai: ai,
      filesDir: () => runtime.filesDir,
      runtime: runtime,
      requestEpoch: requestEpoch,
      context: facts,
      history: history,
      prompt: text,
      text: text,
      imagePaths: sentImages,
      inputMessageId: userMessage.identity,
      config: config,
      onPartial: onPartial,
      cancelToken: cancelToken,
    );

    var outcome = run.outcome;
    final skipped = <MemorySkip>[];
    var nextSteps = const <NextStepDraft>[];
    var citations = const <Citation>[];
    var proposals = const <QuestionProposalDraft>[];

    if (run.run.notSent) {
      if (run.run.config?.isConfigured ?? false) {
        outcome = outcome.copyWith(text: '图片已保存在本次讨论中。请重新选择可读取的图片，或输入文字继续。');
      }
    } else if (run.usable && run.answer != null) {
      nextSteps = uniqueById(
        run.answer!.nextSteps,
        (draft) => draft.contentId,
      ).toList(growable: false);
      proposals = run.answer!.questionProposals;
      citations = await _verifyCitations(
        run.answer!.citations,
        sources: _citationSources(facts, run.answer!.providedSources),
      );
    }

    final cards = memoryCards(
      run.usable ? run.answer!.memories : const <MemoryDraft>[],
    );
    skipped.addAll(cards.skipped);
    final memoryItems = <MemoryDraft>[];
    final userMemoryDrafts = <({String itemId, MemoryDraft draft})>[];
    for (final card in cards.cards) {
      memoryItems.add(card);
      if (card.source == MemorySource.user && !card.tooLong) {
        userMemoryDrafts.add((itemId: card.id, draft: card));
      }
    }

    var assistantMessage = await transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      return conversations.append(
        conversationId,
        role: MessageRole.assistant,
        questionId: questionId,
        attemptId: attemptId,
        content: outcome.text,
        payload: ChatMessagePayload(
          fromModel: outcome.fromModel,
          stopped: outcome.stopped,
          interrupted: outcome.interrupted,
          modelFailed: outcome.modelFailed,
          failureName: outcome.modelFailed ? outcome.failure?.name : null,
          quotaReason: outcome.modelFailed ? outcome.quotaReason?.name : null,
          notices: outcome.notices,
          memoryItems: memoryItems,
          nextSteps: [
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
          ],
          citations: citations,
          questionProposals: [
            for (final (index, q) in proposals.indexed)
              ChatQuestionProposal(
                id: 'q${index + 1}',
                stem: q.stem,
                referenceSolution: q.referenceSolution,
                suggestedTags: q.suggestedTags,
                materialId: q.materialId,
                pageNo: q.pageNo,
                imageHashes: q.imageHashes,
              ),
          ],
          usedPages: run.usedPages,
        ),
        transaction: txn,
      );
    });

    if (userMemoryDrafts.isNotEmpty) {
      try {
        final refreshed = await transactions.run((txn) async {
          ensureAnswerEpoch(runtime, requestEpoch);
          final applied = await applyMemoryDrafts(
            transactions: transactions,
            memories: memories,
            receipts: receipts,
            drafts: [for (final entry in userMemoryDrafts) entry.draft],
            sourceKind: MemorySourceKind.user,
            sourceId: assistantMessage.id,
            goalId: resolved.goalId,
            materialId: resolved.materialId,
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
            final change = byDraft[entry.draft];
            if (change == null) {
              await _setMemoryCardStatus(
                assistantMessage.id,
                entry.itemId,
                status: MemoryCardStatus.dismissed,
                transaction: txn,
              );
              continue;
            }
            await _setMemoryCardStatus(
              assistantMessage.id,
              entry.itemId,
              status: MemoryCardStatus.accepted,
              receiptId: change.receiptId,
              transaction: txn,
            );
          }
          return conversations.messageById(
            assistantMessage.id,
            transaction: txn,
          );
        });
        if (refreshed != null) assistantMessage = refreshed;
      } catch (_) {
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

    return ChatResult(
      userMessage: userMessage,
      assistantMessage: assistantMessage,
      outcome: outcome,
      skipped: skipped,
      nextSteps: nextSteps,
      citations: citations,
      questionProposals: proposals,
    );
  }

  Future<void> _setMemoryCardStatus(
    String messageId,
    String itemId, {
    required MemoryCardStatus status,
    String? receiptId,
    WriteTransaction? transaction,
  }) async {
    await conversations.updatePayload(
      messageId,
      (payload) =>
          payload.memoryItemStatus(itemId, status, receiptId: receiptId) ??
          payload,
      transaction: transaction,
    );
  }

  Future<WriteResult> setGoal(String conversationId, String? goalId) async {
    if (goalId != null) {
      final goal = await tasks.goalById(goalId);
      if (goal == null) throw const UserFailure('未找到这个目标');
    }
    return transactions.run((txn) async {
      await conversations.setGoal(conversationId, goalId, transaction: txn);
      return txn.result();
    });
  }

  Future<WriteResult> setMaterial(
    String conversationId, {
    required String? materialId,
  }) async {
    if (materialId != null) {
      final material = await materials.byId(materialId);
      if (material == null) throw const UserFailure('未找到这份材料');
    }
    return transactions.run((txn) async {
      await conversations.setMaterial(
        conversationId,
        materialId: materialId,
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> end(String conversationId) =>
      transactions.run((txn) async {
        await conversations.end(conversationId, transaction: txn);
        return txn.result();
      });

  /// 软删除讨论；题目与记忆保留。
  Future<WriteResult> clear(String conversationId) async {
    var paths = const <String>[];
    final result = await transactions.run((txn) async {
      final deletionId = newUuidV7();
      paths = await conversations.delete(
        conversationId,
        deletionId: deletionId,
        transaction: txn,
      );
      await receipts.create(
        actionKind: 'delete_conversation',
        summary: '删除讨论记录',
        undoPayloadJson: jsonEncode({
          'op': 'soft_delete',
          'table': 'conversation',
          'deletion_id': deletionId,
          'row_id': conversationId,
        }),
        conversationId: conversationId,
        transaction: txn,
      );
      return txn.result();
    });
    await cleanupAttachmentPaths(paths);
    return result;
  }

  /// 将消息内的题目提案收编为独立题目实体（ADR-0123 第 1 条）。
  Future<String> acceptQuestionProposal({
    required String conversationId,
    required String messageId,
    required QuestionProposalDraft proposal,
    String? proposalId,
  }) async {
    final qRepo = questions;
    if (qRepo == null) throw const UserFailure('题库服务未启用');
    final epoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, epoch);
      final record = await conversations.byId(conversationId, transaction: txn);
      if (record == null) throw const UserFailure('未找到这条讨论');
      final message = await conversations.messageById(
        messageId,
        transaction: txn,
      );
      if (message == null ||
          message.conversationId != conversationId ||
          message.role != MessageRole.assistant) {
        throw const UserFailure('未找到这条题目提案');
      }
      final items =
          message.payload?.questionProposals ?? const <ChatQuestionProposal>[];
      final matches = items.where(
        (item) => proposalId == null
            ? item.stem == proposal.stem.trim()
            : proposalId.isNotEmpty && item.id == proposalId,
      );
      final saved = matches.singleOrNull;
      if (saved == null) throw const UserFailure('题目提案不明确，请重新选择');
      if (saved.acceptedQuestionId != null) throw const UserFailure('这道题已收入题库');
      final questionId = newUuidV7();
      final undo = QuestionUndo(txn);
      await undo.capture(
        questionId: questionId,
        messageId: messageId,
        goalId: record.goalId,
        tagNames: saved.suggestedTags,
      );
      await qRepo.create(
        id: questionId,
        goalId: record.goalId,
        conversationId: conversationId,
        originMessageId: messageId,
        materialId: saved.materialId ?? record.materialId,
        pageNo: saved.pageNo,
        stem: saved.stem,
        imageHashes: saved.imageHashes,
        referenceSolution: saved.referenceSolution,
        transaction: txn,
      );
      if (saved.suggestedTags.isNotEmpty) {
        await qRepo.setTags(
          questionId,
          saved.suggestedTags,
          goalId: record.goalId,
          transaction: txn,
        );
      }
      if (attempts != null) {
        final attempt = await attempts!.ensureOpen(
          questionId,
          sourceMessageId: messageId,
          transaction: txn,
        );
        undo.createdAttempt(attempt.id);
      }
      final receiptId = newUuidV7();
      final summary = '收入题目：${saved.stem}';
      await conversations.updatePayload(
        messageId,
        (payload) => payload.copyWith(
          operations: [
            ...payload.operations,
            ChatOperationReceipt(receiptId: receiptId, text: summary),
          ],
          questionProposals: [
            for (final item in items)
              if (identical(item, saved))
                ChatQuestionProposal(
                  id: item.id,
                  stem: item.stem,
                  materialId: item.materialId,
                  pageNo: item.pageNo,
                  imageHashes: item.imageHashes,
                  referenceSolution: item.referenceSolution,
                  suggestedTags: item.suggestedTags,
                  acceptedQuestionId: questionId,
                )
              else
                item,
          ],
        ),
        transaction: txn,
      );
      await receipts.create(
        receiptId: receiptId,
        actionKind: 'add_question',
        summary: summary,
        undoPayloadJson: await undo.encode(),
        conversationId: conversationId,
        transaction: txn,
      );
      return questionId;
    });
  }

  /// 接受一条下一步建议：创建轻量待办事项，记下回执并在原消息里标记已接受。
  Future<AcceptedSuggestion> acceptNextStep({
    required String conversationId,
    required String messageId,
    required NextStepDraft draft,
    String? stepId,
    String? goalId,
    bool start = false,
  }) async {
    return transactions.run((txn) async {
      final record = await conversations.byId(conversationId, transaction: txn);
      if (record == null) throw const UserFailure('未找到这条讨论');
      if (goalId != null) {
        final goal = await tasks.goalById(goalId, transaction: txn);
        if (goal == null) throw const UserFailure('未找到这个目标');
        if (!goal.active) throw const UserFailure('这个目标已暂停，请先恢复后再添加事项');
      }

      final message = await conversations.messageById(
        messageId,
        transaction: txn,
      );
      if (message == null || message.conversationId != conversationId) {
        throw const UserFailure('未找到这条建议');
      }
      final payload = message.payload ?? const ChatMessagePayload();
      final saved = payload.nextSteps
          .where(
            (item) =>
                stepId == null ? item.title == draft.title : item.id == stepId,
          )
          .singleOrNull;
      if (saved == null || message.role != MessageRole.assistant) {
        throw const UserFailure('未找到唯一的下一步建议，请重新选择');
      }
      if (payload.isStepHandled(saved.id, saved.title)) {
        final accepted =
            payload.acceptedStepIds.contains(saved.id) ||
            (payload.acceptedStepIds.isEmpty &&
                payload.acceptedTitles.contains(saved.title));
        throw UserFailure(accepted ? '这条建议已保存为事项' : '这条建议已暂缓');
      }

      final id = await tasks.createItem(
        title: saved.title,
        goalId: goalId,
        conversationId: conversationId,
        questionId: saved.questionId,
        materialId: saved.materialId ?? record.materialId,
        pageNo: saved.pageNo,
        note: saved.note ?? '',
        status: start ? PlanItemStatus.doing : PlanItemStatus.todo,
        estimatedMinutes: saved.estimatedMinutes,
        transaction: txn,
      );
      final receiptId = await receipts.create(
        actionKind: 'add_plan_item',
        summary: '已添加事项：${saved.title}',
        undoPayloadJson: jsonEncode({
          'op': 'undo_create',
          'table': 'plan_item',
          'row_id': id,
        }),
        conversationId: conversationId,
        transaction: txn,
      );
      await conversations.updatePayload(
        messageId,
        (current) => current.acceptedStep(
          saved.title,
          stepId: saved.id,
          receiptId: receiptId,
        ),
        transaction: txn,
      );
      final item = await tasks.byId(id, transaction: txn);
      if (item == null) throw const UserFailure('学习事项保存失败');
      return AcceptedSuggestion(item: item, receiptId: receiptId);
    });
  }

  static List<PendingSuggestion> pendingSuggestions(
    List<ChatMessage> messages,
  ) {
    final result = <PendingSuggestion>[];
    for (final message in messages) {
      if (message.role != MessageRole.assistant) continue;
      final payload = message.payload;
      if (payload == null) continue;
      for (final step in payload.nextSteps) {
        if (payload.isStepHandled(step.id, step.title)) continue;
        result.add(
          PendingSuggestion(
            messageId: message.id,
            stepId: step.id,
            draft: NextStepDraft(
              title: step.title,
              note: step.note,
              estimatedMinutes: step.estimatedMinutes,
              questionId: step.questionId,
              materialId: step.materialId,
              pageNo: step.pageNo,
            ),
          ),
        );
      }
    }
    return result;
  }

  Future<void> dismissNextStep({
    required String conversationId,
    required String messageId,
    required String title,
    String? stepId,
  }) async {
    final message = await conversations.messageById(messageId);
    if (message == null || message.conversationId != conversationId) {
      throw const UserFailure('未找到这条建议');
    }
    final payload = message.payload ?? const ChatMessagePayload();
    final accepted = stepId == null
        ? payload.acceptedTitles.contains(title)
        : payload.acceptedStepIds.contains(stepId);
    if (accepted) {
      throw const UserFailure('这条建议已保存为事项');
    }
    await conversations.updatePayload(
      messageId,
      (current) => current.dismissedStep(title, stepId: stepId),
    );
  }

  Future<List<MemoryItemView>> memoryItemsFromMessages(
    List<ChatMessage> messages,
  ) async {
    final stored = <({String messageId, MemoryDraft draft})>[];
    for (final message in messages) {
      if (message.role != MessageRole.assistant) continue;
      for (final item
          in message.payload?.memoryItems ?? const <MemoryDraft>[]) {
        stored.add((messageId: message.id, draft: item));
      }
    }
    if (stored.isEmpty) return const [];
    final activeIds = await _activeReceiptIds();
    final result = <MemoryItemView>[];
    for (final entry in stored) {
      final item = entry.draft;
      if (item.status == MemoryCardStatus.dismissed) continue;
      if (item.status == MemoryCardStatus.accepted) {
        if (item.receiptId == null || !activeIds.contains(item.receiptId)) {
          continue;
        }
      } else if (item.status != MemoryCardStatus.pending) {
        continue;
      }
      result.add(
        MemoryItemView.message(messageId: entry.messageId, draft: item),
      );
    }
    return result;
  }

  Future<Set<String>> _activeReceiptIds() async {
    final active = await receipts.active();
    return {for (final item in active) item.id};
  }

  Future<AcceptedMemory> acceptMemoryItem({
    required String conversationId,
    required String messageId,
    required String itemId,
  }) async {
    final resolved = await memoryScope.resolve(conversationId);
    return transactions.run((txn) async {
      final record = await conversations.byId(conversationId, transaction: txn);
      if (record == null) throw const UserFailure('未找到这条讨论');
      final message = await conversations.messageById(
        messageId,
        transaction: txn,
      );
      if (message == null || message.conversationId != conversationId) {
        throw const UserFailure('未找到这条记忆');
      }
      final item = message.payload?.memoryItem(itemId);
      if (item == null) throw const UserFailure('未找到这条记忆');
      if (item.status == MemoryCardStatus.accepted) {
        return const AcceptedMemory(applied: true, notice: '这条记忆已经处理。');
      }
      if (item.status != MemoryCardStatus.pending) {
        throw const UserFailure('这条记忆已经处理');
      }

      return confirmMemoryDraft(
        transaction: txn,
        transactions: transactions,
        memories: memories,
        receipts: receipts,
        draft: item,
        sourceKind: item.source == MemorySource.user
            ? MemorySourceKind.user
            : MemorySourceKind.conversation,
        sourceId: messageId,
        goalId: resolved.goalId,
        materialId: resolved.materialId,
        conversationId: conversationId,
        clock: runtime.policy.clock,
        recordStatus: (status, receiptId) => _setMemoryCardStatus(
          messageId,
          itemId,
          status: status,
          receiptId: receiptId,
          transaction: txn,
        ),
      );
    });
  }

  Future<void> dismissMemoryItem({
    required String conversationId,
    required String messageId,
    required String itemId,
  }) async {
    final message = await conversations.messageById(messageId);
    if (message == null || message.conversationId != conversationId) {
      throw const UserFailure('未找到这条记忆');
    }
    final item = message.payload?.memoryItem(itemId);
    if (item == null) throw const UserFailure('未找到这条记忆');
    if (item.status != MemoryCardStatus.pending) {
      throw const UserFailure('这条记忆已经处理');
    }
    await _setMemoryCardStatus(
      messageId,
      itemId,
      status: MemoryCardStatus.dismissed,
    );
  }

  Future<List<AppliedChange>> changesFromMessages(
    List<ChatMessage> messages,
  ) async {
    final ops = <ChatOperationReceipt>[
      for (final message in messages) ...?message.payload?.operations,
    ];
    if (ops.isEmpty) return const [];
    final activeIds = await _activeReceiptIds();
    return [
      for (final receipt in ops)
        if (activeIds.contains(receipt.receiptId))
          AppliedChange(receiptId: receipt.receiptId, text: receipt.text),
    ];
  }

  static List<Citation> citationsOf(ChatMessage message) =>
      message.payload?.citations ?? const [];

  static Map<(String, int), CitationSource> _citationSources(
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

  Future<List<(String, int)>> _usedPagesOfLatestAnswer(
    String conversationId,
  ) async {
    final latest = await conversations.recent(conversationId, limit: 1);
    if (latest.isEmpty || latest.last.role != MessageRole.assistant) {
      return const [];
    }
    return reusedPageKeysOf(
      latest.last.payload?.usedPages ?? const <ChatUsedPage>[],
    );
  }

  Future<List<Citation>> _verifyCitations(
    List<CitationDraft> drafts, {
    required Map<(String, int), CitationSource> sources,
  }) async {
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
      final verified = _normalize(page.content)
          .contains(_normalize(draft.quote));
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

  static List<String> _cleanPaths(List<String> paths) => {
    for (final path in paths)
      if (path.trim().isNotEmpty) path.trim(),
  }.toList(growable: false);

  static String _normalize(String text) =>
      text.replaceAll(RegExp(r'\s+'), '').trim();
}
