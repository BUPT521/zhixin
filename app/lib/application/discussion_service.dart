import '../ai/ai_chat_service.dart';
import '../ai/buddy_prompt.dart';
import '../ai/llm_client.dart';
import '../ai/llm_config.dart';
import '../data/asset_store.dart';
import '../data/db/undo_changes.dart';

import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/attempt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/link_repository.dart' show putLink;
import '../data/repository/material_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/question_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/action_receipt.dart' show ReceiptState;
import '../domain/models/chat_message.dart';
import '../domain/models/chat_message_payload.dart';
import '../domain/models/conversation.dart';
import '../domain/models/material.dart';
import '../domain/models/memory.dart';
import '../domain/models/question.dart';
import '../domain/models/source_excerpt.dart';
import '../domain/models/study.dart';
import '../domain/models/write_result.dart';
import '../domain/models/zhixin_link.dart';
import '../domain/rules/notices.dart';
import '../domain/rules/text.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/uuid_v5.dart';
import '../domain/rules/uuid_v7.dart';
import 'answer_outcome.dart';
import 'answer_pipeline.dart';
import 'answer_storage.dart';
import 'buddy_actions.dart';
import 'buddy_answer.dart';
import 'context_service.dart';
import 'material_service.dart' show MaterialService;
import 'memory_recall.dart';
import 'memory_view.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'user_failure.dart';

/// 一次讨论回答的结果：用户消息、搭子回答、状态、跳过记忆与提取产物。
class ChatResult {
  const ChatResult({
    required this.userMessage,
    required this.assistantMessage,
    required this.outcome,
    this.skipped = const [],
    this.citations = const [],
    this.questionProposals = const [],
  });

  final ChatMessage userMessage;
  final ChatMessage assistantMessage;
  final AnswerOutcome outcome;
  final List<MemorySkip> skipped;
  final List<Citation> citations;
  final List<QuestionProposalDraft> questionProposals;

  String get reply => outcome.text;
  bool get fromModel => outcome.fromModel;
  bool get stopped => outcome.stopped;
  bool get interrupted => outcome.interrupted;
  bool get modelFailed => outcome.modelFailed;
  List<Notice> get notices => outcome.notices;
}

/// 把一条讨论消息转存成笔记（材料）的结果。
///
/// [created] 为真表示这次新建了一份笔记；为假且 [appended] 也为假，表示这条
/// 消息此前已经转存过，[materialId] 是原来那份笔记，界面据此提示“已经转存”并
/// 打开原笔记，不再写入第二份；[appended] 为真表示这次把正文追加进了 [materialId]。
class SavedNote {
  const SavedNote({
    required this.materialId,
    required this.receiptId,
    required this.created,
    this.appended = false,
    this.title = '',
  });

  final String materialId;
  final String receiptId;
  final bool created;
  final bool appended;

  /// 笔记标题；新建时是这次写定的标题，追加时是那份笔记原来的标题。
  final String title;
}

/// 一条还没有收入题库的题目提案。
///
/// 提案按消息里的编号定位：同一条消息可以有两道题干相同、页码不同的题，
/// 只按题干收取时无法判断指哪一道，所以界面与用例层都带上 [proposalId]。
class PendingQuestionProposal {
  const PendingQuestionProposal({
    required this.messageId,
    required this.proposalId,
    required this.draft,
  });

  final String messageId;
  final String proposalId;
  final QuestionProposalDraft draft;
}

/// 单流对话工作区的一屏（ADR-0121）：讨论、关联题目、消息、提案、记忆卡与回执。
class ConversationView {
  const ConversationView({
    required this.record,
    required this.goals,
    required this.messages,
    required this.hasOlder,
    this.questions = const [],
    this.proposals = const [],
    this.memoryItems = const [],
    this.changes = const [],
    this.materialTitles = const {},
    this.threadQuestion,
    this.threadOrigin,
    this.threadOriginMissing = false,
  });

  final ConversationRecord? record;
  final List<Tag> goals;
  final List<ChatMessage> messages;
  final bool hasOlder;
  final List<Question> questions;
  final List<PendingQuestionProposal> proposals;
  final List<MemoryItemView> memoryItems;
  final List<AppliedChange> changes;

  /// 提案引用到的材料主键到标题的映射；材料已删除或读不到时省略。
  final Map<String, String> materialTitles;

  /// 这条讨论是某次作答的求助线程时，对应的题目；自由讨论为空。
  final Question? threadQuestion;

  /// 求助线程对应的题目来自哪条讨论；题目没有来源讨论时为空。
  final ConversationRecord? threadOrigin;

  /// 题目带有来源讨论链接，但那条讨论已被删除。
  final bool threadOriginMissing;
}

/// 单流对话工作区主服务（ADR-0121 / ADR-0123）。
class DiscussionService {
  DiscussionService({
    required this.conversations,
    this.questions,
    this.attempts,
    required this.ai,
    required this.context,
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
    int? limit = 200,
    ({String updatedAt, String id})? after,
  }) => conversations.list(
    goalId: goalId,
    materialId: materialId,
    limit: limit,
    after: after,
  );

  Future<ConversationRecord?> byId(String id) => conversations.byId(id);

  /// 按消息标识找到它所属的讨论。
  ///
  /// 记忆的来源存的是消息标识（接受记忆卡片时写入），记忆查找面板用它写出来源
  /// 讨论的标题；消息或它所在的讨论已经删除时返回空，面板退回只写来源类型。
  Future<ConversationRecord?> conversationOfMessage(String messageId) async {
    final message = await conversations.messageById(messageId);
    if (message == null) return null;
    return conversations.byId(message.conversationId);
  }

  /// 按记忆出处的站内链接找到来源讨论。
  ///
  /// 会话链接可以带精确消息（`#messageId`）：先按消息定位所属讨论，消息已删除
  /// 时再退回会话主键；两者都不在时返回空，面板写“来源已删除”。
  Future<ConversationRecord?> conversationOfLink(ZhixinLink link) async {
    if (link.kind != ZhixinLinkKind.conversation) return null;
    final messageId = link.messageId;
    if (messageId != null) {
      final viaMessage = await conversationOfMessage(messageId);
      if (viaMessage != null) return viaMessage;
    }
    return conversations.byId(link.id);
  }

  Stream<ConversationView> watchConversation(
    String id, {
    List<ChatMessage> olderMessages = const [],
    String? throughMessageId,
  }) => runtime.watch(
    tables: ScreenTables.conversation,
    read: () => conversationView(
      id,
      olderMessages: olderMessages,
      throughMessageId: throughMessageId,
    ),
  );

  Future<ConversationView> conversationView(
    String id, {
    List<ChatMessage> olderMessages = const [],
    String? throughMessageId,
  }) async {
    final questionsRepo = questions;
    final (record, goals, page, linkedQuestions) = await (
      conversations.byId(id),
      tasks.activeGoals(),
      conversations.historyPage(id, throughMessageId: throughMessageId),
      questionsRepo == null
          ? Future<List<Question>>.value(const <Question>[])
          : questionsRepo.ofConversation(id),
    ).wait;
    final messages = mergeOlderMessages(olderMessages, page.messages);
    // 补齐已采纳提案指向但起源不在本讨论的题目（例如“追加到已有题目”），
    // 并让已删除的原题能明确显示为“题目已删除”。
    final resolvedQuestions = <Question>[...linkedQuestions];
    if (questionsRepo != null) {
      final knownQuestionIds = {for (final q in resolvedQuestions) q.id};
      for (final message in messages) {
        for (final proposal in message.payload?.questionProposals ?? const []) {
          final targetId = proposal.acceptedQuestionId;
          if (targetId == null || !knownQuestionIds.add(targetId)) continue;
          final loaded = await questionsRepo.load(targetId);
          if (loaded != null) resolvedQuestions.add(loaded);
        }
      }
    }
    final (memoryItems, changes) = await (
      memoryItemsFromMessages(messages),
      changesFromMessages(messages),
    ).wait;
    // 求助线程按 conversation.attempt_id 找到本次作答的题目，不再从消息里
    // 的题目标识猜；题目自身的来源讨论链接给出回看入口，链接目标已删除时
    // 只保留事实，由界面写“来源已删除”。
    Question? threadQuestion;
    ConversationRecord? threadOrigin;
    var threadOriginMissing = false;
    final attemptId = record?.attemptId;
    if (attemptId != null && attempts != null && questionsRepo != null) {
      final attempt = await attempts!.byId(attemptId);
      if (attempt != null) {
        threadQuestion = await questionsRepo.load(attempt.questionId);
        final link = threadQuestion?.originLink;
        if (link != null) {
          threadOrigin = await conversationOfLink(link);
          threadOriginMissing = threadOrigin == null;
        }
      }
    }
    final proposals = pendingQuestionProposals(messages);
    final materialTitles = <String, String>{};
    final recordMaterialId = record?.materialId;
    final recordMaterialTitle = record?.materialTitle?.trim() ?? '';
    if (recordMaterialId != null && recordMaterialTitle.isNotEmpty) {
      materialTitles[recordMaterialId] = recordMaterialTitle;
    }
    final proposalMaterialIds = {
      for (final proposal in proposals)
        if (proposal.draft.materialId != null &&
            proposal.draft.materialId!.isNotEmpty &&
            !materialTitles.containsKey(proposal.draft.materialId!))
          proposal.draft.materialId!,
    };
    for (final materialId in proposalMaterialIds) {
      final material = await materials.byId(materialId);
      final title = material?.title.trim() ?? '';
      if (title.isNotEmpty) materialTitles[materialId] = title;
    }
    return ConversationView(
      record: record,
      goals: goals,
      messages: messages,
      hasOlder: page.hasOlder,
      questions: resolvedQuestions,
      proposals: proposals,
      memoryItems: memoryItems,
      changes: changes,
      materialTitles: materialTitles,
      threadQuestion: threadQuestion,
      threadOrigin: threadOrigin,
      threadOriginMissing: threadOriginMissing,
    );
  }

  /// 把消息里还没有接受的题目提案摊平成时间线条目。
  ///
  /// 已收入题库的提案带 [ChatQuestionProposal.acceptedQuestionId]，暂缓的带
  /// [ChatQuestionProposal.deferred]，两者都不再出现在待确认位置；卡片是否显示
  /// 只看持久化记录，重开讨论或重启应用后结论一致。
  static List<PendingQuestionProposal> pendingQuestionProposals(
    List<ChatMessage> messages,
  ) {
    final result = <PendingQuestionProposal>[];
    for (final message in messages) {
      if (message.role != MessageRole.assistant) continue;
      final payload = message.payload;
      if (payload == null) continue;
      for (final proposal in payload.questionProposals) {
        if (proposal.acceptedQuestionId != null || proposal.deferred) continue;
        result.add(
          PendingQuestionProposal(
            messageId: message.id,
            proposalId: proposal.id,
            draft: QuestionProposalDraft(
              title: proposal.title,
              stem: proposal.stem,
              referenceSolution: proposal.referenceSolution,
              suggestedTags: proposal.suggestedTags,
              materialId: proposal.materialId,
              pageNo: proposal.pageNo,
              imageHashes: proposal.imageHashes,
            ),
          ),
        );
      }
    }
    return result;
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

  Future<ChatResult> reply({
    String? conversationId,
    String text = '',
    List<String> imagePaths = const [],
    bool repeatLast = false,
    String? materialId,
    int? pageNo,
    String? goalId,
    List<Tag> tags = const [],
    String? questionId,
    String? attemptId,
    SelectedSources selectedSources = const {},
    Set<String> attachedMaterialIds = const {},
    void Function(ChatMessage message)? onUserMessage,
    void Function(String text)? onPartial,
    LlmCancelToken? cancelToken,
  }) {
    // 只有普通讨论能够确认追问沿用的是同一上下文。切到题目、材料或带入
    // 其他来源时，需要用户明确选择本轮要发送的图片。
    final documents = Set<String>.unmodifiable(attachedMaterialIds);
    final allowImageFollowup =
        materialId == null &&
        pageNo == null &&
        questionId == null &&
        attemptId == null &&
        selectedSources.isEmpty &&
        documents.isEmpty;
    if (conversationId == null) {
      if (repeatLast) throw const UserFailure('新讨论没有可以重新回答的问题');
      return _openConversation(
        allowImageFollowup: allowImageFollowup,
        text: text,
        imagePaths: imagePaths,
        materialId: materialId,
        pageNo: pageNo,
        goalId: goalId,
        tags: tags,
        questionId: questionId,
        attemptId: attemptId,
        selectedSources: selectedSources,
        attachedMaterialIds: documents,
        onUserMessage: onUserMessage,
        onPartial: onPartial,
        cancelToken: cancelToken,
      );
    }
    if (repeatLast) {
      return _repeatLast(
        conversationId: conversationId,
        allowImageFollowup: allowImageFollowup,
        pageNo: pageNo,
        onPartial: onPartial,
        cancelToken: cancelToken,
      );
    }
    return _continueConversation(
      conversationId: conversationId,
      allowImageFollowup: allowImageFollowup,
      text: text,
      imagePaths: imagePaths,
      pageNo: pageNo,
      questionId: questionId,
      attemptId: attemptId,
      selectedSources: selectedSources,
      attachedMaterialIds: documents,
      onUserMessage: onUserMessage,
      onPartial: onPartial,
      cancelToken: cancelToken,
    );
  }

  Future<ChatResult> _openConversation({
    required bool allowImageFollowup,
    required String text,
    required List<String> imagePaths,
    required String? materialId,
    required int? pageNo,
    required String? goalId,
    required List<Tag> tags,
    required String? questionId,
    required String? attemptId,
    required SelectedSources selectedSources,
    required Set<String> attachedMaterialIds,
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
      tags: tags,
      materialId: materialId,
      pageNo: pageNo,
    );
    return _continueConversation(
      conversationId: id,
      allowImageFollowup: allowImageFollowup,
      text: trimmed,
      imagePaths: paths,
      pageNo: pageNo,
      questionId: questionId,
      attemptId: attemptId,
      selectedSources: selectedSources,
      attachedMaterialIds: attachedMaterialIds,
      onUserMessage: onUserMessage,
      onPartial: onPartial,
      cancelToken: cancelToken,
    );
  }

  Future<ChatResult> _continueConversation({
    required String conversationId,
    required bool allowImageFollowup,
    required String text,
    required List<String> imagePaths,
    int? pageNo,
    String? questionId,
    String? attemptId,
    required SelectedSources selectedSources,
    required Set<String> attachedMaterialIds,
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

    final before = await _promptHistory(conversationId);
    final ingested = await cache.ingest(paths);
    late final ChatMessage userMessage;
    try {
      userMessage = await transactions.run((txn) async {
        ensureAnswerEpoch(runtime, requestEpoch);
        for (final item in ingested.pending) {
          await assets.putBytes(txn.executor, item.hash, item.bytes);
        }
        return conversations.append(
          conversationId,
          role: MessageRole.user,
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
      allowImageFollowup: allowImageFollowup,
      previousAnswer: _lastAnswer(before),
      imageRefs: ingested.refs,
      hasImages: paths.isNotEmpty,
      pageNo: pageNo,
      questionId: questionId,
      attemptId: attemptId,
      history: before,
      requestEpoch: requestEpoch,
      userMessage: userMessage,
      selectedSources: selectedSources,
      attachedMaterialIds: attachedMaterialIds,
      onPartial: onPartial,
      cancelToken: cancelToken,
    );
  }

  Future<ChatResult> _repeatLast({
    required String conversationId,
    required bool allowImageFollowup,
    int? pageNo,
    required void Function(String text)? onPartial,
    required LlmCancelToken? cancelToken,
  }) async {
    final requestEpoch = runtime.dataEpoch;
    final record = await conversations.byId(conversationId);
    if (record == null) throw const UserFailure('未找到这条讨论');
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
    final attemptId = record.attemptId;
    final questionId = attemptId == null
        ? null
        : (await attempts?.byId(attemptId))?.questionId;
    final latest = _lastAnswer(
      await conversations.recent(conversationId, limit: 1),
    );
    return _answer(
      conversationId: conversationId,
      record: record,
      text: userMessage.content,
      allowImageFollowup: allowImageFollowup,
      previousAnswer: latest,
      imageRefs: userMessage.imageHashes,
      hasImages: userMessage.hasImages,
      pageNo: pageNo,
      questionId: questionId,
      attemptId: attemptId,
      reusedPageKeys: reusedPageKeysOf(latest?.usedPages ?? const []),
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
    required bool allowImageFollowup,
    required ChatMessagePayload? previousAnswer,
    required List<String> imageRefs,
    required bool hasImages,
    int? pageNo,
    String? questionId,
    String? attemptId,
    required List<ChatMessage> history,
    required int requestEpoch,
    required ChatMessage userMessage,
    SelectedSources selectedSources = const {},
    Set<String> attachedMaterialIds = const {},
    List<(String, int)> reusedPageKeys = const [],
    LlmConfig? config,
    void Function(String text)? onPartial,
    LlmCancelToken? cancelToken,
  }) async {
    Question? activeQuestion;
    Attempt? activeAttempt;
    if (questionId != null && questions != null) {
      activeQuestion = await questions!.load(questionId);
    }
    if (attemptId != null && attempts != null) {
      activeAttempt = await attempts!.byId(attemptId);
    }

    final plainDiscussion =
        allowImageFollowup &&
        record.attemptId == null &&
        record.materialId == null;
    final sourceId = plainDiscussion && imageRefs.isEmpty
        ? previousAnswer?.followupImageSourceId
        : null;
    final sentImages = sourceId == null
        ? imageRefs
        : await conversations.followupImageHashes(
            conversationId: conversationId,
            currentId: userMessage.id,
            sourceId: sourceId,
          );
    final facts = await context.load(
      ContextRequest(
        userMessage: userMessage,
        followupImageSourceId: sourceId,
        question: activeQuestion,
        attempt: activeAttempt,
        mode: BuddyMode.chat,
        goalId: record.goalId,
        materialId: record.materialId,
        pageNo:
            pageNo ??
            record.pageNo ??
            (record.materialId == activeQuestion?.materialId
                ? activeQuestion?.pageNo
                : null),
        conversationId: conversationId,
        query: text,
        selectedSources: selectedSources,
        attachedMaterialIds: attachedMaterialIds,
        reusedPageKeys: reusedPageKeys,
        currentTurnImageHashes: imageRefs,
      ),
    );

    final run = await runAnswer(
      ai: ai,
      filesDir: () => runtime.filesDir,
      runtime: runtime,
      requestEpoch: requestEpoch,
      request: AnswerRequest(
        context: facts,
        history: history,
        prompt: text,
        text: text,
        imagePaths: sentImages,
        inputMessageId: userMessage.identity,
        config: config,
        onPartial: onPartial,
        cancelToken: cancelToken,
      ),
    );

    var outcome = run.outcome;
    final skipped = <MemorySkip>[];
    var citations = const <Citation>[];
    var proposals = const <QuestionProposalDraft>[];

    if (run.run.notSent) {
      if (run.run.config?.isConfigured ?? false) {
        outcome = outcome.copyWith(text: '图片已保存在本次讨论中。请重新选择可读取的图片，或输入文字继续。');
      }
    } else if (run.usable && run.answer != null) {
      // 题图归属由 `propose_questions.items[].image_indices` 按本轮消息图片列表解析，
      // 不再把本轮全部图片盲目复制到每道提案上。
      proposals = run.answer!.questionProposals;
      citations = await verifiedAnswerCitations(materials, facts, run.answer!);
    }

    final cards = memoryCards(
      run.usable ? run.answer!.memories : const <MemoryDraft>[],
    );
    skipped.addAll(cards.skipped);
    // 来源只记录整条消息。部分图片没发出去时不能据此在重答中补发。
    final canReuseImages =
        plainDiscussion &&
        sentImages.isNotEmpty &&
        run.outcome.fromModel &&
        run.run.omittedImages.isEmpty;
    final assistantMessage = await transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      return conversations.append(
        conversationId,
        role: MessageRole.assistant,
        attemptId: attemptId,
        content: outcome.text,
        payload: ChatMessagePayload(
          fromModel: outcome.fromModel,
          followupImageSourceId: canReuseImages
              ? (imageRefs.isNotEmpty ? userMessage.id : sourceId)
              : null,
          stopped: outcome.stopped,
          interrupted: outcome.interrupted,
          modelFailed: outcome.modelFailed,
          failureName: outcome.modelFailed ? outcome.failure?.name : null,
          quotaReason: outcome.modelFailed ? outcome.quotaReason?.name : null,
          notices: outcome.notices,
          memoryItems: cards.cards,
          citations: citations,
          questionProposals: [
            for (final (index, q) in proposals.indexed)
              ChatQuestionProposal(
                id: 'q${index + 1}',
                title: q.title,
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

    // 模型发起的记忆写入一律保留在待确认卡片，不再按 source 自动落库（ADR-0166）。
    return ChatResult(
      userMessage: userMessage,
      assistantMessage: assistantMessage,
      outcome: outcome,
      skipped: skipped,
      citations: citations,
      questionProposals: proposals,
    );
  }

  Future<void> _setMemoryCardStatus(
    String messageId,
    String itemId, {
    required MemoryCardStatus status,
    String? content,
    String? receiptId,
    WriteTransaction? transaction,
  }) async {
    await conversations.updatePayload(
      messageId,
      (payload) =>
          payload.memoryItemStatus(
            itemId,
            status,
            content: content,
            receiptId: receiptId,
          ) ??
          payload,
      transaction: transaction,
    );
  }

  Future<WriteResult> setGoal(String conversationId, String? goalId) async {
    if (goalId != null) {
      final goal = await tasks.goalById(goalId);
      if (goal == null) throw const UserFailure('未找到这个标签');
    }
    return transactions.run((txn) async {
      await conversations.setGoal(conversationId, goalId, transaction: txn);
      return txn.result();
    });
  }

  /// 整体替换讨论的标签列表（清单 B5），常用与非常用标签一起写。
  Future<WriteResult> setTags(String conversationId, List<Tag> tags) {
    return transactions.run((txn) async {
      final record = await conversations.byId(conversationId, transaction: txn);
      if (record == null) throw const UserFailure('未找到这条讨论');
      final undo = UndoChanges(txn);
      await undo.capture('conversation', conversationId, only: {'updated_at'});
      await conversations.setTagList(conversationId, tags, transaction: txn);
      final receiptId = await receipts.create(
        actionKind: 'set_conversation_tags',
        summary: tags.isEmpty
            ? '清空讨论标签'
            : '更新讨论标签（${tags.take(2).map((tag) => tag.title).join('、')}'
                  '${tags.length > 2 ? ' 等 ${tags.length} 个' : ''}）',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 给讨论补一个标签。
  Future<WriteResult> addTag(String conversationId, Tag tag) {
    return transactions.run((txn) async {
      final undo = UndoChanges(txn);
      await undo.capture('conversation', conversationId, only: {'updated_at'});
      await conversations.addTag(conversationId, tag, transaction: txn);
      final receiptId = await receipts.create(
        actionKind: 'add_conversation_tag',
        summary: '给讨论加标签：${tag.title}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 从讨论上移除一个标签；标签本身不删除。
  Future<WriteResult> removeTag(String conversationId, String tagId) {
    return transactions.run((txn) async {
      final undo = UndoChanges(txn);
      await undo.capture('conversation', conversationId, only: {'updated_at'});
      await conversations.removeTag(conversationId, tagId, transaction: txn);
      final receiptId = await receipts.create(
        actionKind: 'remove_conversation_tag',
        summary: '移除讨论标签',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return WriteResult.applied(receiptId: receiptId);
    });
  }

  Future<WriteResult> setMaterial(
    String conversationId, {
    required String? materialId,
    int? pageNo,
  }) async {
    if (materialId != null) {
      final material = await materials.byId(materialId);
      if (material == null) throw const UserFailure('未找到这份材料');
    }
    return transactions.run((txn) async {
      await conversations.setMaterial(
        conversationId,
        materialId: materialId,
        pageNo: pageNo,
        transaction: txn,
      );
      return txn.result();
    });
  }

  /// 软删除讨论；题目与记忆保留。
  Future<WriteResult> clear(String conversationId) async {
    var paths = const <String>[];
    final result = await transactions.run((txn) async {
      final deletionId = txn.stamp;
      final undo = UndoChanges(txn);
      await undo.captureTree(
        'conversation',
        conversationId,
        only: {'deleted_at'},
      );
      paths = await conversations.delete(
        conversationId,
        deletionId: deletionId,
        transaction: txn,
      );
      await receipts.create(
        actionKind: 'delete_conversation',
        summary: '删除讨论记录',
        undoPayloadJson: await undo.encode(),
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
    required String proposalId,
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
      final saved = _matchQuestionProposal(items, proposalId);
      if (saved == null) throw const UserFailure('题目提案不明确，请重新选择');
      if (saved.acceptedQuestionId != null) throw const UserFailure('这道题已收入题库');
      if (saved.deferred) throw const UserFailure('这道题已暂缓，不再收入题库');
      final questionId = newUuidV7();
      final undo = UndoChanges(txn);
      await undo.capture('question', questionId);
      await undo.capture('message', messageId, only: {'structured_json'});
      // 模型给出的来源必须成对且能读到当前页：读不到就退回讨论自身的材料，
      // 不把不存在的页码写进题目。
      var materialId = saved.materialId ?? record.materialId;
      var pageNo = saved.pageNo;
      if (materialId != null &&
          !await materials.proposalSourceExists(txn, materialId, pageNo)) {
        materialId = record.materialId;
        pageNo = null;
      }
      await qRepo.create(
        id: questionId,
        goalId: record.goalId,
        conversationId: conversationId,
        originMessageId: messageId,
        materialId: materialId,
        pageNo: pageNo,
        title: saved.title,
        stem: saved.stem,
        imageHashes: saved.imageHashes,
        referenceSolution: saved.referenceSolution,
        transaction: txn,
      );
      if (saved.suggestedTags.isNotEmpty) {
        await qRepo.setTags(questionId, saved.suggestedTags, transaction: txn);
      }
      if (attempts != null) {
        final attempt = await attempts!.ensureOpen(
          questionId,
          transaction: txn,
        );
        undo.created('attempt', attempt.id);
      }
      final receiptId = newUuidV7();
      final summary = '收入题目：${saved.title.isEmpty ? saved.stem : saved.title}';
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
                item.copyWith(acceptedQuestionId: questionId)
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
        transaction: txn,
      );
      return questionId;
    });
  }

  /// 把一条题目提案追加到已有题目（02 第 3.2 节）：只为 [questionId] 新增本次
  /// 作答，不改原题的题干、题图、参考解法与历次作答。
  ///
  /// 本次作答是一条以这条回答为来源的未提交作答；原题已有未提交的作答时沿用
  /// 那一条，不再另建，因为一道题同时只保留一条草稿。提案在消息里记为已处理，
  /// 卡片随之收起；回执可撤销，撤销时删去新建的作答并恢复提案。返回原题编号。
  Future<String> appendQuestionProposal({
    required String conversationId,
    required String messageId,
    required String proposalId,
    required String questionId,
  }) async {
    final qRepo = questions;
    final aRepo = attempts;
    if (qRepo == null || aRepo == null) {
      throw const UserFailure('题库服务未启用');
    }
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
      final saved = _matchQuestionProposal(items, proposalId);
      if (saved == null) throw const UserFailure('题目提案不明确，请重新选择');
      if (saved.acceptedQuestionId != null) throw const UserFailure('这道题已收入题库');
      if (saved.deferred) throw const UserFailure('这道题已暂缓，不再收入题库');
      final target = await qRepo.byId(questionId, transaction: txn);
      if (target == null) throw const UserFailure('未找到要追加的题目');
      final undo = UndoChanges(txn);
      final existing = await aRepo.openFor(questionId, transaction: txn);
      await undo.capture('question', questionId, only: {'updated_at'});
      if (existing != null) {
        await undo.capture('attempt', existing.id);
      }
      await undo.capture('message', messageId, only: {'structured_json'});
      if (existing == null) {
        final attempt = await aRepo.ensureOpen(questionId, transaction: txn);
        undo.created('attempt', attempt.id);
      }
      final receiptId = newUuidV7();
      final summary = '追加到已有题目：${target.stem}';
      await conversations.updatePayload(
        messageId,
        (payload) => payload.copyWith(
          operations: [
            ...payload.operations,
            ChatOperationReceipt(receiptId: receiptId, text: summary),
          ],
          questionProposals: [
            for (final item in payload.questionProposals)
              if (item.id == saved.id && item.stem == saved.stem)
                item.copyWith(acceptedQuestionId: questionId)
              else
                item,
          ],
        ),
        transaction: txn,
      );
      await receipts.create(
        receiptId: receiptId,
        actionKind: 'append_question',
        summary: summary,
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return questionId;
    });
  }

  /// 暂缓一条题目提案：在消息载荷里记下暂缓，卡片随之收起，消息与提案保留。
  ///
  /// 暂缓不删除任何题目或作答，也不写回执，只改这条消息里的处理结论。已经
  /// 暂缓的提案直接返回，重复点按不会多写一次。
  Future<void> deferQuestionProposal({
    required String conversationId,
    required String messageId,
    required String proposalId,
  }) async {
    final message = await conversations.messageById(messageId);
    if (message == null ||
        message.conversationId != conversationId ||
        message.role != MessageRole.assistant) {
      throw const UserFailure('未找到这条题目提案');
    }
    final saved = _matchQuestionProposal(
      message.payload?.questionProposals ?? const <ChatQuestionProposal>[],
      proposalId,
    );
    if (saved == null) throw const UserFailure('题目提案不明确，请重新选择');
    if (saved.acceptedQuestionId != null) throw const UserFailure('这道题已收入题库');
    if (saved.deferred) return;
    await conversations.updatePayload(
      messageId,
      (current) => current.deferQuestionProposal(proposalId) ?? current,
    );
  }

  /// 重排只影响同一条消息内选中的待确认项。新身份让旧卡片无法误收新题。
  Future<void> regroupQuestions({
    required String conversationId,
    required List<PendingQuestionProposal> selected,
    required List<String> stems,
  }) async {
    if (selected.isEmpty ||
        stems.isEmpty ||
        stems.any((s) => s.trim().isEmpty) ||
        (selected.length == 1 ? stems.length < 2 : stems.length != 1)) {
      throw const UserFailure('请检查题目划分');
    }
    final messageId = selected.first.messageId;
    final ids = selected.map((p) => p.proposalId).toSet();
    if (ids.length != selected.length ||
        selected.any((p) => p.messageId != messageId)) {
      throw const UserFailure('只能合并同一条消息中的题目');
    }
    final epoch = runtime.dataEpoch;
    await transactions.run((txn) async {
      ensureAnswerEpoch(runtime, epoch);
      final message = await conversations.messageById(
        messageId,
        transaction: txn,
      );
      if (message == null ||
          message.role != MessageRole.assistant ||
          message.conversationId != conversationId) {
        throw const UserFailure('未找到这条题目提案');
      }
      await conversations.updatePayload(messageId, (current) {
        final items = current.questionProposals;
        bool sameValues(List<String> left, List<String> right) =>
            left.length == right.length &&
            left.indexed.every((e) => e.$2 == right[e.$1]);
        final chosen = <ChatQuestionProposal>[];
        for (final p in selected) {
          final item = _matchQuestionProposal(items, p.proposalId);
          if (item == null ||
              item.deferred ||
              item.acceptedQuestionId != null ||
              item.stem != p.draft.stem ||
              item.title != p.draft.title ||
              item.referenceSolution != p.draft.referenceSolution ||
              item.materialId != p.draft.materialId ||
              item.pageNo != p.draft.pageNo ||
              !sameValues(item.imageHashes, p.draft.imageHashes) ||
              !sameValues(item.suggestedTags, p.draft.suggestedTags)) {
            throw const UserFailure('题目已变化，请重新选择');
          }
          chosen.add(item);
        }
        final first = chosen.first;
        if (chosen.any(
          (q) => q.materialId != first.materialId || q.pageNo != first.pageNo,
        )) {
          throw const UserFailure('所选题目出处不同，请分别保留');
        }
        final images = {for (final q in chosen) ...q.imageHashes}.toList();
        final tags = {for (final q in chosen) ...q.suggestedTags}.toList();
        final replacements = [
          for (final stem in stems)
            ChatQuestionProposal(
              id: newUuidV7(),
              stem: stem.trim(),
              imageHashes: images,
              suggestedTags: tags,
              materialId: first.materialId,
              pageNo: first.pageNo,
              referenceSolution: chosen.length == 1
                  ? ''
                  : chosen
                        .map((q) => q.referenceSolution)
                        .where((s) => s.isNotEmpty)
                        .join('\n\n'),
            ),
        ];
        return current.copyWith(
          // 未配对的原始提案会被原样写回，替换时同时移除旧项。
          proposals: [
            for (final entry in current.otherProposals)
              if (entry['kind'] != 'question' || !ids.contains(entry['id']))
                entry,
          ],
          questionProposals: [
            for (final q in items)
              if (q.id == first.id)
                ...replacements
              else if (!ids.contains(q.id))
                q,
          ],
        );
      }, transaction: txn);
    });
  }

  /// 改写一条题目提案的题干；收入题库时按改写后的题干写入 `question.stem`。
  ///
  /// 只改这一条尚未处理的提案，原消息里的其他字段保持不变。与暂缓一样只改
  /// 消息载荷，不改题目或作答，也不写回执；暂缓或已收入的提案拒绝再改。
  Future<void> renameQuestionProposalStem({
    required String conversationId,
    required String messageId,
    required String proposalId,
    required String newStem,
    String? title,
  }) async {
    final trimmed = newStem.trim();
    if (trimmed.isEmpty) throw const UserFailure('题干不能为空');
    final message = await conversations.messageById(messageId);
    if (message == null ||
        message.conversationId != conversationId ||
        message.role != MessageRole.assistant) {
      throw const UserFailure('未找到这条题目提案');
    }
    final saved = _matchQuestionProposal(
      message.payload?.questionProposals ?? const <ChatQuestionProposal>[],
      proposalId,
    );
    if (saved == null) throw const UserFailure('题目提案不明确，请重新选择');
    if (saved.acceptedQuestionId != null) throw const UserFailure('这道题已收入题库');
    if (saved.deferred) throw const UserFailure('这道题已暂缓，不能再改题干');
    if ((title == null || title == saved.title) && saved.stem == trimmed) {
      return;
    }
    await conversations.updatePayload(
      messageId,
      (current) =>
          current.renameQuestionProposalStem(
            proposalId,
            trimmed,
            title: title?.trim(),
          ) ??
          current,
    );
  }

  /// 从一条尚未处理的题目提案里移除误挂的题图；原消息图片保持不变。
  Future<void> removeQuestionProposalImage({
    required String conversationId,
    required String messageId,
    required String proposalId,
    required String imageHash,
  }) async {
    final message = await conversations.messageById(messageId);
    if (message == null ||
        message.conversationId != conversationId ||
        message.role != MessageRole.assistant) {
      throw const UserFailure('未找到这条题目提案');
    }
    final saved = _matchQuestionProposal(
      message.payload?.questionProposals ?? const <ChatQuestionProposal>[],
      proposalId,
    );
    if (saved == null) throw const UserFailure('题目提案不明确，请重新选择');
    if (saved.acceptedQuestionId != null) throw const UserFailure('这道题已收入题库');
    if (saved.deferred) throw const UserFailure('这道题已暂缓，不能再改题图');
    if (!saved.imageHashes.contains(imageHash)) return;
    await conversations.updatePayload(
      messageId,
      (current) =>
          current.removeQuestionProposalImage(proposalId, imageHash) ?? current,
    );
  }

  static ChatQuestionProposal? _matchQuestionProposal(
    List<ChatQuestionProposal> items,
    String proposalId,
  ) => proposalId.isEmpty
      ? null
      : items.where((item) => item.id == proposalId).singleOrNull;

  /// 把一条讨论消息转存成笔记（材料）；[targetNoteId] 非空时追加到那份笔记。
  ///
  /// 新建写入一份 `source_kind=note` 的材料与第 1 页正文：正文取消息内容，
  /// 末尾附来源讨论与这条回答引用的材料页；标题取正文首个有文字的行，没有可用
  /// 首行时用讨论标题加当天日期。消息图片并入第 1 页的图片数组，并写一条
  /// `origin` 关联指向这条消息（清单 B4、B12）。
  ///
  /// 追加时把同一段正文接在那份笔记第 1 页正文的末尾，用分隔线隔开，消息图片
  /// 并入这一页的图片数组，另写一条 `origin` 指向这条消息；正文按整行 LWW
  /// 合并，两台设备离线同时追加同一份笔记时保留后写入的那一份。
  ///
  /// 两种方式都写一条 72 小时内可撤销的回执；同一消息已经转存且回执仍可撤销
  /// 时返回原来那份，撤销或超过保留期之后可以重新转存。
  Future<SavedNote> saveAsNote({
    required String conversationId,
    required String messageId,
    String? targetNoteId,
  }) async {
    final clock = runtime.policy.clock;
    return transactions.run((txn) async {
      final record = await conversations.byId(conversationId, transaction: txn);
      if (record == null) throw const UserFailure('未找到这条讨论');
      final message = await conversations.messageById(
        messageId,
        transaction: txn,
      );
      if (message == null || message.conversationId != conversationId) {
        throw const UserFailure('未找到这条消息');
      }
      final existing = await _existingNote(
        message: message,
        transaction: txn,
        clock: clock,
      );
      if (existing != null) {
        return existing;
      }
      final body = message.content.trim();
      if (body.isEmpty) throw const UserFailure('这条消息没有可以保存的正文');
      final content = noteContent(
        body,
        record.displayTitle,
        DiscussionService.citationsOf(message),
      );
      final images = message.imageHashes;
      if (targetNoteId != null) {
        final appended = await _appendMessageToNote(
          txn,
          targetNoteId: targetNoteId,
          content: content,
          images: images,
          messageId: messageId,
        );
        await conversations.updatePayload(
          messageId,
          (current) => current.noteSaved(
            materialId: appended.materialId,
            receiptId: appended.receiptId,
            title: appended.title,
          ),
          transaction: txn,
        );
        return appended;
      }
      final title = noteTitle(body, record.displayTitle, clock());
      final undo = UndoChanges(txn);
      final materialId = await materials.createWithPages(
        title: title,
        kind: MaterialSourceKind.manual,
        goalId: record.goalId,
        pages: [
          (
            pageNo: 1,
            content: content,
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
        transaction: txn,
      );
      await undo.createdTree('material', materialId);
      await materials.setNoteImages(txn, materialId, images);
      await putLink(
        txn,
        'origin',
        'material',
        materialId,
        'message',
        messageId,
      );
      final receiptId = await receipts.create(
        actionKind: 'save_note',
        summary: '转存为笔记：$title',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      await conversations.updatePayload(
        messageId,
        (current) => current.noteSaved(
          materialId: materialId,
          receiptId: receiptId,
          title: title,
        ),
        transaction: txn,
      );
      return SavedNote(
        materialId: materialId,
        receiptId: receiptId,
        created: true,
        title: title,
      );
    });
  }

  /// 这条消息此前已经转存出的笔记；没有或可以重新转存时为空。
  ///
  /// 界面在弹出“新建还是追加”之前先问一次：已经转存且回执仍可撤销（或笔记
  /// 已从回收站恢复）时只提示“已转存”并打开原笔记，不再问一次去向。
  Future<SavedNote?> savedNoteFor(String messageId) async {
    final message = await conversations.messageById(messageId);
    if (message == null) return null;
    return _existingNote(message: message, clock: runtime.policy.clock);
  }

  /// 回执仍有效，或者笔记虽然撤销过但已经从回收站恢复，都不再写第二份。
  ///
  /// [transaction] 为空时走普通读取；写事务里那些行用同一事务读，避免检查与
  /// 写入之间被别的写入插进来。
  Future<SavedNote?> _existingNote({
    required ChatMessage message,
    required DateTime Function() clock,
    WriteTransaction? transaction,
  }) async {
    final payload = message.payload ?? const ChatMessagePayload();
    final receiptId = payload.noteReceiptId;
    final materialId = payload.noteMaterialId;
    if (receiptId == null || materialId == null) return null;
    final existing = await receipts.byId(receiptId, transaction: transaction);
    final stillThere =
        existing != null &&
        !existing.reverted &&
        !existing.isExpiredAt(clock());
    if (transaction == null) {
      final material = await materials.byId(materialId);
      if (!stillThere && material == null) return null;
      return SavedNote(
        materialId: materialId,
        receiptId: receiptId,
        created: false,
        title: material?.title ?? '',
      );
    }
    final row = await materials.rowInTransaction(transaction, materialId);
    if (!stillThere && row == null) return null;
    return SavedNote(
      materialId: materialId,
      receiptId: receiptId,
      created: false,
      title: row?.title ?? '',
    );
  }

  /// 把一段转存正文追加到已有笔记：第 1 页末尾接分隔线，图片并入该页，另写
  /// 一条 `origin` 指向这条消息；撤销记下页面的写前正文、图片与新增来源。
  Future<SavedNote> _appendMessageToNote(
    WriteTransaction txn, {
    required String targetNoteId,
    required String content,
    required List<String> images,
    required String messageId,
  }) async {
    final record = await materials.rowInTransaction(txn, targetNoteId);
    if (record == null || record.deletedAt != null) {
      throw const UserFailure('要追加的笔记已经不在，可以改为新建一份笔记');
    }
    if (record.sourceKind != MaterialSourceKind.manual.value) {
      throw const UserFailure('只能追加到笔记，材料请单独导入');
    }
    final pageId = materialPageId(targetNoteId, 1);
    final page = await materials.pageById(pageId, transaction: txn);
    if (page == null || page.deletedAt != null) {
      throw const UserFailure('这份笔记还没有第 1 页');
    }
    final merged = <String>[
      ...page.imageHashes,
      for (final hash in images)
        if (hash.trim().isNotEmpty && !page.imageHashes.contains(hash.trim()))
          hash.trim(),
    ];
    final undo = UndoChanges(txn);
    await undo.capture(
      'material_page',
      pageId,
      only: {'content', 'image_hashes_json'},
    );
    await undo.capture('material', targetNoteId, only: {'updated_at'});
    await materials.correctPage(
      pageId: pageId,
      content: MaterialService.appendNoteContent(page.content, content),
      label: page.label,
      transaction: txn,
    );
    if (merged.length != page.imageHashes.length) {
      await materials.setNoteImages(txn, targetNoteId, merged);
    }
    await putLink(
      txn,
      'origin',
      'material',
      targetNoteId,
      'message',
      messageId,
    );
    final receiptId = await receipts.create(
      actionKind: 'append_note',
      summary: '追加到笔记：${record.title}',
      undoPayloadJson: await undo.encode(),
      transaction: txn,
    );
    return SavedNote(
      materialId: targetNoteId,
      receiptId: receiptId,
      created: false,
      appended: true,
      title: record.title,
    );
  }

  /// 笔记标题：正文首个有文字的行，去掉 Markdown 标题与引用标记；没有时用
  /// 讨论标题加当天日期。
  static String noteTitle(
    String content,
    String conversationTitle,
    DateTime now,
  ) {
    for (final raw in content.split('\n')) {
      final line = raw
          .replaceFirst(RegExp(r'^\s{0,3}(?:#{1,6}\s+|>\s*)'), '')
          .trim();
      if (line.isEmpty) continue;
      return truncateCodePoints(line, 40);
    }
    final title = conversationTitle.trim();
    final base = title.isEmpty ? '讨论笔记' : title;
    return truncateCodePoints('$base ${formatDate(now)}', 60);
  }

  /// 笔记正文：消息正文之后附来源讨论与引用的材料页，同名同页只写一次。
  static String noteContent(
    String content,
    String conversationTitle,
    List<Citation> citations,
  ) {
    final buffer = StringBuffer(content.trim())..write('\n\n来源：');
    final title = conversationTitle.trim();
    if (title.isNotEmpty) buffer.write('\n- 讨论《$title》');
    final seen = <String>{};
    for (final citation in citations) {
      if (!seen.add('${citation.materialId}:${citation.pageNo}')) continue;
      final name = citation.materialTitle?.trim() ?? '';
      final label = name.isEmpty ? '材料' : '《$name》';
      buffer.write('\n- $label第 ${citation.pageNo} 页');
    }
    return buffer.toString();
  }

  Future<List<MemoryItemView>> memoryItemsFromMessages(
    List<ChatMessage> messages,
  ) {
    final recall = MemoryRecallService(memories);
    return memoryItemsInMessages(
      messages,
      receipts.statesForIds,
      similarLookup: (content) =>
          recall.search(now: runtime.policy.now, query: content, limit: 3),
    );
  }

  Future<AcceptedMemory> acceptMemoryItem({
    required String conversationId,
    required String messageId,
    required String itemId,
    String? editedContent,
    Memory? mergeTarget,
  }) async {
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
      var effectiveDraft = item;
      if (editedContent != null) {
        final trimmed = editedContent.trim();
        if (trimmed.isEmpty) throw const UserFailure('记忆内容不能为空');
        if (trimmed.runes.length > memoryContentLimit) {
          throw const UserFailure('记忆内容超过 $memoryContentLimit 字，请删减后再记下');
        }
        effectiveDraft = item.copyWith(content: trimmed);
      }
      if (mergeTarget != null) {
        if (item.action != MemoryCardAction.add) {
          throw const UserFailure('只有新增记忆建议可以合并');
        }
        final target = await memories.byId(mergeTarget.id, transaction: txn);
        final preview = MemoryDraftSnapshot.of(mergeTarget);
        if (target == null || !target.isValidAt(runtime.policy.now)) {
          throw const UserFailure('要合并的记忆已删除或过期，没有改动');
        }
        if (!preview.matches(target)) {
          throw const UserFailure('这条记忆已在别处修改，请核对最新内容后再合并');
        }
        effectiveDraft = MemoryDraft(
          id: item.id,
          action: MemoryCardAction.update,
          targetId: target.id,
          previousContent: target.content,
          previous: preview,
          isPinned: item.isPinned || target.isPinned,
          content: effectiveDraft.content,
          validUntil: item.validUntil ?? target.validUntil,
          source: item.source,
        );
      }

      return confirmMemoryDraft(
        transaction: txn,
        transactions: transactions,
        memories: memories,
        receipts: receipts,
        draft: effectiveDraft,
        link: ZhixinLink.conversation(conversationId, messageId: messageId),
        clock: runtime.policy.clock,
        recordStatus: (status, receiptId) => _setMemoryCardStatus(
          messageId,
          itemId,
          status: status,
          content: editedContent == null && mergeTarget == null
              ? null
              : effectiveDraft.content,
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
    await transactions.run((txn) async {
      final message = await conversations.messageById(
        messageId,
        transaction: txn,
      );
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
        transaction: txn,
      );
    });
  }

  Future<List<AppliedChange>> changesFromMessages(
    List<ChatMessage> messages,
  ) async {
    final ops = <({String messageId, ChatOperationReceipt receipt})>[
      for (final message in messages)
        for (final receipt
            in message.payload?.operations ?? const <ChatOperationReceipt>[])
          (messageId: message.id, receipt: receipt),
    ];
    if (ops.isEmpty) return const [];
    final states = await receipts.statesForIds(
      ops.map((entry) => entry.receipt.receiptId),
    );
    return [
      for (final entry in ops)
        AppliedChange(
          receiptId: entry.receipt.receiptId,
          text: entry.receipt.text,
          messageId: entry.messageId,
          receiptState: states[entry.receipt.receiptId] ?? ReceiptState.expired,
        ),
    ];
  }

  static List<Citation> citationsOf(ChatMessage message) =>
      message.payload?.citations ?? const [];

  static ChatMessagePayload? _lastAnswer(List<ChatMessage> messages) =>
      messages.lastOrNull?.role == MessageRole.assistant
      ? messages.last.payload
      : null;

  static List<String> _cleanPaths(List<String> paths) => {
    for (final path in paths)
      if (path.trim().isNotEmpty) path.trim(),
  }.toList(growable: false);
}
