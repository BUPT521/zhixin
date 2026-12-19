import 'dart:convert';

import '../ai/ai_chat_service.dart';
import '../ai/buddy_capabilities.dart';
import '../ai/buddy_prompt.dart';
import '../ai/llm_client.dart';
import '../data/asset_store.dart';
import '../data/db/question_undo.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/attempt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/knowledge_tag_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/question_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/chat_message_payload.dart';
import '../domain/models/conversation.dart';
import '../domain/models/question.dart';
import '../domain/models/study.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/notices.dart';
import '../domain/rules/time_format.dart';
import 'answer_outcome.dart';
import 'answer_pipeline.dart';
import 'answer_storage.dart';
import 'buddy_actions.dart';
import 'context_request.dart';
import 'context_service.dart';
import 'memory_view.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'used_pages.dart';
import 'user_failure.dart';

/// 一道题的当前视图：原题（复习屏蔽态下隐去参考解法）、历史尝试、当前草稿与近期消息。
class QuestionView {
  const QuestionView({
    required this.question,
    required this.attempts,
    this.openAttempt,
    this.recentMessages = const [],
    this.memoryItems = const [],
    this.hideSpoilers = false,
    this.originConversationId,
    this._hasSubmittedAttempt,
  });

  final Question question;
  final List<Attempt> attempts;
  final Attempt? openAttempt;
  final List<ChatMessage> recentMessages;
  final List<MemoryItemView> memoryItems;

  /// 这道题真正的来源讨论；求助自动建出的会话没有用户讨论消息，不算来源。
  final String? originConversationId;

  /// 为真时表明正处于防剧透复习状态，界面不得展示历史回答或参考解法。
  final bool hideSpoilers;

  final bool? _hasSubmittedAttempt;

  /// 是否至少已有一次已提交的作答（防剧透模式下 [attempts] 会被清空，因此单独保留）。
  bool get hasSubmittedAttempt =>
      _hasSubmittedAttempt ?? attempts.any((attempt) => attempt.submitted);
}

class HelpResult {
  const HelpResult({
    required this.outcome,
    required this.attempt,
    this.deliveredHintLevel,
    this.gradeResult,
    this.skipped = const [],
  });

  final AnswerOutcome outcome;
  final Attempt attempt;
  final int? deliveredHintLevel;
  final GradeAttemptDraft? gradeResult;
  final List<MemorySkip> skipped;

  String get text => outcome.text;
  bool get fromModel => outcome.fromModel;
  bool get stopped => outcome.stopped;
  bool get interrupted => outcome.interrupted;
  List<Notice> get notices => outcome.notices;
}

class RecordsFilter {
  const RecordsFilter({
    this.goalId,
    this.unassignedOnly = false,
    this.mastery,
    this.tagId,
  });

  static const none = RecordsFilter();

  final String? goalId;
  final bool unassignedOnly;
  final QuestionMastery? mastery;
  final String? tagId;

  bool get isActive =>
      goalId != null || unassignedOnly || mastery != null || tagId != null;

  RecordsFilter withGoal({String? goalId, bool unassigned = false}) =>
      RecordsFilter(
        goalId: unassigned ? null : goalId,
        unassignedOnly: unassigned,
        mastery: mastery,
        tagId: tagId,
      );

  RecordsFilter withMastery(QuestionMastery? mastery) => RecordsFilter(
    goalId: goalId,
    unassignedOnly: unassignedOnly,
    mastery: mastery,
    tagId: tagId,
  );

  RecordsFilter withTag(String? tagId) => RecordsFilter(
    goalId: goalId,
    unassignedOnly: unassignedOnly,
    mastery: mastery,
    tagId: tagId,
  );

  @override
  bool operator ==(Object other) =>
      other is RecordsFilter &&
      other.goalId == goalId &&
      other.unassignedOnly == unassignedOnly &&
      other.mastery == mastery &&
      other.tagId == tagId;

  @override
  int get hashCode => Object.hash(goalId, unassignedOnly, mastery, tagId);
}

class RecordsView {
  const RecordsView({
    required this.goals,
    required this.records,
    required this.questions,
    this.tags = const [],
  });

  final List<LearningGoal> goals;
  final List<ConversationRecord> records;
  final List<Question> questions;
  final List<KnowledgeTag> tags;
}

/// 题目、作答、分级提示、批改与间隔复习主服务（ADR-0121 / ADR-0123）。
class LearningService {
  LearningService({
    required this.questions,
    required this.attempts,
    required this.conversations,
    required this.tags,
    required this.memories,
    required this.receipts,
    required this.tasks,
    required this.ai,
    required this.context,
    required this.runtime,
    required this.transactions,
    AssetStore? assets,
    AttachmentCache? cache,
  }) : _assets = assets ?? AssetStore(),
       _cache = cache ?? AttachmentCache(filesDir: () => runtime.filesDir);

  final AssetStore _assets;
  final AttachmentCache _cache;
  final QuestionRepository questions;
  final AttemptRepository attempts;
  final ConversationRepository conversations;
  final KnowledgeTagRepository tags;
  final MemoryRepository memories;
  final ActionReceiptRepository receipts;
  final TaskRepository tasks;
  final BuddyAi ai;
  final ContextService context;
  final ServiceRuntime runtime;
  final WriteTransactions transactions;

  static const int _recentMessageCount = 10;

  Future<QuestionView> loadQuestion(
    String questionId, {
    bool reviewMode = false,
    bool revealHistory = false,
  }) async {
    final loaded = await questions.load(questionId);
    if (loaded == null) throw const UserFailure('未找到这道题');
    final recordAttempts = await attempts.forQuestion(questionId);
    final hasSubmitted = recordAttempts.any((attempt) => attempt.submitted);
    final open = recordAttempts.where((attempt) => attempt.isOpen).firstOrNull;
    final originConversationId = await _originConversationIdOf(loaded);
    final hideSpoilers =
        (reviewMode || open?.redoOfAttemptId != null) &&
        !revealHistory &&
        (open == null || !open.submitted);

    if (hideSpoilers) {
      final hints = open == null
          ? const <ChatMessage>[]
          : (await conversations.messagesForAttempt(open.id))
                .where(
                  (m) =>
                      m.questionId == questionId &&
                      m.payload?.reviewHelp == true &&
                      m.helpKind == MessageHelpKind.hint,
                )
                .toList();
      return QuestionView(
        question: loaded.copyWith(referenceSolution: ''),
        attempts: const [],
        openAttempt: open,
        recentMessages: hints,
        memoryItems: await _memoryItemsFromMessages(hints),
        hideSpoilers: true,
        originConversationId: originConversationId,
        hasSubmittedAttempt: hasSubmitted,
      );
    }

    final byQuestion = await conversations.messagesForQuestion(questionId);
    final recent = byQuestion.isNotEmpty || loaded.conversationId == null
        ? byQuestion
        : await conversations.recent(
            loaded.conversationId!,
            limit: _recentMessageCount,
          );
    final visibleRecent = recent.length <= _recentMessageCount
        ? recent
        : recent.sublist(recent.length - _recentMessageCount);
    final memoryItems = await _memoryItemsFromMessages(visibleRecent);
    return QuestionView(
      question: loaded,
      attempts: recordAttempts,
      openAttempt: open,
      recentMessages: visibleRecent,
      memoryItems: memoryItems,
      hideSpoilers: false,
      originConversationId: originConversationId,
      hasSubmittedAttempt: hasSubmitted,
    );
  }

  /// 来源讨论只看会话里是否真有用户发言；`question.conversation_id` 也可能
  /// 由独立题首次求助时自动建立的会话写入，单看编号会把帮助会话误当来源。
  Future<String?> _originConversationIdOf(Question question) async {
    final conversationId = question.conversationId;
    if (conversationId == null) return null;
    final first = await conversations.firstUserMessage(conversationId);
    return first == null ? null : conversationId;
  }

  Stream<QuestionView> watchQuestion(
    String questionId, {
    bool reviewMode = false,
    bool revealHistory = false,
  }) => runtime.watch(
    tables: ScreenTables.question,
    read: () => loadQuestion(
      questionId,
      reviewMode: reviewMode,
      revealHistory: revealHistory,
    ),
  );

  Future<List<Question>> dueQuestions() => questions.due(runtime.policy.now);

  Future<int> dueQuestionCount() => questions.dueCount(runtime.policy.now);

  /// 主动复习一轮的题号：按目标与标签交集筛选，包含已掌握题。开始时固定
  /// 这组题号，之后每题的调度变化不再影响本轮。
  Future<List<String>> activeReviewIds({
    String? goalId,
    List<String> tagIds = const [],
  }) async {
    final queue = await questions.reviewQueue(
      goalId: goalId,
      tagIds: tagIds,
      now: runtime.policy.now,
    );
    return [for (final question in queue) question.id];
  }

  Future<List<Question>> listQuestions({
    String? goalId,
    String? materialId,
    QuestionMastery? mastery,
    String? tagId,
    int? limit,
  }) => questions.list(
    goalId: goalId,
    materialId: materialId,
    mastery: mastery,
    tagId: tagId,
    limit: limit,
  );

  Stream<RecordsView> watchRecords({
    RecordsFilter filter = RecordsFilter.none,
    int limit = 30,
  }) => runtime.watch(
    tables: ScreenTables.records,
    read: () => recordsView(filter: filter, limit: limit),
  );

  Future<RecordsView> recordsView({
    RecordsFilter filter = RecordsFilter.none,
    int limit = 30,
    ({String updatedAt, String id})? after,
  }) async {
    final goalFilter = filter.unassignedOnly ? null : filter.goalId;
    final (goals, rawRecords, rawQuestions, availableTags) = await (
      tasks.goals(),
      conversations.list(goalId: goalFilter, limit: limit, after: after),
      questions.list(
        goalId: goalFilter,
        mastery: filter.mastery,
        tagId: filter.tagId,
        limit: limit,
      ),
      tags.list(goalId: goalFilter),
    ).wait;

    final filteredRecords = filter.unassignedOnly
        ? rawRecords.where((r) => r.goalId == null).toList(growable: false)
        : rawRecords;
    final filteredQuestions = filter.unassignedOnly
        ? rawQuestions.where((q) => q.goalId == null).toList(growable: false)
        : rawQuestions;
    // 整页题目的作答与标签各用一条语句取回：逐题查询会把一页变成三倍的
    // 语句数，页面越长越明显（S2 第 5 节“记录列表与仓库”）。
    final questionIds = [for (final question in filteredQuestions) question.id];
    final latestAttempts = await attempts.latestSubmittedByQuestion(
      questionIds,
    );
    final openAttempts = await attempts.openByQuestion(questionIds);
    final questionTags = await tags.byQuestion(questionIds);
    final hydratedQuestions = [
      for (final question in filteredQuestions)
        question.copyWith(
          lastAttempt: latestAttempts[question.id],
          openDraft: openAttempts[question.id],
          tags: questionTags[question.id] ?? const [],
        ),
    ];

    return RecordsView(
      goals: goals,
      records: filteredRecords,
      questions: hydratedQuestions,
      tags: availableTags,
    );
  }

  /// 同一张照片可能含多道题，只提供候选，选择权留给用户。
  Future<List<Question>> duplicateCandidates(
    String stem,
    List<String> hashes,
  ) async {
    final whitespace = RegExp(r'\s+');
    String normalize(String value) => value.replaceAll(whitespace, '');
    final key = normalize(stem);
    final compareText = !const {
      '',
      '图片题目',
      '图片题',
      '拍照提问',
      '拍一道题',
    }.contains(key);
    final images = hashes.where((hash) => hash.isNotEmpty).toSet();
    if (!compareText && images.isEmpty) return const [];
    final both = <Question>[],
        sameText = <Question>[],
        sameImage = <Question>[];
    for (final q in await questions.list()) {
      final textMatch = compareText && normalize(q.stem) == key;
      final imageMatch = q.imageHashes.any(images.contains);
      if (textMatch && imageMatch) {
        both.add(q);
      } else if (textMatch) {
        sameText.add(q);
      } else if (imageMatch) {
        sameImage.add(q);
      }
    }
    return withQuestionTags([...both, ...sameText, ...sameImage]);
  }

  Future<List<Question>> withQuestionTags(List<Question> items) async {
    final byId = await tags.byQuestion(items.map((q) => q.id));
    return [for (final q in items) q.copyWith(tags: byId[q.id] ?? const [])];
  }

  /// 录入一道独立题目，并自动建立初始草稿作答。
  Future<String> capture({
    required String stem,
    String? goalId,
    String? conversationId,
    String? materialId,
    int? pageNo,
    String referenceSolution = '',
    List<String> tagNames = const [],
    List<String> imagePaths = const [],
    Future<String?> Function(List<Question>)? chooseDuplicate,
  }) async {
    final images = imagePaths
        .where((path) => path.trim().isNotEmpty)
        .toList(growable: false);
    final text = stem.trim();
    if (text.isEmpty && images.isEmpty) throw const UserFailure('题目不能为空');
    final requestEpoch = runtime.dataEpoch;
    final ingested = await _cache.ingest(images);
    try {
      String? reuse;
      if (chooseDuplicate != null) {
        final candidates = await duplicateCandidates(text, ingested.refs);
        if (candidates.isNotEmpty) {
          reuse = await chooseDuplicate(candidates);
          if (reuse == null) throw const CaptureCancelled();
          if (reuse.isNotEmpty && !candidates.any((q) => q.id == reuse)) {
            throw const UserFailure('请选择查重结果中的题目');
          }
        }
      }
      return await transactions.run((txn) async {
        ensureAnswerEpoch(runtime, requestEpoch);
        if (reuse != null && reuse.isNotEmpty) {
          final target = await questions.byId(reuse, transaction: txn);
          if (target == null) throw const UserFailure('原题已经删除');
          await attempts.ensureOpen(target.id, transaction: txn);
          return target.id;
        }
        for (final image in ingested.pending) {
          await _assets.putBytes(txn.executor, image.hash, image.bytes);
        }
        final questionId = await questions.create(
          goalId: goalId,
          conversationId: conversationId,
          materialId: materialId,
          pageNo: pageNo,
          stem: text,
          imageHashes: ingested.refs,
          referenceSolution: referenceSolution,
          transaction: txn,
        );
        if (tagNames.isNotEmpty) {
          await questions.setTags(
            questionId,
            tagNames,
            goalId: goalId,
            transaction: txn,
          );
        }
        await attempts.ensureOpen(questionId, transaction: txn);
        return questionId;
      });
    } finally {
      ingested.markSettled();
    }
  }

  Future<Attempt> openAttempt(
    String questionId, {
    bool independentRedo = false,
  }) async {
    final requestEpoch = runtime.dataEpoch;
    final previous = independentRedo
        ? await attempts.latestSubmitted(questionId)
        : null;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      if (independentRedo) {
        return attempts.restartAsRedo(
          questionId,
          redoOfAttemptId: previous?.id,
          transaction: txn,
        );
      }
      return attempts.ensureOpen(questionId, transaction: txn);
    });
  }

  Future<void> saveDraft({
    required String attemptId,
    required String draftText,
    String solutionNote = '',
  }) async {
    final requestEpoch = runtime.dataEpoch;
    await transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      final before = await attempts.byId(attemptId, transaction: txn);
      if (before == null) throw const UserFailure('未找到这次作答');
      if (before.submitted) {
        throw const UserFailure('这次作答已经提交，草稿不能再修改');
      }
      await attempts.saveDraft(
        attemptId,
        draftText: draftText,
        solutionNote: solutionNote,
        transaction: txn,
      );
    });
  }

  /// 对一道题发起分级提示（L1–L5）、分步讲解、过程检查或正式批改（ADR-0123）。
  ///
  /// 只有当分级提示实际向界面交付非空有效正文后，才推进 `attempt.maxHintLevel` 与
  /// `question.hintLevel`；断网、取消或空返回均不推进等级。
  Future<HelpResult> help({
    required String questionId,
    required BuddyMode mode,
    int? hintLevel,
    bool reviewMode = false,
    bool revealHistoryInReview = false,
    String draftInput = '',
    Set<String> broughtIdentities = const {},
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
  }) async {
    final requestEpoch = runtime.dataEpoch;
    final loaded = await questions.load(questionId);
    if (loaded == null) throw const UserFailure('未找到这道题');

    // 正式批改针对已经提交的这一次作答；没有开放草稿时不再新建一条空白
    // attempt，否则批改结论会落在一道从未作答过的记录上。
    final gradeTarget = mode == BuddyMode.grade
        ? (await attempts.openFor(questionId) ??
              await attempts.latestSubmitted(questionId))
        : null;
    final Attempt storedAttempt =
        gradeTarget ??
        await transactions.run<Attempt>((txn) async {
          ensureAnswerEpoch(runtime, requestEpoch);
          return attempts.ensureOpen(questionId, transaction: txn);
        });
    final effectiveDraft = draftInput.trim().isNotEmpty
        ? draftInput.trim()
        : storedAttempt.draftText;
    final activeAttempt = storedAttempt.copyWith(draftText: effectiveDraft);

    final nextLevel = mode == BuddyMode.hint
        ? (hintLevel ??
                  (storedAttempt.maxHintLevel < maxHintLevelLimit
                      ? storedAttempt.maxHintLevel + 1
                      : maxHintLevelLimit))
              .clamp(1, maxHintLevelLimit)
        : null;

    final reviewing = reviewMode || storedAttempt.redoOfAttemptId != null;
    final reusedPages = await _usedPagesOfLatestHelp(
      reviewing,
      storedAttempt.id,
    );
    final facts = await context.load(
      ContextRequest(
        question: loaded,
        attempt: activeAttempt,
        mode: mode,
        hintLevel: nextLevel,
        reviewMode: reviewing,
        revealHistoryInReview: revealHistoryInReview,
        goalId: loaded.goalId,
        materialId: loaded.materialId,
        pageNo: loaded.pageNo,
        conversationId: loaded.conversationId,
        query: loaded.displayStem,
        broughtIdentities: broughtIdentities,
        reusedPageKeys: reusedPages,
      ),
    );

    final prompt = modePrompt(
      mode,
      hintLevel: nextLevel,
      reviewMode: facts.hideSpoilers,
    );
    final run = await runAnswer(
      ai: ai,
      filesDir: () => runtime.filesDir,
      runtime: runtime,
      requestEpoch: requestEpoch,
      request: AnswerRequest(
        context: facts,
        prompt: prompt,
        text: prompt,
        imagePaths: loaded.imageHashes,
        onPartial: onText,
        cancelToken: cancelToken,
      ),
    );

    var outcome = run.outcome;
    if (outcome.stopped && !outcome.fromModel) {
      outcome = outcome.copyWith(text: '');
    }

    int? deliveredHintLevel;
    final gradeResult = run.usable ? run.answer?.gradeResult : null;
    final skipped = <MemorySkip>[];
    final cards = memoryCards(
      run.usable ? run.answer!.memories : const <MemoryDraft>[],
    );
    skipped.addAll(cards.skipped);

    final deliveredText = outcome.text.trim();
    // 已经到达的正文仍然保存为消息，供界面恢复与重试；只有完整可用的回答才
    // 算有效提示交付，停止、中断与截断的局部正文不推进提示等级（ADR-0123
    // 决定 3）。
    final delivered =
        !outcome.modelFailed && outcome.fromModel && deliveredText.isNotEmpty;
    final effectiveDelivery = outcome.usable && deliveredText.isNotEmpty;

    if (delivered || outcome.modelFailed) {
      final capabilities = BuddyCapabilities.of(mode);
      final citations = effectiveDelivery && capabilities.citations
          ? await verifiedAnswerCitations(context.materials, facts, run.answer!)
          : null;
      final steps = effectiveDelivery && capabilities.nextSteps
          ? answerSteps(run.answer!.nextSteps)
          : const <ChatNextStep>[];
      final message = await transactions.run((txn) async {
        ensureAnswerEpoch(runtime, requestEpoch);
        final current = await questions.byId(questionId, transaction: txn);
        final target = await attempts.byId(storedAttempt.id, transaction: txn);
        if (current == null ||
            target == null ||
            target.questionId != questionId) {
          throw const UserFailure('题目或作答已删除，无法保存回答');
        }
        var convId = reviewing
            ? (await conversations.messagesForAttempt(
                    target.id,
                    transaction: txn,
                  ))
                  .where(
                    (m) =>
                        m.payload?.reviewHelp == true &&
                        m.questionId == questionId,
                  )
                  .lastOrNull
                  ?.conversationId
            : current.conversationId;
        if (convId == null ||
            await conversations.byId(convId, transaction: txn) == null) {
          convId = await conversations.create(
            title: current.displayStem,
            goalId: current.goalId,
            materialId: current.materialId,
            transaction: txn,
          );
          if (!reviewing) {
            await txn.updateValues('question', questionId, {
              'conversation_id': convId,
            });
          }
        }
        String? gradeReceipt;

        if (mode == BuddyMode.hint && nextLevel != null && effectiveDelivery) {
          final updatedHint = advanceDeliveredHintLevel(
            currentMaxHintLevel: target.maxHintLevel,
            deliveredLevel: nextLevel,
            deliveredContent: deliveredText,
          );
          if (updatedHint > target.maxHintLevel) {
            deliveredHintLevel = updatedHint;
            await attempts.raiseHintLevel(
              target.id,
              updatedHint,
              transaction: txn,
            );
          }
          if (updatedHint > current.hintLevel) {
            await questions.raiseHintLevel(
              questionId,
              updatedHint,
              transaction: txn,
            );
          }
        }
        if (mode == BuddyMode.grade && gradeResult != null) {
          await attempts.setModelAssessment(
            target.id,
            result: gradeResult.modelResult,
            modelBasis: gradeResult.modelBasis,
            feedback: gradeResult.feedback,
            isCorrect: switch (gradeResult.modelResult) {
              AttemptModelResult.correct => true,
              AttemptModelResult.wrong => false,
              AttemptModelResult.partial ||
              AttemptModelResult.uncertain ||
              AttemptModelResult.unknown => null,
            },
            transaction: txn,
          );
          gradeReceipt = await receipts.create(
            actionKind: 'grade_attempt',
            summary: '写入模型批改意见',
            undoPayloadJson: jsonEncode({
              'op': 'restore_values',
              'table': 'attempt',
              'row_id': target.id,
              'values': {
                'model_result': target.modelResult?.value,
                'model_basis': target.modelBasis,
                'feedback': target.feedback,
                'is_correct': target.isCorrect,
              },
            }),
            conversationId: convId,
            transaction: txn,
          );
        }
        return conversations.append(
          convId,
          role: MessageRole.assistant,
          questionId: questionId,
          attemptId: storedAttempt.id,
          helpKind: switch (mode) {
            BuddyMode.hint => MessageHelpKind.hint,
            BuddyMode.explain => MessageHelpKind.explain,
            BuddyMode.check => MessageHelpKind.check,
            BuddyMode.grade => MessageHelpKind.grade,
            BuddyMode.chat => null,
          },
          content: outcome.text,
          payload: ChatMessagePayload(
            helpKind: mode.value,
            reviewHelp: reviewing,
            hintLevel: deliveredHintLevel,
            fromModel: outcome.fromModel,
            stopped: outcome.stopped,
            interrupted: outcome.interrupted,
            modelFailed: outcome.modelFailed,
            failureName: outcome.modelFailed ? outcome.failure?.name : null,
            quotaReason: outcome.modelFailed ? outcome.quotaReason?.name : null,
            notices: outcome.notices,
            memoryItems: cards.cards,
            citations: citations ?? const [],
            nextSteps: steps,
            operations: [
              if (gradeReceipt != null)
                ChatOperationReceipt(receiptId: gradeReceipt, text: '写入模型批改意见'),
            ],
            usedPages: run.usedPages,
          ),
          transaction: txn,
        );
      });
      final saved = await saveUserMemories(
        assistantMessage: message,
        outcome: outcome,
        cards: cards.cards,
        transactions: transactions,
        memories: memories,
        receipts: receipts,
        conversations: conversations,
        runtime: runtime,
        requestEpoch: requestEpoch,
        goalId: loaded.goalId,
        materialId: loaded.materialId,
        skipped: skipped,
      );
      outcome = saved.outcome;
    }

    final refreshed = await attempts.byId(storedAttempt.id);
    return HelpResult(
      outcome: outcome,
      attempt: refreshed ?? storedAttempt,
      deliveredHintLevel: deliveredHintLevel,
      gradeResult: gradeResult,
      skipped: skipped,
    );
  }

  Future<List<(String, int)>> _usedPagesOfLatestHelp(
    bool reviewMode,
    String attemptId,
  ) async {
    final recent = await conversations.messagesForAttempt(attemptId);
    for (final message in recent.reversed) {
      if (message.role == MessageRole.assistant &&
          (message.payload?.reviewHelp ?? false) == reviewMode &&
          message.helpKind != null) {
        return reusedPageKeysOf(
          message.payload?.usedPages ?? const <ChatUsedPage>[],
        );
      }
    }
    return const [];
  }

  /// 提交一次作答并在同一事务内推进题目掌握度与间隔复习调度（ADR-0123）。
  ///
  /// [masteryOverride] 是用户在订正视图里手动点选的掌握度；传入时按
  /// `manualMasteryOverride` 计算调度，与自评一起写进同一次提交与同一张回执，
  /// 撤销时整组恢复。不传时仍按 `nextMasteryTransition` 自动结算，保持兼容。
  Future<WriteResult> submit({
    required String attemptId,
    required String answerText,
    String solutionNote = '',
    required bool? isCorrect,
    String? userBasis,
    String feedback = '',
    List<String>? tagNames,
    QuestionMastery? masteryOverride,
  }) {
    final requestEpoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      final before = await attempts.byId(attemptId, transaction: txn);
      if (before == null) throw const UserFailure('未找到这次作答');
      if (before.submitted) {
        throw const UserFailure('这次作答已经提交，请新建一次作答');
      }
      final question = await questions.byId(
        before.questionId,
        transaction: txn,
      );
      if (question == null) throw const UserFailure('未找到对应的题目');

      final now = runtime.policy.now;
      // 自评决定这次是否判对错；显式传 null（暂不判断或未选）走未判定分支，
      // 不再回退到模型写进开放尝试的判分。
      final effectiveCorrect = isCorrect;
      final override = masteryOverride == QuestionMastery.unknown
          ? null
          : masteryOverride;
      final transition = override == null
          ? nextMasteryTransition(
              currentMastery: question.mastery,
              currentIntervalDays: question.intervalDays,
              currentReviewCount: question.reviewCount,
              isCorrect: effectiveCorrect,
              memory: reviewMemory(
                await attempts.submittedForQuestion(
                  question.id,
                  transaction: txn,
                ),
              ),
              maxHintLevel: before.maxHintLevel,
              now: now,
            )
          : manualMasteryOverride(
              targetMastery: override,
              currentIntervalDays: question.intervalDays,
              currentReviewCount: question.reviewCount,
              now: now,
            );

      final undo = QuestionUndo(txn);
      await undo.capture(
        questionId: question.id,
        attemptId: attemptId,
        goalId: question.goalId,
        tagNames: tagNames,
      );
      await attempts.submit(
        attemptId,
        answerText: answerText,
        solutionNote: solutionNote,
        isCorrect: effectiveCorrect,
        userBasis: userBasis,
        feedback: feedback,
        transaction: txn,
      );
      await questions.applySchedule(
        question.id,
        transition,
        hintLevel: before.maxHintLevel > question.hintLevel
            ? before.maxHintLevel
            : question.hintLevel,
        lastAttemptedAt: now,
        transaction: txn,
      );
      if (tagNames != null) {
        await questions.setTags(
          question.id,
          tagNames,
          goalId: question.goalId,
          transaction: txn,
        );
      }
      await receipts.create(
        actionKind: 'submit_attempt',
        summary: '提交作答（${transition.mastery.label}）',
        undoPayloadJson: await undo.encode(),
        conversationId: question.conversationId,
        transaction: txn,
      );
      return txn.result();
    });
  }

  /// 用户手动标定题目掌握度；达到 `mastered` 时清空 `nextReviewAt` 退出每日队列。
  Future<WriteResult> setMastery(String questionId, QuestionMastery mastery) {
    return transactions.run((txn) async {
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) throw const UserFailure('未找到这道题');
      final now = runtime.policy.now;
      final transition = manualMasteryOverride(
        targetMastery: mastery,
        currentIntervalDays: question.intervalDays,
        currentReviewCount: question.reviewCount,
        now: now,
      );
      await questions.applySchedule(questionId, transition, transaction: txn);
      await receipts.create(
        actionKind: 'set_question_mastery',
        summary: '掌握度改为 ${transition.mastery.label}',
        undoPayloadJson: jsonEncode({
          'op': 'restore_values',
          'table': 'question',
          'row_id': questionId,
          'values': {
            'mastery': question.mastery.value,
            'interval_days': question.intervalDays,
            'review_count': question.reviewCount,
            'next_review_at': question.nextReviewAt == null
                ? null
                : formatDateTime(question.nextReviewAt!),
          },
        }),
        conversationId: question.conversationId,
        transaction: txn,
      );
      return txn.result();
    });
  }

  /// 以当前题为主，保留题干和出处，迁移另一题的练习与关联记录。
  Future<WriteResult> mergeQuestions({
    required String sourceId,
    required String targetId,
  }) {
    final epoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, epoch);
      if (sourceId == targetId) throw const UserFailure('不能合并同一道题');
      final source = await questions.byId(sourceId, transaction: txn);
      final target = await questions.byId(targetId, transaction: txn);
      if (source == null || target == null) throw const UserFailure('题目已经删除');
      final open = await attempts.openFor(sourceId, transaction: txn);
      String? redundant;
      if (open != null &&
          await attempts.openFor(targetId, transaction: txn) != null) {
        if (open.draftText.isNotEmpty ||
            open.answerText.isNotEmpty ||
            open.solutionNote.isNotEmpty ||
            open.feedback.isNotEmpty ||
            open.modelResult != null ||
            open.maxHintLevel > 0 ||
            open.redoOfAttemptId != null ||
            open.userBasis != null ||
            open.modelBasis != null ||
            open.isCorrect != null ||
            (await conversations.messagesForAttempt(
              open.id,
              transaction: txn,
            )).isNotEmpty) {
          throw const UserFailure('两题都有草稿，请先提交其中一份再合并');
        }
        redundant = open.id;
      }
      final names = <String>{
        for (final id in [targetId, sourceId])
          for (final tag in await tags.forQuestion(id, transaction: txn))
            tag.name,
      }.toList();
      final undo = QuestionUndo(txn);
      await undo.capture(questionId: sourceId);
      await undo.capture(
        questionId: targetId,
        goalId: target.goalId,
        tagNames: names,
      );
      await undo.moveReferences(sourceId, targetId, redundantDraft: redundant);
      final solutions = {
        target.referenceSolution.trim(),
        source.referenceSolution.trim(),
      }..remove('');
      final latest =
          source.lastAttemptedAt != null &&
              (target.lastAttemptedAt == null ||
                  source.lastAttemptedAt!.isAfter(target.lastAttemptedAt!))
          ? source
          : target;
      final schedule =
          target.nextReviewAt == null ||
              (source.nextReviewAt != null &&
                  source.nextReviewAt!.isBefore(target.nextReviewAt!))
          ? (source.nextReviewAt == null ? latest : source)
          : target;
      await txn.updateValues('question', targetId, {
        'stem': target.stem.trim().isEmpty ? source.stem : target.stem,
        'image_hashes_json': jsonEncode(
          {...target.imageHashes, ...source.imageHashes}.toList(),
        ),
        'reference_solution': solutions.join('\n\n'),
        'review_count': source.reviewCount + target.reviewCount,
        'hint_level': source.hintLevel > target.hintLevel
            ? source.hintLevel
            : target.hintLevel,
        'mastery': schedule.mastery.value,
        'interval_days': schedule.intervalDays,
        'next_review_at': schedule.nextReviewAt == null
            ? null
            : formatDateTime(schedule.nextReviewAt!),
        'last_attempted_at': latest.lastAttemptedAt == null
            ? null
            : formatDateTime(latest.lastAttemptedAt!),
      });
      await questions.setTags(
        targetId,
        names,
        goalId: target.goalId,
        transaction: txn,
      );
      await questions.delete(sourceId, transaction: txn);
      await receipts.create(
        actionKind: 'merge_questions',
        summary: '合并题目：${target.displayStem}',
        undoPayloadJson: await undo.encode(),
        conversationId: target.conversationId,
        transaction: txn,
      );
      return txn.result();
    });
  }

  /// 删除一道题：题目进入回收站，历史作答与标签关联保留在库里。
  Future<WriteResult> deleteQuestion(String questionId) {
    return transactions.run((txn) async {
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) return const WriteResult.skipped('这道题已经不在');
      final stem = question.stem.trim();
      final label = stem.isEmpty
          ? '图片题'
          : (stem.length > 20 ? '${stem.substring(0, 20)}…' : stem);
      await questions.delete(questionId, transaction: txn);
      await receipts.create(
        actionKind: 'delete_question',
        summary: '删除题目：$label',
        undoPayloadJson: jsonEncode({
          'op': 'soft_delete',
          'table': 'question',
          'row_id': questionId,
        }),
        conversationId: question.conversationId,
        transaction: txn,
      );
      return txn.result();
    });
  }

  /// 复习队列中点击跳过：推迟到次日，掌握度与原间隔保持不变。
  Future<WriteResult> skipReview(String questionId) =>
      transactions.run((txn) async {
        await questions.skipReview(
          questionId,
          runtime.policy.now,
          transaction: txn,
        );
        return txn.result();
      });

  Future<void> setQuestionTags(
    String questionId,
    Iterable<String> names,
  ) async {
    final question = await questions.byId(questionId);
    if (question == null) throw const UserFailure('未找到这道题');
    await questions.setTags(questionId, names, goalId: question.goalId);
  }

  /// 改写题干、参考解法与知识点标签；掌握度与复习调度保持不变。
  Future<void> updateQuestionContent(
    String questionId, {
    required String stem,
    String? referenceSolution,
    Iterable<String> tagNames = const [],
  }) async {
    final text = stem.trim();
    if (text.isEmpty) throw const UserFailure('题干不能为空');
    final question = await questions.byId(questionId);
    if (question == null) throw const UserFailure('未找到这道题');
    await transactions.run((txn) async {
      await questions.updateContent(
        questionId,
        stem: text,
        goalId: question.goalId,
        materialId: question.materialId,
        pageNo: question.pageNo,
        imageHashes: question.imageHashes,
        referenceSolution: referenceSolution == null
            ? question.referenceSolution
            : referenceSolution.trim(),
        transaction: txn,
      );
      await questions.setTags(
        questionId,
        tagNames,
        goalId: question.goalId,
        transaction: txn,
      );
    });
  }

  /// 把题目移到另一个学习目标或移出目标；只改归属，不动题干与调度。
  ///
  /// 返回带回执的写入结果，撤销时把 `question.goal_id` 恢复到写入前的值。
  Future<WriteResult> setQuestionGoal(String questionId, String? goalId) {
    return transactions.run((txn) async {
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) throw const UserFailure('未找到这道题');
      if (question.goalId == goalId) {
        return const WriteResult.skipped('这道题已经在这个目标里');
      }
      if (goalId != null) {
        final goal = await tasks.goalById(goalId, transaction: txn);
        if (goal == null) throw const UserFailure('未找到这个目标');
      }
      await txn.updateValues('question', questionId, {'goal_id': goalId});
      await receipts.create(
        actionKind: 'set_question_goal',
        summary: goalId == null ? '移出目标' : '移动题目到目标',
        undoPayloadJson: jsonEncode({
          'op': 'restore_values',
          'table': 'question',
          'row_id': questionId,
          'values': {'goal_id': question.goalId},
        }),
        conversationId: question.conversationId,
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<List<MemoryItemView>> _memoryItemsFromMessages(
    List<ChatMessage> messages,
  ) => memoryItemsInMessages(
    messages,
    () async => {for (final r in await receipts.active()) r.id},
  );
}

class CaptureCancelled implements Exception {
  const CaptureCancelled();
}
