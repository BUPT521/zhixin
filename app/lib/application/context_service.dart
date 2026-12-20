import 'dart:async';

import '../data/repository/attempt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/knowledge_tag_repository.dart';
import '../data/repository/material_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/question_repository.dart';
import '../data/repository/study_log_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/buddy_protocol.dart';
import '../domain/models/chat_message_payload.dart';
import '../domain/models/conversation.dart';
import '../domain/models/evidence.dart';
import '../domain/models/material.dart';
import '../domain/models/question.dart';
import '../domain/models/study.dart';
import 'evidence_service.dart';
import 'memory_recall.dart';
import 'service_runtime.dart';

/// 一次回答最多带上的其他材料页与较早讨论条数。
const int maxContextMaterialHits = 5;
const int maxContextRelatedRecords = 5;
const int maxContextEvidenceHits = 5;

/// 组装一次回答需要的最小上下文，并统一执行防剧透屏蔽、记忆召回与检索计数。
class ContextService {
  ContextService({
    required this.tasks,
    required this.attempts,
    required this.memories,
    required this.conversations,
    required this.materials,
    required this.runtime,
    this.questions,
    this.tags,
    this.studyLogs,
    this.evidence,
    this.personaSource,
  });

  final TaskRepository tasks;
  final AttemptRepository attempts;
  final QuestionRepository? questions;
  final KnowledgeTagRepository? tags;
  final StudyLogRepository? studyLogs;
  final MemoryRepository memories;
  final ConversationRepository conversations;
  final MaterialRepository materials;
  final ServiceRuntime runtime;
  final EvidenceService? evidence;
  final Future<BuddyPersona?> Function()? personaSource;

  Future<BuddyContext> load(ContextRequest request) async {
    final rawQuestion = request.question;
    final attempt = request.attempt;
    final mode = request.mode;
    final goalId = request.goalId ?? rawQuestion?.goalId;
    final materialId = request.materialId ?? rawQuestion?.materialId;
    final pageNo = request.pageNo ?? rawQuestion?.pageNo;
    final conversationId = request.conversationId;
    final query = request.query;
    final broughtIdentities = request.broughtIdentities;
    final includeEarlier = request.includeEarlier;
    final current = runtime.policy;
    final now = current.now;

    // 复习模式且本次作答尚在草稿阶段（且未点击直接看完整讲解）：屏蔽答案、解法与历史记录。
    final spoilerShielded =
        request.reviewMode &&
        !request.revealHistoryInReview &&
        (attempt == null || !attempt.submitted);
    final question = spoilerShielded
        ? rawQuestion?.copyWith(referenceSolution: '')
        : rawQuestion;

    final goals = await tasks.activeGoals();
    final goal = goalId == null ? null : await tasks.goalById(goalId);
    final availableTags = tags == null
        ? const <KnowledgeTag>[]
        : await tags!.list();

    final withPlanContext = mode == BuddyMode.chat;
    final openItems = withPlanContext
        ? await tasks.openForActiveGoals()
        : const <PlanItem>[];

    final recentAttempts = <AttemptWithQuestion>[];
    if (question != null && includeEarlier && !spoilerShielded) {
      final past = await attempts.submittedForQuestion(question.id, limit: 5);
      for (final item in past) {
        if (item.id == attempt?.id) continue;
        recentAttempts.add(
          AttemptWithQuestion(attempt: item, question: question),
        );
      }
    }

    final recallService = MemoryRecallService(memories);
    final recalled = spoilerShielded
        ? const MemoryRecallResult.empty()
        : await recallService.recall(now: now, query: query);

    Material? material;
    MaterialPage? page;
    if (materialId != null) {
      material = await materials.byId(materialId);
      if (pageNo != null) page = await materials.page(materialId, pageNo);
    }

    final trimmedQuery = query.trim();
    var materialHits = const <MaterialHit>[];
    var related = const <RelatedRecord>[];
    var evidenceHits = const <EvidenceHit>[];
    final evidenceService = evidence;
    final answerScope = EvidenceScope.answer(
      goalId: goalId,
      materialId: materialId,
      pageNo: pageNo,
      conversationId: conversationId,
      broughtIdentities: broughtIdentities,
    );
    final excludePage = materialId != null && pageNo != null
        ? (materialId, pageNo)
        : null;

    if (evidenceService != null && trimmedQuery.isNotEmpty) {
      final bundle = await evidenceService.forAnswer(
        query: trimmedQuery,
        scope: answerScope,
        perKindLimit: 3,
        limit: maxContextEvidenceHits * 2,
        excludePage: excludePage,
        now: now,
        stem: question?.stem,
        excludeAttemptId: attempt?.id,
      );
      final materialHitsFound = <MaterialHit>[];
      final relatedFound = <(String, RelatedRecord)>[];
      final relatedSeen = <String>{};
      final otherHits = <EvidenceHit>[];
      var chosen = 0;
      for (final hit in bundle.hits) {
        if (chosen >= maxContextEvidenceHits) break;
        if (spoilerShielded && _isSpoilerHit(hit, question, conversationId)) {
          continue;
        }
        switch (hit.kind) {
          case EvidenceKind.materialPage:
            final hitMaterialId = hit.location.materialId;
            final hitPageNo = hit.location.pageNo;
            if (hitMaterialId == null || hitPageNo == null) break;
            if (hitMaterialId == materialId && hitPageNo == pageNo) break;
            materialHitsFound.add(
              MaterialHit(
                materialId: hitMaterialId,
                materialTitle: hit.materialTitle ?? hit.title,
                pageNo: hitPageNo,
                content: hit.text,
                snippetText: hit.snippet,
              ),
            );
            chosen++;
          case EvidenceKind.message:
            final hitConversationId = hit.location.conversationId;
            if (hitConversationId == null ||
                !relatedSeen.add(hitConversationId)) {
              break;
            }
            relatedFound.add((
              hitConversationId,
              RelatedRecord(
                conversationId: hitConversationId,
                title: hit.title,
                content: hit.text,
                createdAt: hit.createdAt,
                snippetText: hit.snippet,
              ),
            ));
            chosen++;
          case EvidenceKind.question || EvidenceKind.answer:
            otherHits.add(hit);
            chosen++;
          case EvidenceKind.unknown:
            break;
        }
      }
      materialHits = materialHitsFound
          .take(maxContextMaterialHits)
          .toList(growable: false);
      related = relatedFound
          .take(maxContextRelatedRecords)
          .map((entry) => entry.$2)
          .toList(growable: false);
      evidenceHits = otherHits.toList(growable: false);
    }

    if (request.reusedPageKeys.isNotEmpty) {
      final reusedHits = <MaterialHit>[];
      final seenPageKeys = {for (final hit in materialHits) hit.pageKey};
      final materialCache = <String, Material?>{};
      for (final key in request.reusedPageKeys) {
        if (reusedHits.length >= maxContextMaterialHits) break;
        if (key == excludePage || !seenPageKeys.add(key)) continue;
        final reusedPage = await materials.page(key.$1, key.$2);
        if (reusedPage == null) continue;
        final reusedMaterial = materialCache.containsKey(key.$1)
            ? materialCache[key.$1]
            : (materialCache[key.$1] = await materials.byId(key.$1));
        if (reusedMaterial == null ||
            (reusedMaterial.goalId != null &&
                reusedMaterial.goalId != goalId)) {
          continue;
        }
        reusedHits.add(
          MaterialHit(
            materialId: reusedMaterial.id,
            materialTitle: reusedMaterial.title,
            pageNo: reusedPage.pageNo,
            content: reusedPage.content,
            label: reusedPage.label,
          ),
        );
      }
      materialHits = [
        ...reusedHits,
        ...materialHits,
      ].take(maxContextMaterialHits).toList(growable: false);
    }

    return BuddyContext(
      now: now,
      persona: await personaSource?.call(),
      goal: goal,
      goals: goals,
      availableTags: availableTags,
      openItems: openItems,
      recentAttempts: recentAttempts,
      memories: recalled.all,
      question: question,
      attempt: attempt,
      hintLevel: request.hintLevel,
      reviewMode: request.reviewMode,
      revealHistoryInReview: request.revealHistoryInReview,
      mode: mode,
      material: material,
      materialPage: page,
      materialHits: materialHits,
      relatedRecords: related,
      evidence: evidenceHits,
      conversationId: conversationId ?? request.routingSessionId,
      sourceSearch: evidenceService == null
          ? null
          : (query, limit) async {
              final bundle = await evidenceService.forAnswer(
                query: query,
                scope: answerScope,
                perKindLimit: limit,
                limit: limit,
                excludePage: excludePage,
                now: now,
                stem: question?.stem,
                excludeAttemptId: attempt?.id,
              );
              if (!spoilerShielded) return bundle.hits;
              return [
                for (final hit in bundle.hits)
                  if (!_isSpoilerHit(hit, question, conversationId)) hit,
              ];
            },
      memorySearch: spoilerShielded
          ? (query, limit) async => const []
          : (query, limit) =>
                recallService.search(now: now, query: query, limit: limit),
      memoryLookup: (id) async {
        if (spoilerShielded) return null;
        final memory = await memories.byId(id);
        if (memory == null || !memory.isValidAt(now)) return null;
        return memory;
      },
      questionAttemptsLookup: (questionId, {int limit = 5}) async {
        if (spoilerShielded && questionId == question?.id) {
          return const <Attempt>[];
        }
        return attempts.submittedForQuestion(questionId, limit: limit);
      },
    );
  }

  static bool _isSpoilerHit(
    EvidenceHit hit,
    Question? question,
    String? conversationId,
  ) {
    if (hit.kind == EvidenceKind.materialPage) return false;
    if (question != null && hit.location.questionId == question.id) {
      return true;
    }
    if (conversationId != null &&
        hit.location.conversationId == conversationId) {
      return true;
    }
    return false;
  }

  /// 给首页提供最近到期的待办、今日待复习题目与今日投入时长。
  Future<NowActivity> loadActivity() async {
    final now = runtime.policy.now;
    final dayRange = runtime.policy.attributionDayRange(now);
    final weekRange = runtime.policy.naturalWeekRange(now);
    final openFuture = tasks.items(includeDone: false);
    final goalsFuture = tasks.goals();
    final dueFuture = questions == null
        ? Future<List<Question>>.value(const <Question>[])
        : questions!.due(now);
    final logsFuture = studyLogs == null
        ? Future<List<StudyLog>>.value(const <StudyLog>[])
        : studyLogs!.inRange(from: weekRange.start, to: dayRange.endExclusive);
    final (open, goals, due, logs) = await (
      openFuture,
      goalsFuture,
      dueFuture,
      logsFuture,
    ).wait;
    var todaySeconds = 0;
    var weekSeconds = 0;
    final todayLogs = <StudyLog>[];
    for (final log in logs) {
      final inToday = runtime.policy.overlapSeconds(
        startedAt: log.startedAt,
        endedAt: log.endedAt,
        durationSeconds: log.durationSeconds,
        rangeStart: dayRange.start,
        rangeEndExclusive: dayRange.endExclusive,
      );
      todaySeconds += inToday;
      if (inToday > 0) todayLogs.add(log);
      // 本周从周一零点算起；今天按归属日整段计入，因此两者在跨截止小时时
      // 口径一致，焦点记录不会被两个区间各算一次。
      weekSeconds += runtime.policy.overlapSeconds(
        startedAt: log.startedAt,
        endedAt: log.endedAt,
        durationSeconds: log.durationSeconds,
        rangeStart: weekRange.start,
        rangeEndExclusive: dayRange.endExclusive,
      );
    }
    return NowActivity(
      pending: open.firstOrNull,
      dueQuestions: due,
      todayStudySeconds: todaySeconds,
      weekStudySeconds: weekSeconds,
      todayLogs: todayLogs,
      dayStart: dayRange.start,
      upcomingItems: upcomingPlanItems(open, now),
      goalNames: {for (final goal in goals) goal.id: goal.title},
    );
  }

  /// 主动抽查筛选面板要用的目标与全局知识点标签。
  Future<ActiveReviewOptions> activeReviewOptions({String? goalId}) async {
    final goalsFuture = tasks.activeGoals();
    final tagRepository = tags;
    final tagsFuture = tagRepository == null
        ? Future<List<KnowledgeTag>>.value(const <KnowledgeTag>[])
        : tagRepository.list();
    final (goals, availableTags) = await (goalsFuture, tagsFuture).wait;
    return (goals: goals, tags: availableTags);
  }
}

/// 主动抽查筛选面板的一项读取结果：进行中的目标与可选的标签。
typedef ActiveReviewOptions = ({
  List<LearningGoal> goals,
  List<KnowledgeTag> tags,
});

/// 快到期的事项窗口：截止日在今天起三天内（含今天）或已经过期。
const int upcomingPlanWindowDays = 3;

/// 从待办事项里挑出快到期的事项，按截止时间升序。
///
/// 输入是 `tasks.items(includeDone: false)` 的结果；
/// 截止日按设备本地自然日判断：今天、明天、后天与三天后的当天都算“三天内”，
/// 更早的日期按已过期保留（不设下限），三天之后与不设截止日的不出现。
List<PlanItem> upcomingPlanItems(List<PlanItem> open, DateTime now) {
  final localNow = now.toLocal();
  final cutoff = DateTime(
    localNow.year,
    localNow.month,
    localNow.day + upcomingPlanWindowDays + 1,
  );
  final items = <PlanItem>[];
  for (final item in open) {
    if (!item.open) continue;
    final due = item.dueAt;
    if (due == null || !due.toLocal().isBefore(cutoff)) continue;
    items.add(item);
  }
  items.sort((left, right) {
    final byDue = left.dueAt!.compareTo(right.dueAt!);
    if (byDue != 0) return byDue;
    return right.id.compareTo(left.id);
  });
  return items;
}

/// 首页“快到期的事项”、今日待复习、今日时间条与今日、本周累计学习时长。
class NowActivity {
  const NowActivity({
    this.pending,
    this.dueQuestions = const [],
    this.todayStudySeconds = 0,
    this.weekStudySeconds = 0,
    this.todayLogs = const [],
    this.dayStart,
    this.upcomingItems = const [],
    this.goalNames = const {},
  });

  /// 旧版首页与桌面小组件“下一项”沿用的第一条未完成事项。
  final PlanItem? pending;
  final List<Question> dueQuestions;
  final int todayStudySeconds;
  final int weekStudySeconds;

  /// 归属今天的学习记录原文，供今日时间条按时段画出专注与补录。
  final List<StudyLog> todayLogs;

  /// 今日归属日的起点（每日截止时刻）；时间条的横轴从这里开始。
  final DateTime? dayStart;

  /// 快到期的事项，最多按需要截取前三条显示。
  final List<PlanItem> upcomingItems;

  /// 目标编号到目标名称的映射，事项行用它写出所属目标。
  final Map<String, String> goalNames;

  int get dueQuestionCount => dueQuestions.length;
  bool get isEmpty =>
      pending == null && dueQuestions.isEmpty && todayStudySeconds <= 0;
}

/// 一次上下文组装的输入；单流讨论、题目复习与批改共用这一个请求对象。
class ContextRequest {
  const ContextRequest({
    this.question,
    this.attempt,
    this.mode = BuddyMode.chat,
    this.hintLevel,
    this.reviewMode = false,
    this.revealHistoryInReview = false,
    this.goalId,
    this.materialId,
    this.pageNo,
    this.conversationId,
    this.routingSessionId,
    this.query = '',
    this.broughtIdentities = const {},
    this.reusedPageKeys = const [],
    this.includeEarlier = true,
  });

  final Question? question;
  final Attempt? attempt;
  final BuddyMode mode;
  final int? hintLevel;
  final bool reviewMode;
  final bool revealHistoryInReview;
  final String? goalId;
  final String? materialId;
  final int? pageNo;
  final String? conversationId;
  final String? routingSessionId;
  final String query;
  final Set<String> broughtIdentities;
  final List<(String, int)> reusedPageKeys;
  final bool includeEarlier;
}

/// 这次回答可以接着用的材料页：本轮检索列出或工具读取提供的页，去掉记录本身
/// 带入的当前页，最多 [maxContextMaterialHits] 页。
///
/// 这次回答中断、截断或停止之后，重试同一条问题或同一次求助时按这些位置重新
/// 读取当前保存的原文（`docs/02` 第 3.8 节）。只记位置不记原文，所以材料被
/// 更正、删除或换到别的目标之后，读取时自然跳过或取到当前版本。
List<ChatUsedPage> usedPagesOf(
  BuddyContext facts,
  Iterable<CitationSource> provided, {
  (String, int)? currentPage,
}) {
  final keys = <(String, int)>{};
  for (final hit in facts.additionalMaterialHits) {
    if (keys.length >= maxContextMaterialHits) break;
    if (hit.pageKey == currentPage) continue;
    keys.add(hit.pageKey);
  }
  for (final source in provided) {
    if (keys.length >= maxContextMaterialHits) break;
    if (source.pageKey == currentPage) continue;
    keys.add(source.pageKey);
  }
  return [
    for (final key in keys) ChatUsedPage(materialId: key.$1, pageNo: key.$2),
  ];
}

/// 一组接续页的位置，交给 [ContextRequest.reusedPageKeys]。
///
/// 没有材料标识或页码不大于零的条目在这一步丢掉，读取时不用再判断。
List<(String, int)> reusedPageKeysOf(Iterable<ChatUsedPage> pages) => [
  for (final page in pages)
    if (page.materialId.isNotEmpty && page.pageNo > 0) page.pageKey,
];
