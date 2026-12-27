import 'package:path/path.dart' as p;

import '../ai/ai_chat_service.dart';
import '../ai/buddy_capabilities.dart';
import '../ai/buddy_prompt.dart';
import '../ai/llm_client.dart';
import '../data/asset_store.dart';
import '../data/db/undo_changes.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/attempt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/question_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/action_receipt.dart';
import '../domain/models/answer_draft.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/chat_message_payload.dart';
import '../domain/models/conversation.dart';
import '../domain/models/material.dart' show MaterialPageUnavailable;
import '../domain/models/question.dart';
import '../domain/models/source_excerpt.dart';
import '../domain/models/study.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/notices.dart';
import '../domain/rules/read_visibility.dart';
import '../domain/rules/text.dart';
import 'answer_outcome.dart';
import 'answer_pipeline.dart';
import 'answer_storage.dart';
import 'buddy_actions.dart';
import 'context_service.dart';
import 'memory_recall.dart';
import 'memory_view.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'similar_questions.dart';
import 'user_failure.dart';

/// 点击求助时标明的材料位置。三个字段都为空表示当时未关联材料。
typedef QuestionHelpSource = ({
  String? materialId,
  int? pageNo,
  String? pageId,
});

/// 一道题的当前视图：原题、历史尝试、当前草稿与帮助线程消息。
class QuestionView {
  const QuestionView({
    required this.question,
    required this.attempts,
    this.materialSources = const QuestionMaterialSources(),
    this.openAttempt,
    this.recentMessages = const [],
    this.memoryItems = const [],
    this.tagProposals = const [],
    this.originConversationId,
    this.originDeleted = false,
    this.helpThreadPreviews = const [],
    this.similar = const [],
  });

  final Question question;
  final QuestionMaterialSources materialSources;

  QuestionHelpSource get helpSource {
    final current = materialSources.available.firstOrNull;
    return (
      materialId: current?.materialId,
      pageNo: current?.pageNo,
      pageId: current?.pageId,
    );
  }

  final List<Attempt> attempts;
  final Attempt? openAttempt;

  /// 离线并行作答后，较早的草稿仍可只读查看，不计为已提交的练习。
  List<Attempt> get otherDrafts => [
    for (final attempt in attempts)
      if (attempt.isOpen &&
          attempt.id != openAttempt?.id &&
          AnswerDraft.from(attempt).hasContent)
        attempt,
  ];

  /// 本题各次作答的求助线程消息；自由讨论里提到本题的消息不再汇入（ADR-0155）。
  final List<ChatMessage> recentMessages;
  final List<MemoryItemView> memoryItems;

  /// 批改消息里的建议标签（清单 B21）：已忽略的不出现，采用后又撤销的回到
  /// 待处理。
  final List<SuggestedTagProposal> tagProposals;

  /// 这道题真正的来源讨论；求助线程不占用来源，来源为空时这里也为空。
  final String? originConversationId;

  /// 题目记着来源链接，但链接指向的讨论已经不在了；界面显示“来源已删除”。
  final bool originDeleted;

  /// 各求助线程最近一条有内容的消息，按消息时间倒序排列。
  final List<ChatMessage> helpThreadPreviews;
  String? get helpThreadId => helpThreadPreviews.firstOrNull?.conversationId;

  /// 只读相似题关联，按同标签交集与题干相似度排序。
  final List<SimilarQuestion> similar;

  /// 是否至少已有一次已提交的作答。
  bool get hasSubmittedAttempt => attempts.any((attempt) => attempt.submitted);
}

/// 批改消息里的一条建议标签（清单 B21）。
///
/// `grading_json.suggested_tags` 只决定建议内容，是否加到题目由这条提案表达：
/// 采用时把标签写成 `link` 并把提案标为 `accepted`，忽略时标为 `dismissed`。
/// 采用回执被撤销之后，提案按待处理重新显示，用户可以再决定一次。
class SuggestedTagProposal {
  const SuggestedTagProposal({
    required this.messageId,
    required this.proposalId,
    required this.tags,
    required this.status,
    this.receiptId,
    this.receiptReverted = false,
  });

  /// 这条提案所在的批改消息与提案编号；提案编号取作答编号，重批同一作答只
  /// 替换同一条提案。
  final String messageId;
  final String proposalId;
  final List<String> tags;

  /// `pending`、`accepted` 或 `dismissed`。
  final String status;
  final String? receiptId;

  /// 采用回执是否已被撤销；撤销之后回到待处理。
  final bool receiptReverted;

  /// 还在等用户决定：新提案，或者采用回执刚被撤销。
  bool get pending =>
      status == 'pending' || (status == 'accepted' && receiptReverted);

  /// 已经采用且回执仍有效；这一条只读显示，不再提供按钮。
  bool get accepted => status == 'accepted' && !receiptReverted;

  bool get dismissed => status == 'dismissed';
}

/// 从批改消息里取出建议标签提案；已忽略的不再显示。
///
/// [revertedReceipts] 是已经撤销的回执编号：采用之后又撤销的那一条重新按待
/// 处理返回，回执过期或被清理过的不在此列，仍按已采用显示。
///
/// 重批和撤销批改都会改变作答里的建议。只显示与当前批改一致的最后一条提案。
List<SuggestedTagProposal> suggestedTagProposals(
  Iterable<ChatMessage> messages, {
  required Iterable<Attempt> attempts,
  Set<String> revertedReceipts = const {},
}) {
  final current = {
    for (final attempt in attempts) attempt.id: attempt.grading?.suggestedTags,
  };
  final latest = <String, SuggestedTagProposal>{};
  for (final message in messages) {
    final payload = message.payload;
    if (payload == null) continue;
    for (final proposal in payload.tagProposals) {
      final tags = _proposalTags(proposal.input);
      final saved = current[proposal.id];
      if (message.attemptId != proposal.id ||
          tags.isEmpty ||
          saved == null ||
          !LearningService._sameTagNames(tags, saved)) {
        continue;
      }
      final receiptId = proposal.receiptId;
      latest[proposal.id] = SuggestedTagProposal(
        messageId: message.id,
        proposalId: proposal.id,
        tags: tags,
        status: proposal.status,
        receiptId: receiptId,
        receiptReverted:
            receiptId != null && revertedReceipts.contains(receiptId),
      );
    }
  }
  return [
    for (final proposal in latest.values)
      if (!proposal.dismissed) proposal,
  ];
}

List<String> _proposalTags(Object? input) {
  if (input is! Map) return const [];
  final raw = input['tags'];
  if (raw is! List) return const [];
  return [
    for (final tag in raw)
      if (tag is String && tag.trim().isNotEmpty) tag.trim(),
  ];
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

  /// 应用是否实际交付有效的提示或讲解正文。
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

  final List<Tag> goals;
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
    final threadIds = <String>{};
    final previews = [
      for (final message in threadMessages.reversed)
        if ((message.content.trim().isNotEmpty || message.hasImages) &&
            threadIds.add(message.conversationId))
          message,
    ];
    final memoryItems = await _memoryItemsFromMessages(threadMessages);
    return QuestionView(
      question: loaded,
      materialSources: await questions.materialSources(questionId),
      attempts: recordAttempts,
      openAttempt: open,
      recentMessages: threadMessages,
      memoryItems: memoryItems,
      tagProposals: await _tagProposalsOf(threadMessages, recordAttempts),
      originConversationId: origin.conversationId,
      originDeleted: origin.deleted,
      helpThreadPreviews: previews,
      similar: await _similarOf(loaded),
    );
  }

  /// 批改消息里的建议标签与它们的回执状态；撤销过的采用回退成待处理。
  Future<List<SuggestedTagProposal>> _tagProposalsOf(
    List<ChatMessage> messages,
    List<Attempt> records,
  ) async {
    final states = await receipts.statesForIds([
      for (final message in messages)
        for (final proposal in message.payload?.tagProposals ?? const [])
          if (proposal.receiptId case final String id) id,
    ]);
    final reverted = {
      for (final entry in states.entries)
        if (entry.value == ReceiptState.reverted) entry.key,
    };
    return suggestedTagProposals(
      messages,
      attempts: records,
      revertedReceipts: reverted,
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

  Future<List<Question>> questionsForMaterialPage(String pageId) =>
      questions.forMaterialPage(pageId);

  Future<bool> questionSourceCurrent(
    String id,
    QuestionMaterialSource source,
  ) => questions.sourceCurrent(id, source);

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
    RecordsDueFilter? dueFilter,
    ReadVisibility? visible,
  }) => runtime.watch(
    tables: ScreenTables.records,
    read: () => recordsView(filter: filter, limit: limit, dueFilter: dueFilter),
    visible: visible,
  );

  Future<Map<String, Map<QuestionMastery, int>>> masteryByTag() =>
      questions.masteryByTag();

  Future<RecordsView> recordsView({
    RecordsFilter filter = RecordsFilter.none,
    int limit = 30,
    RecordsDueFilter? dueFilter,
    ({String updatedAt, String id})? after,
  }) async {
    final goalFilter = filter.unassignedOnly ? null : filter.goalId;
    final (goals, rawRecords, rawQuestions) = await (
      tasks.allTags(),
      conversations.list(goalId: goalFilter, limit: limit, after: after),
      questions.list(
        goalId: goalFilter,
        mastery: filter.mastery,
        tagName: filter.tagName,
        dueFilter: dueFilter,
        now: runtime.policy.now,
        limit: limit,
      ),
    ).wait;

    final filteredRecords = filter.unassignedOnly
        ? rawRecords.where((r) => r.goalId == null).toList(growable: false)
        : rawRecords;
    final filteredQuestions = filter.unassignedOnly
        ? rawQuestions.where((q) => q.goalId == null).toList(growable: false)
        : rawQuestions;
    // 整页题目的最近作答与未提交草稿各用一条语句取回，避免逐题查询。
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
      for (final question in hydratedQuestions) ...question.tagNames,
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
    return questions.duplicateCandidates(
      matchesStem: compareText ? (stem) => normalize(stem) == key : null,
      imageHashes: images,
    );
  }

  /// 录入一道独立题目，并自动建立初始草稿作答。
  Future<String> capture({
    String title = '',
    required String stem,
    String? goalId,
    String? conversationId,
    String? originMessageId,
    String? materialId,
    int? pageNo,
    String? expectedPageId,
    void Function()? onSourceUnavailable,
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
      // 框选缓存读失败时不能将临时绝对路径当作题图哈希写入或同步。
      if (ingested.refs.any(p.isAbsolute)) {
        throw const UserFailure('图片没有读进来，可以重新选图后保存。');
      }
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
      var sourceUnavailable = false;
      final saved = await transactions.run((txn) async {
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
          originMessageId: originMessageId,
          materialId: pageNo == null ? materialId : null,
          title: title,
          stem: text,
          imageHashes: ingested.refs,
          referenceSolution: referenceSolution,
          tags: tagNames,
          transaction: txn,
        );
        // 出处是可选内容。查重期间原页可能失效，仍保存题干和图片。
        if (pageNo != null && materialId != null) {
          try {
            await questions.addMaterialPage(
              questionId,
              materialId: materialId,
              pageNo: pageNo,
              pageId: expectedPageId,
              transaction: txn,
            );
          } on MaterialPageUnavailable {
            sourceUnavailable = true;
          }
        }
        await attempts.ensureOpen(questionId, transaction: txn);
        return questionId;
      });
      if (sourceUnavailable) onSourceUnavailable?.call();
      return saved;
    } finally {
      ingested.markSettled();
    }
  }

  /// 继续这道题未提交的作答，没有草稿时新建。只有用户明确放弃当前草稿时
  /// 才传 [fresh]，从列表或待办进入“重做”时仍需保留后来出现的草稿。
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

  /// 保存成功返回 null。打开编辑后别处也改过正文或图片时，返回当前内容供核对。
  Future<AnswerDraft?> saveDraft({
    required String attemptId,
    required String draftText,
    String approach = '',
    List<String> imageHashes = const [],
    AnswerDraft? expectedDraft,
  }) async {
    final requestEpoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      final before = await attempts.byId(attemptId, transaction: txn);
      if (before == null) throw const UserFailure('未找到这次作答');
      if (before.submitted) {
        throw const UserFailure('这次作答已经提交，草稿不能再修改');
      }
      if (expectedDraft != null) {
        final current = AnswerDraft.forEditing(before);
        if (current != expectedDraft) {
          final next = AnswerDraft(
            answer: draftText,
            solution: approach,
            images: imageHashes,
          );
          return current == next ? null : current;
        }
      }
      await attempts.saveDraft(
        attemptId,
        draftText: draftText,
        imageHashes: imageHashes,
        approach: approach,
        transaction: txn,
      );
      return null;
    });
  }

  /// 对一道题发起提示、分步讲解或正式批改（ADR-0154）。
  ///
  /// 提示或讲解交付有效正文后，作答会留下应用内求助记录，供计算复习间隔。
  /// 批改只写入模型结论，用户判定和掌握度保持原样。
  Future<HelpResult> help({
    required String questionId,
    required BuddyMode mode,
    String draftInput = '',
    ({String id, AnswerDraft draft})? expectedGrade,
    QuestionHelpSource? expectedSource,
    SelectedSources selectedSources = const {},
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
  }) async {
    final requestEpoch = runtime.dataEpoch;
    final loaded = await questions.load(questionId);
    if (loaded == null) throw const UserFailure('未找到这道题');

    // 点击与发送之间会保存草稿，不让这期间同步来的新出处随本轮发送。
    if (expectedSource != null &&
        (expectedSource.materialId != loaded.materialId ||
            expectedSource.pageNo != loaded.pageNo)) {
      throw const UserFailure('题目的材料出处已变化，请核对后再求助');
    }

    // 订正页只批改用户刚看到的那份作答，避免为已失效的请求调用模型。
    final gradeTarget = mode == BuddyMode.grade
        ? (await attempts.openFor(questionId) ??
              await attempts.latestSubmitted(questionId))
        : null;
    if (expectedGrade != null &&
        (gradeTarget == null ||
            gradeTarget.id != expectedGrade.id ||
            gradeTarget.submitted ||
            AnswerDraft.forEditing(gradeTarget) != expectedGrade.draft)) {
      throw const UserFailure('作答已更新，请返回草稿核对后再批改');
    }
    final Attempt storedAttempt =
        gradeTarget ??
        await transactions.run<Attempt>((txn) async {
          ensureAnswerEpoch(runtime, requestEpoch);
          return attempts.ensureOpen(questionId, transaction: txn);
        });
    // 只用同一份已保存作答的图文，避免把页面中的旧文字和新同步的图片拼在一起。
    if (draftInput.trim().isNotEmpty &&
        draftInput.trim() != storedAttempt.fullAnswerText) {
      throw const UserFailure('作答已更新，请返回草稿核对后再求助');
    }

    final reusedPages = await _usedPagesOfLatestHelp(storedAttempt.id);
    final facts = await context.load(
      ContextRequest(
        question: loaded,
        attempt: storedAttempt,
        mode: mode,
        goalId: loaded.goalId,
        materialId: loaded.materialId,
        pageNo: loaded.pageNo,
        conversationId: loaded.conversationId,
        query: loaded.displayStem,
        selectedSources: selectedSources,
        reusedPageKeys: reusedPages,
      ),
    );
    if (expectedSource != null &&
        expectedSource.pageId != facts.materialPage?.id) {
      throw const UserFailure('题目的材料页已变化，请核对后再求助');
    }

    final prompt = modePrompt(mode);
    // 题干为空、只有题图的题目，一张图都发不出去就没有可核对的内容：按“未发送”
    // 收尾，不调用模型，也不把这一轮的结果计入学习事实。
    final imageOnly =
        loaded.stem.trim().isEmpty && loaded.imageHashes.isNotEmpty;
    // 题图在前、作答图片在后：批改与讲解要同时看到题目和这次写的答案（B6）。
    final answerImages = [
      for (final hash in storedAttempt.imageHashes)
        if (!loaded.imageHashes.contains(hash)) hash,
    ];
    final run = await runAnswer(
      ai: ai,
      filesDir: () => runtime.filesDir,
      runtime: runtime,
      requestEpoch: requestEpoch,
      request: AnswerRequest(
        context: facts,
        prompt: prompt,
        text: prompt,
        imagePaths: [...loaded.imageHashes, ...answerImages],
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
        outcome.omittedImages.isNotEmpty &&
        (imageOnly || mode == BuddyMode.grade);
    var usedHint = false;
    final replyGrade = run.usable && !imagesBlocked
        ? run.answer?.gradeResult
        : null;
    var gradeResult = replyGrade;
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
      await transactions.run((txn) async {
        ensureAnswerEpoch(runtime, requestEpoch);
        final current = await questions.byId(questionId, transaction: txn);
        final target = await attempts.byId(storedAttempt.id, transaction: txn);
        if (current == null ||
            target == null ||
            target.questionId != questionId) {
          throw const UserFailure('题目或作答已删除，无法保存回答');
        }
        // 模型返回前，同一条作答的图文可能已变，也可能同步了另一份更新的草稿。
        // 迟到的批改只留在原求助线程，不能通过更新写入时间改变当前草稿。
        if (mode == BuddyMode.grade &&
            gradeResult != null &&
            (gradeResult!.attemptId != target.id ||
                storedAttempt.submitted != target.submitted ||
                AnswerDraft.forEditing(storedAttempt) !=
                    AnswerDraft.forEditing(target) ||
                (!target.submitted &&
                    (await attempts.openFor(
                          questionId,
                          transaction: txn,
                        ))?.id !=
                        target.id))) {
          gradeResult = null;
        }
        // 每次作答的求助消息都写进它的专属线程；线程经 attempt_id 显式归属。
        final thread = await conversations.byAttempt(
          target.id,
          transaction: txn,
        );
        // 模型返回前出处可能已变化。新线程只沿用本轮实际参考且仍有效的
        // 位置；已有线程保留它自己的选择。
        final source = thread == null && facts.material != null
            ? (await questions.materialSources(questionId, transaction: txn))
                  .available
                  .where(
                    (s) =>
                        s.materialId == facts.material!.id &&
                        s.pageNo == loaded.pageNo &&
                        s.pageId == facts.materialPage?.id,
                  )
                  .firstOrNull
            : null;
        final convId =
            thread?.id ??
            await conversations.create(
              title: current.displayTitle,
              goalId: current.goalId,
              materialId: source?.materialId,
              pageNo: source?.pageNo,
              attemptId: target.id,
              transaction: txn,
            );
        String? gradeReceipt;

        // 简要提示与完整讲解实际交付有效正文后才标记本次作答有求助记录
        // （02 §3.2）。失败、停止与截断的部分正文不标记。
        if ((mode == BuddyMode.hint || mode == BuddyMode.explain) &&
            effectiveDelivery) {
          await attempts.markUsedHint(target.id, transaction: txn);
          usedHint = true;
        }
        final grade = gradeResult;
        if (mode == BuddyMode.grade && grade != null) {
          final undo = UndoChanges(txn);
          await undo.capture(
            'attempt',
            target.id,
            only: {'grading_json', 'feedback'},
          );
          await attempts.setModelAssessment(
            target.id,
            result: grade.modelResult,
            modelBasis: grade.modelBasis,
            firstErrorPoint: grade.firstErrorPoint,
            errorLine: grade.errorLine,
            suggestedMastery: grade.suggestedMastery,
            suggestedTags: grade.suggestedTags,
            feedback: grade.feedback,
            transaction: txn,
          );
          gradeReceipt = await receipts.create(
            actionKind: 'grade_attempt',
            summary: '写入模型批改意见',
            undoPayloadJson: await undo.encode(),
            transaction: txn,
          );
        }
        var payload = ChatMessagePayload(
          fromModel: outcome.fromModel,
          stopped: outcome.stopped,
          interrupted: outcome.interrupted,
          modelFailed: outcome.modelFailed,
          failureName: outcome.modelFailed ? outcome.failure?.name : null,
          quotaReason: outcome.modelFailed ? outcome.quotaReason?.name : null,
          notices: outcome.notices,
          memoryItems: cards.cards,
          citations: citations ?? const [],
          operations: [
            if (gradeReceipt != null)
              ChatOperationReceipt(receiptId: gradeReceipt, text: '写入模型批改意见'),
          ],
          usedPages: run.usedPages,
        );
        // 清单 B21：模型建议的标签写成一条待确认的提案，用户确认之后才加到
        // 题目上；`grading_json` 里已有的建议原样保留，不改写。
        final suggestedTags = mode == BuddyMode.grade && grade != null
            ? grade.suggestedTags
            : const <String>[];
        if (suggestedTags.isNotEmpty) {
          payload = payload.addTagProposal(
            id: grade!.attemptId,
            tags: suggestedTags,
          );
        }
        // 批改工具给出的错点和依据可能没有写进回复正文。答题内容改变后，
        // 这些说明留在原求助记录中，不再成为当前答案的批改和建议。
        final paragraphs = [deliveredText];
        if (mode == BuddyMode.grade &&
            replyGrade != null &&
            replyGrade.attemptId == target.id) {
          for (final detail in [
            replyGrade.feedback,
            replyGrade.firstErrorPoint,
            replyGrade.modelBasis,
          ]) {
            final text = detail?.trim() ?? '';
            if (text.isNotEmpty && !paragraphs.any((p) => p.contains(text))) {
              paragraphs.add(text);
            }
          }
        }
        return conversations.append(
          convId,
          role: MessageRole.assistant,
          attemptId: target.id,
          helpKind: switch (mode) {
            BuddyMode.hint => MessageHelpKind.hint,
            BuddyMode.explain => MessageHelpKind.explain,
            BuddyMode.grade => MessageHelpKind.grade,
            BuddyMode.chat => null,
          },
          content: paragraphs.join('\n\n'),
          payload: payload,
          transaction: txn,
        );
      });
      // 模型发起的记忆写入一律保留在待确认卡片，不再按 source 自动落库（ADR-0166）。
    }

    // 订正页据此识别批改期间换过的草稿，即使两次作答的内容恰好相同。
    final latestDraft = expectedGrade == null
        ? null
        : await attempts.openFor(questionId);
    final refreshed = latestDraft ?? await attempts.byId(storedAttempt.id);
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

  /// 提交一次作答并在同一事务内更新复习建议（00 §4 R3）。
  ///
  /// [isCorrect] 和 [masteryOverride] 分别记录用户确认的对错与主动选择的掌握度。
  /// 未判定时不采纳模型判分，未选择档位时保留原评价。单独关联本题的待办
  /// 随作答一并完成，撤销时整组恢复。传入 [expectedDraft] 时，正文和图片
  /// 必须与用户确认的内容相同，否则保留现有作答和调度。
  Future<WriteResult> submit({
    required String attemptId,
    required String answerText,
    String approach = '',
    List<String> imageHashes = const [],
    required bool? isCorrect,
    List<String>? tagNames,
    QuestionMastery? masteryOverride,
    AnswerDraft? expectedDraft,
  }) {
    final requestEpoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      final before = await attempts.byId(attemptId, transaction: txn);
      if (expectedDraft != null &&
          (before == null ||
              before.submitted ||
              AnswerDraft.forEditing(before) != expectedDraft)) {
        return const WriteResult.skipped('作答已更新，请核对后再确认');
      }
      if (before == null) throw const UserFailure('未找到这次作答');
      if (before.submitted) {
        throw const UserFailure('这次作答已经提交，请新建一次作答');
      }
      final current = await attempts.openFor(
        before.questionId,
        transaction: txn,
      );
      if (current?.id != before.id) {
        return const WriteResult.skipped('作答已更新，请核对后再确认');
      }
      final question = await questions.byId(
        before.questionId,
        transaction: txn,
      );
      if (question == null) throw const UserFailure('未找到对应的题目');

      final now = runtime.policy.now;
      final transition = nextMasteryTransition(
        currentMastery: question.mastery,
        currentIntervalDays: question.intervalDays,
        currentNextReviewAt: question.nextReviewAt,
        masteryOverride: masteryOverride,
        isCorrect: isCorrect,
        memory: isCorrect == true
            ? reviewMemory(
                await attempts.submittedForQuestion(
                  question.id,
                  transaction: txn,
                ),
              )
            : const Sm2State(),
        usedHint: before.usedHint,
        now: now,
      );
      final changedMastery = transition.mastery != question.mastery;
      final changedSchedule =
          changedMastery ||
          transition.intervalDays != question.intervalDays ||
          transition.nextReviewAt != question.nextReviewAt;

      final todoIds = await tasks.todosForSingleQuestion(
        question.id,
        transaction: txn,
      );
      final undo = UndoChanges(txn);
      if (changedSchedule || tagNames != null) {
        await undo.capture(
          'question',
          question.id,
          only: {'mastery', 'interval_days', 'next_review_at'},
        );
      }
      await undo.capture(
        'attempt',
        attemptId,
        only: {
          'answer_text',
          'approach',
          'image_hashes_json',
          'is_correct',
          'submitted_at',
          'grading_json',
          'feedback',
        },
      );
      for (final todoId in todoIds) {
        await undo.capture('plan_item', todoId, only: {'status'});
      }
      await attempts.submit(
        attemptId,
        answerText: answerText,
        imageHashes: imageHashes,
        approach: approach,
        isCorrect: isCorrect,
        transaction: txn,
      );
      if (changedSchedule) {
        await questions.applySchedule(
          question.id,
          transition,
          transaction: txn,
        );
      }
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
        summary: changedMastery
            ? '提交作答（${transition.mastery.label}）'
            : switch (isCorrect) {
                true => '记录作答（做对了）',
                false => '记录作答（做错了）',
                null => '保存作答',
              },
        undoPayloadJson: await undo.encode(),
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
      if (mastery == QuestionMastery.unknown || mastery == question.mastery) {
        return const WriteResult.skipped('掌握度没有变化');
      }
      final now = runtime.policy.now;
      final transition = manualMasteryOverride(
        targetMastery: mastery,
        currentIntervalDays: question.intervalDays,
        currentNextReviewAt: question.nextReviewAt,
        now: now,
      );
      final undo = UndoChanges(txn);
      await undo.capture(
        'question',
        questionId,
        only: {'mastery', 'interval_days', 'next_review_at'},
      );
      await questions.applySchedule(questionId, transition, transaction: txn);
      await receipts.create(
        actionKind: 'set_question_mastery',
        summary: mastery.isRated ? '掌握度改为 ${mastery.label}' : '清除掌握度',
        undoPayloadJson: await undo.encode(),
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
      final label = stem.isEmpty ? '图片题' : truncateCodePoints(stem, 20);
      final undo = UndoChanges(txn);
      await undo.captureTree('question', questionId, only: {'deleted_at'});
      await questions.delete(questionId, transaction: txn);
      await receipts.create(
        actionKind: 'delete_question',
        summary: '删除题目：$label',
        undoPayloadJson: await undo.encode(),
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

  Future<WriteResult> addQuestionMaterialPage(
    String id, {
    required String materialId,
    required int pageNo,
    required String pageId,
  }) => _changeQuestionSource(
    id,
    adding: true,
    write: (txn) async {
      final sources = await questions.materialSources(id, transaction: txn);
      if (sources.available.any(
        (s) =>
            s.materialId == materialId &&
            s.pageNo == pageNo &&
            s.pageId == pageId,
      )) {
        return const WriteResult.skipped('已添加过这处材料');
      }
      try {
        await questions.addMaterialPage(
          id,
          materialId: materialId,
          pageNo: pageNo,
          pageId: pageId,
          transaction: txn,
        );
      } on MaterialPageUnavailable {
        throw const UserFailure('找不到所选的材料页，请重新选择');
      }
      return const WriteResult.applied();
    },
  );

  Future<WriteResult> removeQuestionMaterialSource(
    String id,
    QuestionMaterialSource source,
  ) => _changeQuestionSource(
    id,
    adding: false,
    write: (txn) async {
      final removed = await questions.removeMaterialSource(
        id,
        source,
        transaction: txn,
      );
      if (!removed) return const WriteResult.skipped('材料出处已变化，请重新选择');
      return const WriteResult.applied();
    },
  );

  Future<WriteResult> _changeQuestionSource(
    String id, {
    required bool adding,
    required Future<WriteResult> Function(WriteTransaction) write,
  }) {
    final requestEpoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      if (await questions.byId(id, transaction: txn) == null) {
        throw const UserFailure('未找到这道题');
      }
      final undo = UndoChanges(txn);
      await undo.capture('question', id, only: {'updated_at'});
      final result = await write(txn);
      if (!result.changed) return result;
      final receiptId = await receipts.create(
        actionKind: adding ? 'add_question_source' : 'remove_question_source',
        summary: adding ? '添加材料出处' : '移除材料出处',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 改写题干、参考解法与标签；掌握度与复习调度保持不变。
  ///
  /// 只改题干与参考解法时不动标签：标签有单独的多选入口（清单 B5），编辑题目
  /// 顺带清空标签会让一道题的归属悄悄消失。写入写前后像回执，提示条可撤销
  /// （清单 B14）。
  Future<WriteResult> updateQuestionContent(
    String questionId, {
    String? title,
    String? stem,
    String? referenceSolution,
    Iterable<String>? tagNames,
  }) {
    final editedStem = stem?.trim();
    final requestEpoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) throw const UserFailure('未找到这道题');
      final name = title?.trim() ?? question.title;
      final text = editedStem ?? question.stem.trim();
      if (text.isEmpty && !question.hasImages) {
        throw const UserFailure('题干不能为空');
      }
      final solution = referenceSolution == null
          ? question.referenceSolution
          : referenceSolution.trim();
      final tagsChanged =
          tagNames != null && !_sameTagNames(tagNames, question.tagNames);
      if (name == question.title &&
          text == question.stem.trim() &&
          solution == question.referenceSolution.trim() &&
          !tagsChanged) {
        return const WriteResult.skipped('题目内容没有变化');
      }
      final undo = UndoChanges(txn);
      await undo.capture(
        'question',
        questionId,
        only: {'stem', 'reference_solution', 'updated_at'},
      );
      await questions.updateContent(
        questionId,
        title: name,
        stem: text,
        imageHashes: question.imageHashes,
        referenceSolution: solution,
        transaction: txn,
      );
      if (tagsChanged) {
        await questions.setTags(questionId, tagNames, transaction: txn);
      }
      final receiptId = await receipts.create(
        actionKind: 'update_question',
        summary: '编辑题目',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return WriteResult.applied(receiptId: receiptId);
    });
  }

  static bool _sameTagNames(Iterable<String> left, Iterable<String> right) {
    final names = {for (final name in left) name.trim()};
    final current = {for (final name in right) name.trim()};
    return names.length == current.length && names.containsAll(current);
  }

  /// 把题目移到另一个标签或移出标签；只改归属，不动题干与调度。
  Future<WriteResult> setQuestionGoal(String questionId, String? goalId) {
    return transactions.run((txn) async {
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) throw const UserFailure('未找到这道题');
      if (question.goalId == goalId) {
        return const WriteResult.skipped('这道题已经在这个标签里');
      }
      if (goalId != null) {
        final goal = await tasks.goalById(goalId, transaction: txn);
        if (goal == null) throw const UserFailure('未找到这个标签');
      }
      final undo = UndoChanges(txn);
      await undo.capture('question', questionId, only: {'updated_at'});
      await questions.setGoal(questionId, goalId, transaction: txn);
      await receipts.create(
        actionKind: 'set_question_goal',
        summary: goalId == null ? '移出标签' : '移动题目到标签',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  /// 整体替换题目标签列表（清单 B5）；常用与非常用标签一起写，回执可撤销。
  Future<WriteResult> setQuestionTagList(String questionId, List<Tag> tags) {
    return transactions.run((txn) async {
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) throw const UserFailure('未找到这道题');
      final undo = UndoChanges(txn);
      await undo.capture('question', questionId, only: {'updated_at'});
      await questions.setTagList(questionId, tags, transaction: txn);
      final receiptId = await receipts.create(
        actionKind: 'set_question_tags',
        summary: _tagSummary(tags),
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 给题目补一个标签。
  Future<WriteResult> addQuestionTag(String questionId, Tag tag) {
    return transactions.run((txn) async {
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) throw const UserFailure('未找到这道题');
      final undo = UndoChanges(txn);
      await undo.capture('question', questionId, only: {'updated_at'});
      await questions.addTag(questionId, tag, transaction: txn);
      final receiptId = await receipts.create(
        actionKind: 'add_question_tag',
        summary: '给题目加标签：${tag.title}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 从题目上移除一个标签；标签本身与其它标签保持不变。
  Future<WriteResult> removeQuestionTag(String questionId, String tagId) {
    return transactions.run((txn) async {
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) throw const UserFailure('未找到这道题');
      final undo = UndoChanges(txn);
      await undo.capture('question', questionId, only: {'updated_at'});
      await questions.removeTag(questionId, tagId, transaction: txn);
      final receiptId = await receipts.create(
        actionKind: 'remove_question_tag',
        summary: '移除题目标签',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 把作答区选来的照片写进附件缓存，返回可以写进 `attempt.image_hashes_json`
  /// 的内容哈希（清单 B6）。
  ///
  /// 取图、框选与压缩由界面完成；这里只去重并按内容哈希存文件。写不进缓存的
  /// 图片直接跳过，返回的列表可能比传入的短。
  Future<List<String>> storeAnswerImages(List<String> paths) async {
    if (paths.isEmpty) return const [];
    final ingested = await _cache.ingest(paths);
    try {
      return [
        for (final ref in ingested.refs)
          if (AssetStore.isHash(ref)) ref,
      ];
    } finally {
      ingested.markSettled();
    }
  }

  /// 点击后在写事务内重新核对作答、批改与提案状态，避免旧卡片重复写入。
  Future<(ChatMessagePayload, List<String>)> _pendingTagProposal(
    WriteTransaction txn,
    String messageId,
    String proposalId, {
    String? questionId,
  }) async {
    final attempt = await attempts.byId(proposalId, transaction: txn);
    if (attempt == null ||
        (questionId != null && attempt.questionId != questionId)) {
      throw const UserFailure('找不到这道题对应的作答');
    }
    final messages = await conversations.messagesForQuestion(
      attempt.questionId,
    );
    final proposals = await _tagProposalsOf(messages, [attempt]);
    final current = proposals
        .where((item) => item.messageId == messageId && item.pending)
        .firstOrNull;
    if (current == null) throw const UserFailure('这条建议标签已变更或已处理');
    return (
      messages.firstWhere((m) => m.id == messageId).payload!,
      current.tags,
    );
  }

  /// 采用批改建议的标签（清单 B21）：把标签加到题目、写一条可撤销回执，并把
  /// 批改消息里的提案标为已采用。
  ///
  /// 回执只记题目关联与题目行：撤销之后标签回到采用前；提案的状态不随回执
  /// 回退，界面按回执是否被撤销把它重新显示为待处理。
  Future<WriteResult> acceptSuggestedTags({
    required String questionId,
    required String messageId,
    required String proposalId,
    required List<String> tags,
  }) {
    final requestEpoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      final question = await questions.byId(questionId, transaction: txn);
      if (question == null) throw const UserFailure('未找到这道题');
      final (payload, names) = await _pendingTagProposal(
        txn,
        messageId,
        proposalId,
        questionId: questionId,
      );
      if (!_sameTagNames(tags, names)) throw const UserFailure('建议标签已变更，请重新确认');
      final undo = UndoChanges(txn);
      await undo.capture('question', questionId, only: {'updated_at'});
      for (final name in names) {
        await questions.addTag(
          questionId,
          Tag(id: '', title: name),
          transaction: txn,
        );
      }
      final receiptId = await receipts.create(
        actionKind: 'accept_suggested_tags',
        summary: _suggestedTagSummary(names),
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      final resolved = payload.resolveTagProposal(
        proposalId,
        accepted: true,
        receiptId: receiptId,
      );
      if (resolved == null) throw const UserFailure('这条建议标签已经处理过');
      await conversations.updatePayload(
        messageId,
        (_) => resolved,
        transaction: txn,
      );
      return WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 忽略批改建议的标签（清单 B21）：只把提案标为已忽略，不动题目。
  Future<void> dismissSuggestedTags({
    required String messageId,
    required String proposalId,
  }) {
    final requestEpoch = runtime.dataEpoch;
    return transactions.run((txn) async {
      ensureAnswerEpoch(runtime, requestEpoch);
      final (payload, _) = await _pendingTagProposal(
        txn,
        messageId,
        proposalId,
      );
      final resolved = payload.resolveTagProposal(proposalId, accepted: false);
      if (resolved == null) throw const UserFailure('这条建议标签已经处理过');
      await conversations.updatePayload(
        messageId,
        (_) => resolved,
        transaction: txn,
      );
    });
  }

  static String _suggestedTagSummary(List<String> tags) {
    final head = tags.take(2).join('、');
    return tags.length > 2
        ? '采用建议标签（$head 等 ${tags.length} 个）'
        : '采用建议标签（$head）';
  }

  static String _tagSummary(List<Tag> tags) => tags.isEmpty
      ? '清空题目标签'
      : '更新题目标签（${tags.take(2).map((tag) => tag.title).join('、')}'
            '${tags.length > 2 ? ' 等 ${tags.length} 个' : ''}）';

  Future<List<MemoryItemView>> _memoryItemsFromMessages(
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
}

class CaptureCancelled implements Exception {
  const CaptureCancelled();
}
