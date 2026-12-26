import 'dart:async';

import '../ai/buddy_capabilities.dart';
import '../data/repository/attempt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/material_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/question_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/buddy_protocol.dart';
import '../domain/models/chat_message_payload.dart';
import '../domain/models/conversation.dart';
import '../domain/models/evidence.dart';
import '../domain/models/evidence_id.dart';
import '../domain/models/material.dart';
import '../domain/models/question.dart';
import '../domain/models/score.dart';
import '../domain/models/study.dart';
import '../domain/rules/plan_intent.dart';
import 'evidence_service.dart';
import 'memory_recall.dart';
import 'service_runtime.dart';
import 'todo_merge.dart';

/// 一次回答最多带上的其他材料页与较早讨论条数。
const int maxContextMaterialHits = 5;
const int maxContextRelatedRecords = 5;
const int maxContextEvidenceHits = 5;

/// 一次回答最多列出的未完成事项；多出来的部分仍留在界面，不占提示词预算。
const int maxContextPlanItems = 8;

/// 模型上下文里最多列出最近使用的多少个标签（清单 B5）。
const int maxContextTagNames = 20;

/// 同一道题最多带上的已提交作答；更早的记录留给 `get_attempts` 按需读取。
const int maxContextRecentAttempts = 5;

/// 组装一次回答需要的最小上下文，并统一执行记忆召回与检索计数（ADR-0155）。
class ContextService {
  ContextService({
    required this.tasks,
    required this.attempts,
    required this.memories,
    required this.conversations,
    required this.materials,
    required this.runtime,
    this.questions,
    this.evidence,
    this.personaSource,
  });

  final TaskRepository tasks;
  final AttemptRepository attempts;
  final QuestionRepository? questions;
  final MemoryRepository memories;
  final ConversationRepository conversations;
  final MaterialRepository materials;
  final ServiceRuntime runtime;
  final EvidenceService? evidence;
  final Future<BuddyPersona?> Function()? personaSource;

  Future<BuddyContext> load(ContextRequest request) async {
    final epoch = runtime.dataEpoch;
    final question = request.question;
    final attempt = request.attempt;
    final mode = request.mode;
    final discussion = mode == BuddyMode.chat;
    final goalId = request.goalId ?? question?.goalId;
    final materialId = request.materialId ?? question?.materialId;
    final pageNo = request.pageNo ?? question?.pageNo;
    final conversationId = request.conversationId;
    final query = request.query;
    final broughtIdentities = request.broughtIdentities;
    final includeEarlier = request.includeEarlier;
    final current = runtime.policy;
    final now = current.now;

    final goals = discussion ? await tasks.activeGoals() : const <Tag>[];
    final goal = goalId == null ? null : await tasks.goalById(goalId);
    final availableTags = discussion
        ? await _availableTags()
        : const <String>[];

    // 待办只服务“先做什么、什么时候做”这类问题：普通提问不读，避免每轮多
    // 一次查询，也避免整份待办占掉提示词预算。没读时 `openItems` 为 null，
    // 提示词据此不写这一段。
    final planRequested =
        BuddyCapabilities.of(mode).planContext && wantsPlanContext(query);
    final openItems = planRequested
        ? (await tasks.items(includeDone: false))
              .take(maxContextPlanItems)
              .toList(growable: false)
        : null;

    final recentAttempts = <AttemptWithQuestion>[];
    if (question != null && includeEarlier) {
      final past = await attempts.submittedForQuestion(
        question.id,
        limit: maxContextRecentAttempts,
      );
      final earlierIds = [
        for (final item in past)
          if (item.id != attempt?.id) item.id,
      ];
      // 一次取齐提示、讲解和批改记录，与本次对错分别说明。
      final helpKinds = earlierIds.isEmpty
          ? null
          : await conversations.helpKindsForAttempts(earlierIds);
      for (final item in past) {
        if (item.id == attempt?.id) continue;
        recentAttempts.add(
          AttemptWithQuestion(
            attempt: item,
            question: question,
            helpKinds: helpKinds?[item.id] ?? const [],
          ),
        );
      }
    }

    final recallService = MemoryRecallService(memories);
    final recalled = await recallService.recall(now: now, query: query);

    Material? material;
    MaterialPage? page;
    if (materialId != null) {
      material = await materials.byId(materialId);
      if (pageNo != null) page = await materials.page(materialId, pageNo);
    }

    // 文件仍保存在学习库，只有本轮主动选择的文件允许跨页检索。
    final attachments = <Material>[];
    if (discussion) {
      for (final id in request.attachedMaterialIds) {
        final file = await materials.byId(id);
        if (file != null && !file.deleted) attachments.add(file);
      }
    }

    final trimmedQuery = query.trim();
    var materialHits = const <MaterialHit>[];
    var related = const <RelatedRecord>[];
    var evidenceHits = const <EvidenceHit>[];
    final evidenceService = evidence;
    final answerScope = EvidenceScope.answer(
      goalId: goalId,
      questionId: discussion ? null : question?.id ?? attempt?.questionId,
      materialId: materialId,
      pageNo: pageNo,
      conversationId: conversationId,
      broughtIdentities: broughtIdentities,
      attachedMaterialIds: {for (final file in attachments) file.id},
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
        stem: question?.storedStem,
        excludeAttemptId: attempt?.id,
      );
      final materialHitsFound = <MaterialHit>[];
      final relatedFound = <RelatedRecord>[];
      final relatedSeen = <String>{};
      final otherHits = <EvidenceHit>[];
      var chosen = 0;
      for (final hit in bundle.hits) {
        if (chosen >= maxContextEvidenceHits) break;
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
            if (hitConversationId == null || !relatedSeen.add(hit.identity)) {
              break;
            }
            relatedFound.add(
              RelatedRecord(
                conversationId: hitConversationId,
                messageId: hit.location.messageId,
                messageRole: hit.messageRole,
                title: hit.title,
                content: hit.text,
                createdAt: hit.createdAt,
                snippetText: hit.snippet,
              ),
            );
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
          .toList(growable: false);
      evidenceHits = otherHits.toList(growable: false);
    }

    if (request.reusedPageKeys.isNotEmpty) {
      final reusedHits = <MaterialHit>[];
      final freshHits = {for (final hit in materialHits) hit.pageKey: hit};
      final seenPageKeys = <(String, int)>{};
      final materialCache = <String, Material?>{};
      for (final key in request.reusedPageKeys) {
        if (reusedHits.length >= maxContextMaterialHits) break;
        if (key == excludePage || !seenPageKeys.add(key)) continue;
        // 重试时同一页也可能被本轮检索命中，先按上轮顺序保留，避免截断时丢页。
        final fresh = freshHits.remove(key);
        if (fresh != null) {
          reusedHits.add(fresh);
          continue;
        }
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
        ...freshHits.values,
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
      mode: mode,
      material: material,
      materialPage: page,
      attachedMaterials: attachments,
      materialHits: materialHits,
      relatedRecords: related,
      evidence: evidenceHits,
      conversationId: conversationId ?? request.routingSessionId,
      currentTurnImageHashes: request.currentTurnImageHashes,
      sourceSearch: evidenceService == null
          ? null
          : (query, limit) async {
              if (runtime.dataEpoch != epoch) return const [];
              final bundle = await evidenceService.forAnswer(
                query: query,
                scope: answerScope,
                perKindLimit: limit,
                limit: limit,
                excludePage: excludePage,
                now: now,
                stem: question?.storedStem,
                excludeAttemptId: attempt?.id,
              );
              return runtime.dataEpoch == epoch ? bundle.hits : const [];
            },
      memorySearch: (query, limit) => recallService.search(
        now: runtime.policy.now,
        query: query,
        limit: limit,
      ),
      memoryLookup: (id) async {
        final memory = await memories.byId(id);
        if (memory == null || !memory.isValidAt(runtime.policy.now)) {
          return null;
        }
        return memory;
      },
      materialPageLookup: (lookupMaterialId, lookupPageNo) async {
        if (lookupPageNo < 1 || runtime.dataEpoch != epoch) return null;
        final targetMaterial = await materials.byId(lookupMaterialId);
        if (targetMaterial == null || targetMaterial.deleted) return null;
        if (lookupMaterialId != materialId &&
            !answerScope.attachedMaterialIds.contains(lookupMaterialId) &&
            targetMaterial.goalId != null &&
            targetMaterial.goalId != goalId) {
          return null;
        }
        final targetPage = await materials.page(lookupMaterialId, lookupPageNo);
        if (targetPage == null ||
            targetPage.deletedAt != null ||
            runtime.dataEpoch != epoch) {
          return null;
        }
        return MaterialHit(
          materialId: targetMaterial.id,
          materialTitle: targetMaterial.title,
          pageNo: targetPage.pageNo,
          content: targetPage.content,
          label: targetPage.label,
        );
      },
      questionAttemptsLookup: (targetQuestionId, {int limit = 5}) async {
        final id = targetQuestionId.trim();
        if (id.isEmpty || (!discussion && id != answerScope.questionId)) {
          return const [];
        }
        final allowed = await _canReadQuestionAttempts(
          id,
          currentQuestionId: question?.id ?? attempt?.questionId,
          goalId: goalId,
          conversationId: conversationId,
          broughtIdentities: broughtIdentities,
          scope: answerScope,
        );
        if (!allowed) return const [];
        return attempts.submittedForQuestion(id, limit: limit);
      },
    );
  }

  /// 校验 `get_attempts` 是否允许读取目标题目：放行当前题、本轮带入题，以及
  /// 满足 [EvidenceScopeRule]（同标签/无归属或当前讨论出处）的题目。
  Future<bool> _canReadQuestionAttempts(
    String targetQuestionId, {
    required String? currentQuestionId,
    required String? goalId,
    required String? conversationId,
    required Set<String> broughtIdentities,
    required EvidenceScope scope,
  }) async {
    if (targetQuestionId == currentQuestionId) return true;
    final evidenceService = evidence;
    if (evidenceService != null) {
      return evidenceService.repository.inScope(
        EvidenceHit(
          kind: EvidenceKind.question,
          identity: EvidenceId.question(targetQuestionId).value,
          title: '',
          snippet: '',
          matchedText: '',
          literal: false,
          score: Score.one,
          location: EvidenceLocation(questionId: targetQuestionId),
        ),
        scope,
      );
    }
    if (broughtIdentities.contains(
      EvidenceId.question(targetQuestionId).value,
    )) {
      return true;
    }
    final questionRepo = questions;
    if (questionRepo == null) return false;
    final target = await questionRepo.byId(targetQuestionId);
    if (target == null || target.deleted) return false;
    if (goalId != null) {
      return target.goalId == null || target.goalId == goalId;
    }
    return conversationId != null && target.conversationId == conversationId;
  }

  /// 最近使用的标签名称，供模型在提案与批改时沿用已有写法。
  ///
  /// 只取最近约 20 个（清单 B5），不把题库里的全部细标签送进提示词。
  Future<List<String>> _availableTags() async {
    final tags = await tasks.recentTags(limit: maxContextTagNames);
    return [
      for (final tag in tags)
        if (tag.title.trim().isNotEmpty) tag.title.trim(),
    ];
  }

  /// 给对话首屏提供未完成的待办与到期复习题目。
  ///
  /// 两类读取互不依赖，同时发出；结果不在这里合并，首屏与学习库共用
  /// [mergeTodoRows] 与 [orderedTodoItems] 的同一套判定。
  ///
  /// [dueWithin] 不为零时把这段时间之内将要到期的题也读回来，供桌面小组件自己
  /// 按时刻计数。
  Future<NowActivity> loadActivity({Duration dueWithin = Duration.zero}) async {
    final now = runtime.policy.now;
    final openFuture = tasks.items(includeDone: false);
    final dueFuture = questions == null
        ? Future<List<Question>>.value(const <Question>[])
        : questions!.due(now.add(dueWithin));
    final (open, due) = await (openFuture, dueFuture).wait;
    return NowActivity(
      todoItems: orderedTodoItems(open),
      today: runtime.policy.naturalDate(now),
      dueQuestions: orderedDueQuestions(
        due,
        today: runtime.policy.naturalDate(now),
      ),
    );
  }
}

/// 对话首屏待办区块的两类来源：未完成的人工待办与到期复习题目。
class NowActivity {
  final DateTime? today;
  const NowActivity({
    this.today,
    this.todoItems = const [],
    this.dueQuestions = const [],
  });

  /// 未完成的待办，按开始日期升序、没有开始日期的排在后面。
  final List<PlanItem> todoItems;

  /// 依据 `question.next_review_at` 到期的复习题，按到期时间升序。
  final List<Question> dueQuestions;

  /// 首屏待办区块的行：人工待办与到期题按 `question_id` 去重。
  List<TodoRow> get todoRows =>
      mergeTodoRows(items: todoItems, dueQuestions: dueQuestions, today: today);

  int get dueQuestionCount => dueQuestions.length;
  bool get isEmpty => todoItems.isEmpty && dueQuestions.isEmpty;
}

/// 一次上下文组装的输入；单流讨论、题目复习与批改共用这一个请求对象。
class ContextRequest {
  const ContextRequest({
    this.question,
    this.attempt,
    this.mode = BuddyMode.chat,
    this.goalId,
    this.materialId,
    this.pageNo,
    this.conversationId,
    this.routingSessionId,
    this.query = '',
    this.broughtIdentities = const {},
    this.attachedMaterialIds = const {},
    this.reusedPageKeys = const [],
    this.includeEarlier = true,
    this.currentTurnImageHashes = const [],
  });

  final Question? question;
  final Attempt? attempt;
  final BuddyMode mode;
  final String? goalId;
  final String? materialId;
  final int? pageNo;
  final String? conversationId;
  final String? routingSessionId;
  final String query;
  final Set<String> broughtIdentities;
  final Set<String> attachedMaterialIds;
  final List<(String, int)> reusedPageKeys;
  final bool includeEarlier;
  final List<String> currentTurnImageHashes;
}

/// 这次回答可以接着用的材料页：本轮检索列出或工具读取提供的页，去掉记录本身
/// 带入的当前页，最多 [maxContextMaterialHits] 页。
///
/// 这次回答中断、截断或停止之后，重试同一条问题或同一次求助时按这些位置重新
/// 读取当前保存的原文（`docs/02` 第 3.8 节）。只记位置不记原文，所以材料被
/// 更正、删除或换到别的标签之后，读取时自然跳过或取到当前版本。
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
