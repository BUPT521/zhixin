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
import '../domain/rules/read_visibility.dart';
import '../domain/rules/time_format.dart';
import 'answer_outcome.dart';
import 'answer_pipeline.dart';
import 'answer_storage.dart';
import 'attachment_service.dart';
import 'buddy_actions.dart';
import 'context_service.dart';
import 'memory_view.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'similar_questions.dart';
import 'user_failure.dart';

/// 题图没有实际发送的原因；出现其中任何一种时，纯图题没有可核对的内容。
const _questionImageOmissions = {
  AttachmentOmissionReason.uploadDisabled,
  AttachmentOmissionReason.missing,
  AttachmentOmissionReason.unreadable,
};

/// 一道题的当前视图：原题、历史尝试、当前草稿与帮助线程消息。
class QuestionView {
  const QuestionView({
    required this.question,
    required this.attempts,
    this.openAttempt,
    this.recentMessages = const [],
    this.memoryItems = const [],
    this.originConversationId,
    this.originDeleted = false,
    this.helpThreadId,
    this.similar = const [],
  });

  final Question question;
  final List<Attempt> attempts;
  final Attempt? openAttempt;

  /// 本题各次作答的求助线程消息；自由讨论里提到本题的消息不再汇入（ADR-0155）。
  final List<ChatMessage> recentMessages;
  final List<MemoryItemView> memoryItems;

  /// 这道题真正的来源讨论；求助线程不占用来源，来源为空时这里也为空。
  final String? originConversationId;

  /// 题目记着来源链接，但链接指向的讨论已经不在了；界面显示“来源已删除”。
  final bool originDeleted;

  /// 最近一次作答的求助线程；还没有发起过提示、讲解或批改时为空。
  final String? helpThreadId;

  /// 只读相似题关联，按同标签交集与题干相似度排序。
  final List<SimilarQuestion> similar;

  /// 是否至少已有一次已提交的作答。
  bool get hasSubmittedAttempt => attempts.any((attempt) => attempt.submitted);
}

class HelpResult {
  const HelpResult({
    required this.outcome,
    required this.attempt,
    this.usedHint = false,
    this.gradeResult,
    this.skipped = const [],
  });

  final AnswerOutcome outcome;
  final Attempt attempt;

  /// 本次提示或讲解是否实际交付了有效正文；交付后作答记为借助提示。
  final bool usedHint;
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
    this.tagName,
  });

  static const none = RecordsFilter();

  final String? goalId;
  final bool unassignedOnly;
  final QuestionMastery? mastery;
  final String? tagName;

  bool get isActive =>
      goalId != null || unassignedOnly || mastery != null || tagName != null;

  RecordsFilter withGoal({String? goalId, bool unassigned = false}) =>
      RecordsFilter(
        goalId: unassigned ? null : goalId,
        unassignedOnly: unassigned,
        mastery: mastery,
        tagName: tagName,
      );

  RecordsFilter withMastery(QuestionMastery? mastery) => RecordsFilter(
    goalId: goalId,
    unassignedOnly: unassignedOnly,
    mastery: mastery,
    tagName: tagName,
  );

  RecordsFilter withTag(String? tagName) => RecordsFilter(
    goalId: goalId,
    unassignedOnly: unassignedOnly,
    mastery: mastery,
    tagName: tagName,
  );

  @override
  bool operator ==(Object other) =>
      other is RecordsFilter &&
      other.goalId == goalId &&
      other.unassignedOnly == unassignedOnly &&
      other.mastery == mastery &&
      other.tagName == tagName;

  @override
  int get hashCode => Object.hash(goalId, unassignedOnly, mastery, tagName);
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

  /// 题库里出现过的标签名称，供筛选面板使用。
  final List<String> tags;
}

/// 题目、作答、提示、批改与间隔复习主服务（ADR-0121 / ADR-0154 / ADR-0155）。
class LearningService {
  LearningService({
    required this.questions,
    required this.attempts,
    required this.conversations,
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
  final MemoryRepository memories;
  final ActionReceiptRepository receipts;
  final TaskRepository tasks;
  final BuddyAi ai;
  final ContextService context;
  final ServiceRuntime runtime;
  final WriteTransactions transactions;

  Future<QuestionView> loadQuestion(String questionId) async {
    final loaded = await questions.load(questionId);
    if (loaded == null) throw const UserFailure('未找到这道题');
    final recordAttempts = await attempts.forQuestion(questionId);
    final open = recordAttempts.where((attempt) => attempt.isOpen).firstOrNull;
    final origin = await _originOf(loaded);
    // 题目页只显示本题各次作答的求助线程；自由讨论里提到本题的消息不汇入
    // （ADR-0155），因此不再按来源讨论回读最近消息。
    final threadMessages = await conversations.messagesForQuestion(questionId);
    final memoryItems = await _memoryItemsFromMessages(threadMessages);
    return QuestionView(
      question: loaded,
      attempts: recordAttempts,
      openAttempt: open,
      recentMessages: threadMessages,
      memoryItems: memoryItems,
      originConversationId: origin.conversationId,
      originDeleted: origin.deleted,
      helpThreadId: await _helpThreadOf(recordAttempts),
      similar: await _similarOf(loaded),
    );
  }

  /// 来源讨论只看链接指向的会话里是否真有用户发言；求助线程不算来源。
  ///
  /// 链接还在而会话已经删除时记下删除事实，界面据此把入口降级为“来源已删除”，
  /// 不假装没有来源（ADR-0155）。
  Future<({String? conversationId, bool deleted})> _originOf(
    Question question,
  ) async {
    final conversationId = question.conversationId;
    if (conversationId == null) {
      return (conversationId: null, deleted: false);
    }
    final record = await conversations.byId(conversationId);
    if (record == null) return (conversationId: null, deleted: true);
    final first = await conversations.firstUserMessage(conversationId);
    return (
      conversationId: first == null ? null : conversationId,
      deleted: false,
    );
  }

  /// 最近一次作答的求助线程；尝试按提交时间从新到旧排，取第一条已有的线程。
  Future<String?> _helpThreadOf(List<Attempt> attempts) async {
    for (final attempt in attempts) {
      final thread = await conversations.byAttempt(attempt.id);
      if (thread != null) return thread.id;
    }
    return null;
  }

  Stream<QuestionView> watchQuestion(String questionId) => runtime.watch(
    tables: ScreenTables.question,
    read: () => loadQuestion(questionId),
  );

  Future<List<Question>> dueQuestions() => questions.due(runtime.policy.now);

  Future<int> dueQuestionCount() => questions.dueCount(runtime.policy.now);

  /// 只读相似题：按同标签交集与题干相似度挑最多 [limit] 道，不写回执、不改原题。
  Future<List<SimilarQuestion>> similarQuestions(
    String questionId, {
    int limit = 3,
  }) async {
    final source = await questions.load(questionId);
    if (source == null) return const [];
    return _similarOf(source, limit: limit);
  }

  Future<List<SimilarQuestion>> _similarOf(
    Question source, {
    int limit = 3,
  }) async {
    final candidates = await questions.list(limit: similarCandidateLimit);
    return rankSimilarQuestions(
      source: source,
      candidates: candidates,
      limit: limit,
    );
  }

  /// 相似题一次最多比较多少道候选；本机题库规模不大，单条查询取完即可。
  static const int similarCandidateLimit = 200;

  Future<List<Question>> listQuestions({
    String? goalId,
    String? materialId,
    QuestionMastery? mastery,
    String? tagName,
    int? limit,
  }) => questions.list(
    goalId: goalId,
    materialId: materialId,
    mastery: mastery,
    tagName: tagName,
    limit: limit,
  );

  Stream<RecordsView> watchRecords({
    RecordsFilter filter = RecordsFilter.none,
    int limit = 30,
    ReadVisibility? visible,
  }) => runtime.watch(
    tables: ScreenTables.records,
    read: () => recordsView(filter: filter, limit: limit),
    visible: visible,
  );

  Future<RecordsView> recordsView({
    RecordsFilter filter = RecordsFilter.none,
    int limit = 30,
    ({String updatedAt, String id})? after,
  }) async {
    final goalFilter = filter.unassignedOnly ? null : filter.goalId;
    final (goals, rawRecords, rawQuestions) = await (
      tasks.goals(),
      conversations.list(goalId: goalFilter, limit: limit, after: after),
      questions.list(
        goalId: goalFilter,
        mastery: filter.mastery,
        tagName: filter.tagName,
        limit: limit,
      ),
    ).wait;

    final filteredRecords = filter.unassignedOnly
        ? rawRecords.where((r) => r.goalId == null).toList(growable: false)
        : rawRecords;
    final filteredQuestions = filter.unassignedOnly
        ? rawQuestions.where((q) => q.goalId == null).toList(growable: false)
        : rawQuestions;
    // 整页题目的作答用一条语句取回：逐题查询会把一页变成数倍的语句数。
    final questionIds = [for (final question in filteredQuestions) question.id];
    final latestAttempts = await attempts.latestSubmittedByQuestion(
      questionIds,
    );
    final openAttempts = await attempts.openByQuestion(questionIds);
    final hydratedQuestions = [
      for (final question in filteredQuestions)
        question.copyWith(
          lastAttempt: latestAttempts[question.id],
          openDraft: openAttempts[question.id],
        ),
    ];
    final tags = <String>{
      for (final question in hydratedQuestions) ...question.tags,
    }.toList(growable: false)..sort();

    return RecordsView(
      goals: goals,
      records: filteredRecords,
      questions: hydratedQuestions,
      tags: tags,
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
    return [...both, ...sameText, ...sameImage];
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
          tags: tagNames,
          transaction: txn,
        );
        await attempts.ensureOpen(questionId, transaction: txn);
        return questionId;
      });
    } finally {
      ingested.markSettled();
    }
  }

  /// 取这道题未提交的作答；[fresh] 为真时清掉旧草稿与旧批改，从空白开始作答。
  ///
  /// schema 42 起不再记“重做自哪一次作答”，重做就是新建一次没有作答内容的尝试。
  Future<Attempt> openAttempt(String questionId, {bool fresh = false}) async {
    final requestEpoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      if (fresh) {
        return attempts.restartAsRedo(questionId, transaction: txn);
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

  /// 对一道题发起提示、分步讲解或正式批改（ADR-0154）。
  ///
  /// 提示与讲解交付有效正文后都把本次作答记为借助提示，随后由掌握度规则按
  /// “借助提示答对”结算；批改只写入模型结论，不改用户改判与掌握度。
  Future<HelpResult> help({
    required String questionId,
    required BuddyMode mode,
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
        : storedAttempt.answerText;
    final activeAttempt = storedAttempt.copyWith(answerText: effectiveDraft);

    final reusedPages = await _usedPagesOfLatestHelp(storedAttempt.id);
    final facts = await context.load(
      ContextRequest(
        question: loaded,
        attempt: activeAttempt,
        mode: mode,
        goalId: loaded.goalId,
        materialId: loaded.materialId,
        pageNo: loaded.pageNo,
        conversationId: loaded.conversationId,
        query: loaded.displayStem,
        broughtIdentities: broughtIdentities,
        reusedPageKeys: reusedPages,
      ),
    );

    final prompt = modePrompt(mode);
    // 题干为空、只有题图的题目，一张图都发不出去就没有可核对的内容：按“未发送”
    // 收尾，不调用模型，也不把这一轮的结果计入学习事实。
    final imageOnly =
        loaded.stem.trim().isEmpty && loaded.imageHashes.isNotEmpty;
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
        requiresImages: imageOnly,
        onPartial: onText,
        cancelToken: cancelToken,
      ),
    );

    var outcome = run.outcome;
    if (outcome.stopped && !outcome.fromModel) {
      outcome = outcome.copyWith(text: '');
    }

    // 模型已经调用、但题图因关闭上传、文件缺失或不可读没有全部发出时，这一轮
    // 只看得到“图片题目”，不接受提示、批改结论、记忆提案与回执。
    final imagesBlocked =
        imageOnly &&
        outcome.omittedImages.any(_questionImageOmissions.contains);
    var usedHint = false;
    var gradeResult = run.usable && !imagesBlocked
        ? run.answer?.gradeResult
        : null;
    final skipped = <MemorySkip>[];
    final cards = memoryCards(
      run.usable && !imagesBlocked
          ? run.answer!.memories
          : const <MemoryDraft>[],
    );
    skipped.addAll(cards.skipped);

    final deliveredText = outcome.text.trim();
    // 已经到达的正文仍然保存为消息，供界面恢复与重试；只有完整可用的回答才
    // 算有效提示交付，停止、中断与截断的局部正文不标记使用提示。
    final delivered =
        !outcome.modelFailed && outcome.fromModel && deliveredText.isNotEmpty;
    final effectiveDelivery =
        !imagesBlocked && outcome.usable && deliveredText.isNotEmpty;

    if (delivered || outcome.modelFailed) {
      final capabilities = BuddyCapabilities.of(mode);
      final citations = effectiveDelivery && capabilities.citations
          ? await verifiedAnswerCitations(context.materials, facts, run.answer!)
          : null;
      // AI 工具由 8 项减为 7 项时删除了 propose_next_steps（ADR-0154 决定 3），
      // 模型不再提交待办提案，题目页的帮助与批改不再写入待办。
      final steps = const <ChatNextStep>[];
      final message = await transactions.run((txn) async {
        ensureAnswerEpoch(runtime, requestEpoch);
        final current = await questions.byId(questionId, transaction: txn);
        final target = await attempts.byId(storedAttempt.id, transaction: txn);
        if (current == null ||
            target == null ||
            target.questionId != questionId) {
          throw const UserFailure('题目或作答已删除，无法保存回答');
        }
        // 写入前再核对一次：工具层的参数校验之外，模型仍可能用别的编号交付
        // 结构化结论；与当前作答不符时按未取得结构化判定收尾，不写模型结论、
        // 不留回执。
        if (mode == BuddyMode.grade &&
            gradeResult != null &&
            gradeResult!.attemptId != target.id) {
          gradeResult = null;
        }
        // 每次作答的求助消息都写进它的专属线程；线程经 attempt_id 显式归属。
        var thread = await conversations.byAttempt(target.id, transaction: txn);
        final convId =
            thread?.id ??
            await conversations.create(
              title: current.displayStem,
              goalId: current.goalId,
              materialId: current.materialId,
              attemptId: target.id,
              transaction: txn,
            );
        String? gradeReceipt;

        // 简要提示只有一档，讲解是完整展开；两者交付有效正文都算用到提示
        // （02 §3.2）。失败、停止与截断的部分正文不标记。
        if ((mode == BuddyMode.hint || mode == BuddyMode.explain) &&
            effectiveDelivery) {
          await attempts.markUsedHint(target.id, transaction: txn);
          usedHint = true;
        }
        final grade = gradeResult;
        if (mode == BuddyMode.grade && grade != null) {
          await attempts.setModelAssessment(
            target.id,
            result: grade.modelResult,
            modelBasis: grade.modelBasis,
            feedback: grade.feedback,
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
          attemptId: target.id,
          helpKind: switch (mode) {
            BuddyMode.hint => MessageHelpKind.hint,
            BuddyMode.explain => MessageHelpKind.explain,
            BuddyMode.grade => MessageHelpKind.grade,
            BuddyMode.chat => null,
          },
          content: outcome.text,
          payload: ChatMessagePayload(
            helpKind: mode.value,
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
        skipped: skipped,
      );
      outcome = saved.outcome;
    }

    final refreshed = await attempts.byId(storedAttempt.id);
    return HelpResult(
      outcome: outcome,
      attempt: refreshed ?? storedAttempt,
      usedHint: usedHint,
      gradeResult: gradeResult,
      skipped: skipped,
    );
  }

  Future<List<(String, int)>> _usedPagesOfLatestHelp(String attemptId) async {
    final recent = await conversations.messagesForAttempt(attemptId);
    for (final message in recent.reversed) {
      if (message.role == MessageRole.assistant && message.helpKind != null) {
        return reusedPageKeysOf(
          message.payload?.usedPages ?? const <ChatUsedPage>[],
        );
      }
    }
    return const [];
  }

  /// 提交一次作答并在同一事务内推进题目掌握度与间隔复习调度（ADR-0154）。
  ///
  /// [isCorrect] 是用户在批改视图里确认或改判的对错结论，为空表示未判定；
  /// [masteryOverride] 是用户手动点选的掌握度，传入时按 `manualMasteryOverride`
  /// 计算调度。两者与作答一起写进同一次提交与同一张回执，撤销时整组恢复；同一
  /// 道题已到期的复习待办在确认后一并标记完成，撤销时回到未完成。
  Future<WriteResult> submit({
    required String attemptId,
    required String answerText,
    String solutionNote = '',
    required bool? isCorrect,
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
      // 用户确认或改判的对错决定这次结算；显式传 null（模型没有结论、用户也
      // 没选）走未判定分支，不回退到模型写进开放尝试的判分。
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
              usedHint: before.usedHint,
              now: now,
            )
          : manualMasteryOverride(
              targetMastery: override,
              currentIntervalDays: question.intervalDays,
              currentReviewCount: question.reviewCount,
              now: now,
            );

      final todoIds = await _linkedTodoIds(question.id, transaction: txn);
      final undo = QuestionUndo(txn);
      await undo.capture(
        questionId: question.id,
        attemptId: attemptId,
        goalId: question.goalId,
        tagNames: tagNames,
        planItemIds: todoIds,
      );
      await attempts.submit(
        attemptId,
        answerText: answerText,
        solutionNote: solutionNote,
        isCorrect: effectiveCorrect,
        transaction: txn,
      );
      await questions.applySchedule(question.id, transition, transaction: txn);
      if (tagNames != null) {
        await questions.setTags(question.id, tagNames, transaction: txn);
      }
      // 确认作答即完成这道题关联的复习待办（ADR-0154 决定 3）；撤销时随同一
      // 张回执恢复到未完成。
      for (final todoId in todoIds) {
        await tasks.setItemStatus(
          todoId,
          PlanItemStatus.done,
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

  /// 这道题还没完成的待办；首屏待办与题目页确认靠 `plan_item.question_id` 联动。
  Future<List<String>> _linkedTodoIds(
    String questionId, {
    WriteTransaction? transaction,
  }) async {
    final items = await tasks.items(
      includeDone: false,
      transaction: transaction,
    );
    return [
      for (final item in items)
        if (item.questionId == questionId) item.id,
    ];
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

  /// 删除一道题：题目进入回收站，历史作答保留在库里。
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

  Future<void> setQuestionTags(
    String questionId,
    Iterable<String> names,
  ) async {
    final question = await questions.byId(questionId);
    if (question == null) throw const UserFailure('未找到这道题');
    await questions.setTags(questionId, names);
  }

  /// 改写题干、参考解法与标签；掌握度与复习调度保持不变。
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
      await questions.setTags(questionId, tagNames, transaction: txn);
    });
  }

  /// 把题目移到另一个课程或移出课程；只改归属，不动题干与调度。
  Future<WriteResult> setQuestionGoal(String questionId, String? goalId) {
    return transactions.run((txn) async {
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) throw const UserFailure('未找到这道题');
      if (question.goalId == goalId) {
        return const WriteResult.skipped('这道题已经在这个课程里');
      }
      if (goalId != null) {
        final goal = await tasks.goalById(goalId, transaction: txn);
        if (goal == null) throw const UserFailure('未找到这个课程');
      }
      await txn.updateValues('question', questionId, {'goal_id': goalId});
      await receipts.create(
        actionKind: 'set_question_goal',
        summary: goalId == null ? '移出课程' : '移动题目到课程',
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
