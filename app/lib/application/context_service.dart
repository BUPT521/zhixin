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
import '../domain/models/conversation.dart';
import '../domain/models/evidence.dart';
import '../domain/models/material.dart';
import '../domain/models/question.dart';
import '../domain/models/study.dart';
import 'context_request.dart';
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
        : await tags!.list(goalId: goalId);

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
        : await recallService.recall(
            now: now,
            goalId: goalId,
            materialId: materialId,
            query: query,
          );
    for (final memory in recalled.all) {
      _recordMemoryRecall(memory.id);
    }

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
          : (query, limit) => recallService.search(
              now: now,
              goalId: goalId,
              materialId: materialId,
              query: query,
              limit: limit,
            ),
      memoryLookup: (id) async {
        if (spoilerShielded) return null;
        final memory = await memories.byId(id);
        if (memory == null || !memory.isValidAt(now)) return null;
        if (!memory.appliesTo(goalId: goalId, materialId: materialId)) {
          return null;
        }
        return memory;
      },
      onMemoryRead: (memory) => _recordMemorySearch(memory.id),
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

  void _recordMemoryRecall(String memoryId) {
    unawaited(memories.recordRecall(memoryId).catchError((Object _) {}));
  }

  void _recordMemorySearch(String memoryId) {
    unawaited(memories.recordSearch(memoryId).catchError((Object _) {}));
  }

  /// 给首页提供最近到期的待办、今日待复习题目与今日投入时长。
  Future<NowActivity> loadActivity() async {
    final now = runtime.policy.now;
    final dayRange = runtime.policy.attributionDayRange(now);
    final weekRange = runtime.policy.naturalWeekRange(now);
    final pendingFuture = tasks.nextDue();
    final dueFuture = questions == null
        ? Future<List<Question>>.value(const <Question>[])
        : questions!.due(now);
    final logsFuture = studyLogs == null
        ? Future<List<StudyLog>>.value(const <StudyLog>[])
        : studyLogs!.inRange(from: weekRange.start, to: dayRange.endExclusive);
    final (pending, due, logs) = await (
      pendingFuture,
      dueFuture,
      logsFuture,
    ).wait;
    var todaySeconds = 0;
    var weekSeconds = 0;
    for (final log in logs) {
      todaySeconds += runtime.policy.overlapSeconds(
        startedAt: log.startedAt,
        endedAt: log.endedAt,
        durationSeconds: log.durationSeconds,
        rangeStart: dayRange.start,
        rangeEndExclusive: dayRange.endExclusive,
      );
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
      pending: pending,
      dueQuestions: due,
      todayStudySeconds: todaySeconds,
      weekStudySeconds: weekSeconds,
    );
  }
}

/// 首页“接下来”的待办、今日待复习与今日、本周累计学习时长。
class NowActivity {
  const NowActivity({
    this.pending,
    this.dueQuestions = const [],
    this.todayStudySeconds = 0,
    this.weekStudySeconds = 0,
  });

  final PlanItem? pending;
  final List<Question> dueQuestions;
  final int todayStudySeconds;
  final int weekStudySeconds;

  int get dueQuestionCount => dueQuestions.length;
  bool get isEmpty =>
      pending == null && dueQuestions.isEmpty && todayStudySeconds <= 0;
}
