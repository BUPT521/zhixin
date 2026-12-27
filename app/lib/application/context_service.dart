import 'dart:async';
import 'dart:io';

import '../ai/buddy_capabilities.dart';
import '../data/repository/attempt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/material_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/question_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/buddy_protocol.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/chat_message_payload.dart';
import '../domain/models/conversation.dart';
import '../domain/models/evidence.dart';
import '../domain/models/evidence_id.dart';
import '../domain/models/material.dart';
import '../domain/models/question.dart';
import '../domain/models/score.dart';
import '../domain/models/source_excerpt.dart';
import '../domain/models/study.dart';
import '../domain/rules/attachments.dart';
import '../domain/rules/plan_intent.dart';
import 'cross_session_service.dart';
import 'evidence_service.dart';
import 'memory_recall.dart';
import 'screen_tables.dart';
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

  /// 新讨论核对来源和手动查看共用，本机原文改动或删除后不显示旧摘录。
  Stream<List<SourcePreview>> watchSelectedSources(
    SelectedSources selected,
    Set<String> documents,
  ) {
    final epoch = runtime.dataEpoch;
    return runtime.watch(
      tables: ScreenTables.memoryOrigins,
      read: () async {
        final rows = <SourcePreview>[];
        if (runtime.dataEpoch != epoch) return rows;
        for (final entry in selected.entries) {
          final hit = await evidence?.repository.currentByIdentity(entry.key);
          final anchor = entry.value;
          final current = hit == null || anchor == null
              ? hit
              : anchor.resolve(hit);
          final label = current == null
              ? '原文已变化或无法查看，请移除后重新选择'
              : <String>{
                  ?current.materialTitle,
                  if (current.title == current.conversationTitle &&
                      current.messageRole != null)
                    current.messageRole!.label
                  else
                    current.snippetField?.label ?? current.title,
                  ?current.conversationTitle,
                }.where((part) => part.trim().isNotEmpty).join(' · ');
          rows.add((
            id: entry.key,
            label: label,
            excerpt: current?.snippet,
            document: false,
          ));
        }
        for (final id in documents) {
          final file = await materials.byId(id);
          final available = file != null && !file.deleted;
          rows.add((
            id: id,
            label: available ? file.title : '材料已无法查看',
            excerpt: available ? '已附文件，回答时可从中查找相关页。' : null,
            document: true,
          ));
        }
        return runtime.dataEpoch == epoch ? rows : <SourcePreview>[];
      },
    );
  }

  Future<BuddyContext> load(ContextRequest request) async {
    final epoch = runtime.dataEpoch;
    final question = request.question;
    final attempt = request.attempt;
    final mode = request.mode;
    final discussion = mode == BuddyMode.chat;
    final goalId = request.goalId ?? question?.goalId;
    final conversationId = request.conversationId;
    // 旧讨论的题目可能后来增删了出处。追问和重试只沿用讨论自己的选择，
    // 没有材料或没有指定页码时也保留这个选择。
    final useQuestionSource = !discussion || conversationId == null;
    final materialId =
        request.materialId ?? (useQuestionSource ? question?.materialId : null);
    final pageNo =
        request.pageNo ??
        (useQuestionSource && materialId == question?.materialId
            ? question?.pageNo
            : null);
    final query = request.query;
    final selected = Map<String, SourceExcerpt?>.unmodifiable(
      request.selectedSources,
    );
    // 选中的一句原话只授权引用这段摘录。工具补搜、读邻页和查同题作答
    // 仍按用户独立指定的材料、题目、标签与讨论范围判断。
    final broughtIdentities = Set<String>.unmodifiable(
      selected.keys.where((key) => selected[key] == null),
    );
    final includeEarlier = request.includeEarlier;
    final current = runtime.policy;
    final now = current.now;

    final goals = discussion ? await tasks.activeGoals() : const <Tag>[];
    final goal = goalId == null ? null : await tasks.goalById(goalId);
    final recentTags = discussion
        ? (await tasks.recentTags(limit: maxContextTagNames))
              .where((tag) => tag.title.trim().isNotEmpty)
              .toList(growable: false)
        : const <Tag>[];

    // 待办只服务“先做什么、什么时候做”这类问题：普通提问不读，避免每轮多
    // 一次查询，也避免整份待办占掉提示词预算。没读时 `openItems` 为 null，
    // 提示词据此不写这一段。
    final plan = BuddyCapabilities.of(mode).planContext
        ? planIntent(query)
        : null;
    final openItems = plan != null
        ? (await tasks.items(status: PlanItemStatus.todo))
              .where((item) => plan.includes(item, current, now))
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
    final initialHits = <EvidenceHit>[];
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

    if (evidenceService != null &&
        (trimmedQuery.isNotEmpty || selected.isNotEmpty)) {
      final bundle = await evidenceService.forAnswer(
        query: trimmedQuery,
        scope: answerScope,
        selectedSources: selected,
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
        if (selected[hit.identity] != null) {
          // 不把摘录登记为可通读的材料页，也不记入重答和下次求助的已读页。
          otherHits.add(hit);
          chosen++;
          continue;
        }
        switch (hit.kind) {
          case EvidenceKind.materialPage:
            final hitMaterialId = hit.location.materialId;
            final hitPageNo = hit.location.pageNo;
            if (hitMaterialId == null || hitPageNo == null) break;
            if (hitMaterialId == materialId && hitPageNo == pageNo) break;
            initialHits.add(hit);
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
            initialHits.add(hit);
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
            initialHits.add(hit);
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

    final visiblePages = {for (final hit in materialHits) hit.pageKey};
    initialHits.removeWhere(
      (hit) =>
          hit.kind == EvidenceKind.materialPage &&
          !visiblePages.contains((
            hit.location.materialId,
            hit.location.pageNo,
          )),
    );
    final persona = await personaSource?.call();
    return BuddyContext(
      now: now,
      persona: persona,
      goal: goal,
      goals: goals,
      availableTags: [for (final tag in recentTags) tag.title.trim()],
      openItems: openItems,
      planWindow: plan?.window(current, now),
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
      sourcesCurrent: (sources) async {
        if (runtime.dataEpoch != epoch) return false;
        if (persona != null) {
          final active = await personaSource?.call();
          if (active?.name != persona.name ||
              active?.promptText != persona.promptText) {
            return false;
          }
        }
        if (!await tasks.tagsCurrentForAnswer(
          goal: goal,
          goals: goals,
          recent: recentTags,
        )) {
          return false;
        }
        if (plan != null && openItems != null && openItems.isNotEmpty) {
          final policy = runtime.policy;
          final at = policy.now;
          if (!await tasks.currentForAnswer(
            openItems,
            includes: (item) => plan.includes(item, policy, at),
          )) {
            return false;
          }
        }
        return _sourcesCurrent(
          epoch: epoch,
          request: request,
          scope: answerScope,
          files: attachments,
          recent: recentAttempts,
          initialHits: initialHits,
          selected: selected,
          excerpts: evidenceHits
              .where((hit) => selected[hit.identity] != null)
              .toList(),
          sources: sources,
        );
      },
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
      memorySearch: (query, limit) async {
        if (runtime.dataEpoch != epoch) return const [];
        final matches = await recallService.search(
          now: runtime.policy.now,
          query: query,
          limit: limit,
        );
        if (runtime.dataEpoch != epoch) return const [];
        final current = runtime.policy.now;
        return matches.where((memory) => memory.isValidAt(current)).toList();
      },
      memoryLookup: (id) async {
        if (runtime.dataEpoch != epoch) return null;
        final memory = await memories.byId(id);
        if (runtime.dataEpoch != epoch ||
            memory == null ||
            !memory.isValidAt(runtime.policy.now)) {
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
        if (runtime.dataEpoch != epoch) return const [];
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
        if (!allowed || runtime.dataEpoch != epoch) return const [];
        final rows = await attempts.submittedForQuestion(id, limit: limit);
        return runtime.dataEpoch == epoch ? rows : const [];
      },
    );
  }

  /// 请求会重复携带历史、图片和已读工具结果。只按选中的标识读回相应记录，
  /// 其他题目、未引用的记忆和材料的改动不影响这次回答。
  Future<bool> _sourcesCurrent({
    required int epoch,
    required ContextRequest request,
    required EvidenceScope scope,
    required List<Material> files,
    required List<AttemptWithQuestion> recent,
    required List<EvidenceHit> initialHits,
    required SelectedSources selected,
    required List<EvidenceHit> excerpts,
    required BuddyRequestSources sources,
  }) async {
    if (runtime.dataEpoch != epoch) return false;
    final user = request.userMessage;
    if (!await conversations.messagesCurrentForAnswer(
          [...sources.history, ?user],
          userMessageId: user?.id,
          goalId: request.goalId,
          materialId: request.materialId,
          linkedPageNo: request.linkedPageNo,
        ) ||
        !await materials.currentForAnswer(files, sources.pages)) {
      return false;
    }

    if (excerpts.isNotEmpty) {
      // 核对原文时才按用户选中的记录编号读取。把这些编号交给补搜会扩大范围。
      final checked = await evidence!.repository.verify(
        excerpts,
        scope: EvidenceScope.answer(
          broughtIdentities: {for (final hit in excerpts) hit.identity},
        ),
        limit: excerpts.length,
      );
      if (checked.hits.length != excerpts.length ||
          checked.hits.any(
            (fresh) => selected[fresh.identity]?.matches(fresh) != true,
          )) {
        return false;
      }
    }
    final hits = [...initialHits, ...sources.hits];
    final versioned = hits.where((hit) => hit.sourceVersion != null).toList();
    if (versioned.isNotEmpty) {
      final checked = await evidence!.repository.verify(
        versioned,
        scope: scope,
        limit: versioned.length,
      );
      if (checked.rejected != 0) return false;
    }
    final summaries = hits.where((hit) => hit.sourceVersion == null);
    final question = request.question;
    final current = question == null
        ? null
        : await questions?.byId(question.id);
    final currentTags = {
      for (final tag in current?.tags ?? const <Tag>[]) tag.id: tag.title,
    };
    if (question != null &&
        (current == null ||
            question.tags.any((tag) => currentTags[tag.id] != tag.title) ||
            current.displayStem != question.displayStem ||
            current.referenceSolution != question.referenceSolution ||
            current.mastery != question.mastery ||
            current.goalId != question.goalId ||
            current.materialId != question.materialId ||
            current.pageNo != question.pageNo)) {
      return false;
    }
    final expected = {
      for (final record in recent) record.attempt.id: record.attempt,
      for (final item in sources.attempts) item.id: item,
      if (request.attempt case final item? when item.questionId == question?.id)
        item.id: item,
    };
    final rows = await attempts.currentForAnswer({
      ...expected.keys,
      for (final hit in summaries) ?hit.location.attemptId,
    });
    for (final item in expected.values) {
      final row = rows[item.id];
      if (row == null ||
          row.questionId != item.questionId ||
          row.fullAnswerText != item.fullAnswerText ||
          row.submittedAt != item.submittedAt ||
          row.isCorrect != item.isCorrect ||
          row.usedHint != item.usedHint ||
          row.feedback != item.feedback ||
          row.modelResult != item.modelResult ||
          row.modelBasis != item.modelBasis) {
        return false;
      }
    }
    for (final hit in summaries) {
      final row = rows[hit.location.attemptId];
      if (row == null ||
          row.questionId != hit.location.questionId ||
          !row.submitted ||
          CrossSessionService.snippet(row) != hit.text) {
        return false;
      }
    }
    for (final id in {
      for (final item in sources.attempts) item.questionId,
      for (final hit in summaries) ?hit.location.questionId,
    }) {
      if (!await _canReadQuestionAttempts(
        id,
        currentQuestionId: question?.id,
        goalId: scope.goalId,
        conversationId: scope.conversationId,
        broughtIdentities: scope.broughtIdentities,
        scope: scope,
      )) {
        return false;
      }
    }
    if (!await _imagesCurrent(
      request,
      sources.imageHashes,
      current,
      rows[request.attempt?.id],
    )) {
      return false;
    }
    if (!await memories.currentForAnswer(sources.memories)) return false;
    final now = runtime.policy.now;
    return runtime.dataEpoch == epoch &&
        sources.memories.every((memory) => memory.isValidAt(now));
  }

  Future<bool> _imagesCurrent(
    ContextRequest request,
    List<String> hashes,
    Question? question,
    Attempt? attempt,
  ) async {
    if (hashes.isEmpty) return true;
    final user = request.userMessage;
    final sourceId = request.followupImageSourceId;
    final List<String> allowed;
    if (user == null) {
      // 同一张图片可能同时是题图和作答图，两处的来源分别核对。
      for (final hash in hashes) {
        if (request.question?.imageHashes.contains(hash) !=
                question?.imageHashes.contains(hash) ||
            request.attempt?.imageHashes.contains(hash) !=
                attempt?.imageHashes.contains(hash)) {
          return false;
        }
      }
      allowed = [...?question?.imageHashes, ...?attempt?.imageHashes];
    } else if (sourceId != null) {
      allowed = await conversations.followupImageHashes(
        conversationId: user.conversationId,
        currentId: user.id,
        sourceId: sourceId,
      );
    } else {
      final message = await conversations.messageById(user.id);
      if (message == null ||
          !message.isUser ||
          message.conversationId != user.conversationId) {
        return false;
      }
      allowed = message.imageHashes;
    }
    for (final hash in hashes) {
      if (!allowed.contains(hash) ||
          !await File(resolveAttachment(runtime.filesDir, hash)).exists()) {
        return false;
      }
    }
    return true;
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
    this.userMessage,
    this.followupImageSourceId,
    this.question,
    this.attempt,
    this.mode = BuddyMode.chat,
    this.goalId,
    this.materialId,
    this.pageNo,
    this.linkedPageNo,
    this.conversationId,
    this.routingSessionId,
    this.query = '',
    this.selectedSources = const {},
    this.attachedMaterialIds = const {},
    this.reusedPageKeys = const [],
    this.includeEarlier = true,
    this.currentTurnImageHashes = const [],
  });

  final ChatMessage? userMessage;
  final String? followupImageSourceId;
  final Question? question;
  final Attempt? attempt;
  final BuddyMode mode;
  final String? goalId;
  final String? materialId;
  final int? pageNo;

  /// 讨论保存的关联页。平板上当前对照的页可以与它不同。
  final int? linkedPageNo;
  final String? conversationId;
  final String? routingSessionId;
  final String query;
  final SelectedSources selectedSources;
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
