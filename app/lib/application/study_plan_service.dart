import '../ai/ai_chat_service.dart';
import '../ai/buddy_prompt.dart';
import '../ai/llm_client.dart';
import '../ai/llm_config.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/material_repository.dart';
import '../data/repository/study_plan_repository.dart';
import '../data/repository/study_repository.dart';
import '../domain/models/material.dart';
import '../domain/models/study.dart';
import '../domain/models/study_plan.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/notices.dart';
import '../domain/rules/study_plan_steps.dart';
import 'answer_pipeline.dart';
import 'buddy_answer.dart';
import 'context_request.dart';
import 'context_service.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'user_failure.dart';
import '../../domain/rules/uuid_v7.dart';

/// 用户在生成顺序时停止：不是失败，调用方据此回到可重试的状态。
///
/// 停止之后不再按页补本地步骤，也不再为后面的批次发请求；已经发出的请求由
/// 取消令牌结束，不消耗后续额度。
class StudyPlanCancelled implements Exception {
  const StudyPlanCancelled();
}

/// 一份学习计划与它的步骤。
class StudyPlanView {
  const StudyPlanView({required this.plan, required this.steps});

  final StudyPlan plan;
  final List<PlanItem> steps;

  PlanItem? get currentStep => currentStudyStep(steps);
}

/// 系统学习页的一屏：计划、步骤及每一步最近一次结束的场次。
///
/// 场次按同一份步骤读回，订阅之后由数据层在相关表被写入时整份重读，页面
/// 不再在推进步骤与打开讨论之后自己重读（ADR-0014）。
class StudyPlanScreen {
  const StudyPlanScreen({required this.view, required this.sessions});

  final StudyPlanView view;

  /// 每一步最近一次结束的场次，用来显示完成时间、结果与困难。
  final Map<String, StudySession> sessions;
}

/// 一次学习步骤继续时打开的内容类型。
enum StudyStepResumeKind { material, discussion, question }

/// 学习步骤这次的继续位置；由步骤绑定的讨论与是否开始作答推出，不由入口决定。
class StudyStepResume {
  const StudyStepResume({
    required this.kind,
    required this.title,
    this.conversationId,
    this.materialId,
    this.pageFrom,
    this.pageTo,
  });

  final StudyStepResumeKind kind;
  final String title;
  final String? conversationId;
  final String? materialId;
  final int? pageFrom;
  final int? pageTo;
}

/// 一次学习顺序的来源，确认界面据此说明结果是模型给出还是按页补齐。
enum StudyPlanSource {
  model,
  local,
  mixed;

  String label({required bool isDocx}) {
    final unit = isDocx ? '片段' : '页';
    return switch (this) {
      model => '模型生成',
      local => '按$unit顺序',
      mixed => '部分模型、部分按$unit顺序',
    };
  }
}

/// 一次学习顺序提议：步骤、来源与本次覆盖的材料页数。
class StudyPlanProposal {
  const StudyPlanProposal({
    required this.steps,
    required this.source,
    required this.pageCount,
    this.notice,
  });

  final List<StudyStepDraft> steps;
  final StudyPlanSource source;
  final int pageCount;
  final String? notice;
}

/// 这一批模型顺序不可用：由调用方按页码补齐，不当作程序错误，也不是给用户
/// 看的失败。原先用 FormatException 兼作这条控制流，格式错误的含义被借走了。
final class _StepsUnusable implements Exception {
  const _StepsUnusable(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

/// 从事项打开学习内容时的去向。
///
/// 由 [StudyPlanService.entryFor] 判断之后交给页面，页面只负责按类型导航。
sealed class PlanItemEntry {
  const PlanItemEntry();
}

/// 打开这一题的作答。
final class PlanItemEntryQuestion extends PlanItemEntry {
  const PlanItemEntryQuestion(this.conversationId);

  final String conversationId;
}

/// 打开这条讨论。
final class PlanItemEntryDiscussion extends PlanItemEntry {
  const PlanItemEntryDiscussion(this.conversationId);

  final String conversationId;
}

/// 打开这份材料的某一页范围；来自系统学习步骤时带上计划与步骤。
final class PlanItemEntryMaterial extends PlanItemEntry {
  const PlanItemEntryMaterial({
    required this.materialId,
    this.pageFrom,
    this.pageTo,
    this.stepTitle,
    this.studyPlanId,
    this.planItemId,
  });

  final String materialId;
  final int? pageFrom;
  final int? pageTo;
  final String? stepTitle;
  final String? studyPlanId;
  final String? planItemId;
}

/// 没有可以打开的内容；[message] 就是给用户看的那一句提示。
final class PlanItemEntryNone extends PlanItemEntry {
  const PlanItemEntryNone(this.message);

  final String message;
}

/// 系统学习：按材料范围提出顺序、保存进度，并提供临时讨论入口。
///
/// 模型可用时按批提出学习步骤，并核对每个所选页码恰好被覆盖一次；某批
/// 没有通过核对或调用失败时只为这一批按页补齐，不丢弃已经生成的批次。
/// 模型不可用时整份按页顺序给出，并把来源带回确认界面。临时求助只创建
/// 一条讨论，不改变计划位置。
class StudyPlanService {
  StudyPlanService({
    required this.plans,
    required this.materials,
    required this.ai,
    required this.context,
    required this.conversations,
    required this.study,
    required this.transactions,
    required this.runtime,
  });

  final StudyPlanRepository plans;
  final MaterialRepository materials;
  final BuddyAi ai;
  final ContextService context;
  final ConversationRepository conversations;

  final StudyRepository study;
  final WriteTransactions transactions;
  final ServiceRuntime runtime;

  Future<List<StudyPlan>> list({bool openOnly = false}) =>
      plans.list(openOnly: openOnly);

  Future<StudyPlanView> view(String planId) async {
    final plan = await plans.byId(planId);
    if (plan == null) throw UserFailure('未找到这份学习计划');
    final steps = await plans.steps(planId);
    return StudyPlanView(plan: plan, steps: steps);
  }

  /// 跟随写入更新的系统学习页一屏；页面订阅之后不再自己重读。
  Stream<StudyPlanScreen> watchScreen(String planId) => runtime.watch(
    tables: ScreenTables.studyPlan,
    read: () => loadScreen(planId),
  );

  /// 读取计划、步骤和各步骤最近一次结束的场次。
  Future<StudyPlanScreen> loadScreen(String planId) async {
    final view = await this.view(planId);
    final sessions = await latestSessionsForSteps(
      view.steps.map((step) => step.id),
    );
    return StudyPlanScreen(view: view, sessions: sessions);
  }

  Stream<List<StudyPlan>> watchList() =>
      runtime.watch(tables: ScreenTables.studyPlan, read: () => list());

  /// 每个步骤最近一次结束的场次，给步骤卡显示完成时间、结果与困难。
  Future<Map<String, StudySession>> latestSessionsForSteps(
    Iterable<String> stepIds,
  ) => study.latestEndedByPlanItem(stepIds);

  /// 这一步上次停在哪里：有作答时回到原题，有讨论时回到讨论，否则打开材料。
  ///
  /// 计划页与事项详情共用这一条判断，入口只负责打开对应内容，不再
  /// 各自决定是新建讨论还是直接进入材料。步骤绑定的讨论被删除时退回材料。
  Future<StudyStepResume> resumePoint(String planId, String stepId) async {
    final view = await this.view(planId);
    final step = view.steps.where((item) => item.id == stepId).firstOrNull;
    if (step == null) throw UserFailure('未找到这一步');
    final conversationId = step.conversationId;
    if (conversationId != null) {
      final record = await conversations.byId(conversationId);
      if (record != null) {
        return StudyStepResume(
          kind: record.hasAttempts
              ? StudyStepResumeKind.question
              : StudyStepResumeKind.discussion,
          title: step.title,
          conversationId: conversationId,
          materialId: view.plan.materialId,
          pageFrom: step.pageFrom,
          pageTo: step.pageTo,
        );
      }
    }
    return StudyStepResume(
      kind: StudyStepResumeKind.material,
      title: step.title,
      materialId: view.plan.materialId,
      pageFrom: step.pageFrom,
      pageTo: step.pageTo,
    );
  }

  /// 从事项打开学习内容时的去向：页面只按返回值导航，不再自己判断。
  ///
  /// 系统学习步骤先推进到进行中，再由 [resumePoint] 推出继续位置：已经作答时
  /// 回到原题，有讨论时打开讨论，否则打开这一步的材料页码。普通事项按绑定的
  /// 讨论是否已经作答决定打开讨论还是作答；没有可打开的内容时返回一句提示，
  /// 由页面就地显示。原先这段判断写在 `ui/plan_entry.dart`，导航层因此既要
  /// 构造路由、又要推进步骤状态（批 8 的收尾）。
  Future<PlanItemEntry> entryFor(PlanItem item) async {
    if (item.isStudyStep) {
      final planId = item.studyPlanId!;
      await setStepStatus(planId, item.id, PlanItemStatus.doing);
      final resume = await resumePoint(planId, item.id);
      switch (resume.kind) {
        case StudyStepResumeKind.question:
          return PlanItemEntryQuestion(resume.conversationId!);
        case StudyStepResumeKind.discussion:
          return PlanItemEntryDiscussion(resume.conversationId!);
        case StudyStepResumeKind.material:
          final materialId = resume.materialId;
          if (materialId == null) {
            return const PlanItemEntryNone('这一步还没有关联材料，可以先在计划里补充。');
          }
          return PlanItemEntryMaterial(
            materialId: materialId,
            pageFrom: resume.pageFrom,
            pageTo: resume.pageTo,
            stepTitle: resume.title,
            studyPlanId: planId,
            planItemId: item.id,
          );
      }
    }
    final conversationId = item.conversationId;
    if (conversationId == null) {
      return const PlanItemEntryNone('这件事项还没有可以打开的内容，可以先查看事项说明。');
    }
    final record = await conversations.byId(conversationId);
    return (record?.hasAttempts ?? false)
        ? PlanItemEntryQuestion(conversationId)
        : PlanItemEntryDiscussion(conversationId);
  }

  /// 从这一步的材料页开始讨论，并把新讨论记为这一步的继续位置。
  ///
  /// 讨论与步骤绑定放在同一个事务里，之后从计划页或事项入口进入都会回到这条
  /// 讨论，而不是重新打开材料页。
  Future<String> startDiscussionAtStep({
    required String planId,
    required String stepId,
    required int pageNo,
  }) async {
    final view = await this.view(planId);
    final step = view.steps.where((item) => item.id == stepId).firstOrNull;
    if (step == null) throw UserFailure('未找到这一步');
    final materialId = view.plan.materialId;
    if (materialId == null) throw UserFailure('这一步还没有关联材料');
    return transactions.run((txn) async {
      final conversationId = await conversations.create(
        title:
            '${step.title} · ${materialPosition(pageNo, isDocx: view.plan.materialIsDocx)}',
        goalId: view.plan.goalId,
        materialId: materialId,
        pageNo: pageNo,
        transaction: txn,
      );
      await plans.bindDiscussionToStep(
        planId: planId,
        stepId: step.id,
        conversationId: conversationId,
        transaction: txn,
      );
      return conversationId;
    }, label: '开始步骤讨论');
  }

  /// 按材料范围提出学习顺序；模型失败时只为失败批次退回按页顺序。
  ///
  /// 每批模型结果都要经过 [studyStepsProblem] 的页码覆盖核对；某批失败时保留
  /// 前面已经通过核对的步骤，只给这一批按页补齐，并在 [StudyPlanProposal]
  /// 里标明整份结果的来源。
  ///
  /// [cancelToken] 与讨论、作答共用同一套取消：用户离开页面或停止时，正在等待
  /// 的批次立即结束；等待期间整库恢复或清空时，本次结果不再返回。
  Future<StudyPlanProposal> propose({
    required String materialId,
    required int pageFrom,
    required int pageTo,
    String? goalId,
    String? conversationFocus,
    LlmCancelToken? cancelToken,
  }) async {
    final requestEpoch = runtime.dataEpoch;
    final isDocx = (await materials.byId(materialId))?.isDocx ?? false;
    final inRange = await materials.pagesBetween(
      materialId,
      pageFrom: pageFrom,
      pageTo: pageTo,
    );
    if (inRange.isEmpty) {
      throw UserFailure('所选范围还没有材料页面。请先添加页码和原文。');
    }

    final read = await readModelConfig(
      ai,
      recordFailure: runtime.recordFailure,
    );
    final config = read.config;
    if (config == null || !config.isConfigured) {
      final unit = isDocx ? '片段' : '页码';
      return StudyPlanProposal(
        steps: _localSteps(inRange, focus: conversationFocus, isDocx: isDocx),
        source: StudyPlanSource.local,
        pageCount: inRange.length,
        notice: read.notices.contains(Notice.modelConfigReadFailed)
            ? '模型配置读取失败，暂按$unit顺序生成。'
            : '模型未配置，暂按$unit顺序生成。',
      );
    }

    const pagesPerRequest = 6;
    final routingSessionId = newUuidV7();
    final proposed = <StudyStepDraft>[];
    var modelBatches = 0;
    var localBatches = 0;
    for (var offset = 0; offset < inRange.length; offset += pagesPerRequest) {
      // 上一批之后用户已经停止：不再为后面的批次发请求，也不补本地步骤。
      if (cancelToken?.isCancelled ?? false) throw const StudyPlanCancelled();
      final batch = inRange.skip(offset).take(pagesPerRequest).toList();
      final batchFrom = batch.first.pageNo;
      final batchTo = batch.last.pageNo;
      try {
        final batchSteps = await _proposeBatch(
          routingSessionId: routingSessionId,
          materialId: materialId,
          goalId: goalId,
          conversationFocus: conversationFocus,
          config: config,
          batch: batch,
          previous: proposed,
          cancelToken: cancelToken,
        );
        final problem = studyStepsProblem(
          steps: batchSteps,
          pageNos: batch.map((page) => page.pageNo),
          pageFrom: batchFrom,
          pageTo: batchTo,
        );
        if (problem != null) throw _StepsUnusable(problem);
        proposed.addAll(batchSteps);
        modelBatches++;
      } on _StepsUnusable {
        // 这一批模型没有给出可用步骤：按页码顺序补上，来源记为部分模型。
        proposed.addAll(
          _localSteps(
            batch,
            isDocx: isDocx,
            focus: proposed.isEmpty ? conversationFocus : null,
          ),
        );
        localBatches++;
      }
    }
    ensureAnswerEpoch(runtime, requestEpoch);

    final source = localBatches == 0
        ? StudyPlanSource.model
        : modelBatches == 0
        ? StudyPlanSource.local
        : StudyPlanSource.mixed;
    final order = isDocx ? '片段' : '页';
    final position = isDocx ? '片段编号' : '页码';
    return StudyPlanProposal(
      steps: proposed,
      source: source,
      pageCount: inRange.length,
      notice: switch (source) {
        StudyPlanSource.model => null,
        StudyPlanSource.local => '模型顺序未能完整生成，已按$order顺序生成。',
        StudyPlanSource.mixed => '部分批次没有通过$position核对或调用失败，已按$order顺序补上。',
      },
    );
  }

  Future<List<StudyStepDraft>> _proposeBatch({
    required String routingSessionId,
    required String materialId,
    required String? goalId,
    required String? conversationFocus,
    required LlmConfig config,
    required List<MaterialPage> batch,
    required List<StudyStepDraft> previous,
    required LlmCancelToken? cancelToken,
  }) async {
    final batchFrom = batch.first.pageNo;
    final batchTo = batch.last.pageNo;
    final facts = await context.load(
      ContextRequest(
        mode: BuddyMode.plan,
        routingSessionId: routingSessionId,
        goalId: goalId,
        materialId: materialId,
        pageNo: batchFrom,
        pageFrom: batchFrom,
        pageTo: batchTo,
        conversationFocus: conversationFocus,
      ),
    );
    final isDocx = facts.material?.isDocx ?? false;
    final range = isDocx
        ? materialPosition(batchFrom, to: batchTo, isDocx: true)
        : '第 $batchFrom–$batchTo 页';
    final unit = isDocx ? '片段编号' : '页码';
    final earlier = previousStepsSummary(previous, isDocx: isDocx);
    final prompt = studyStepsPrompt(range: range, unit: unit, earlier: earlier);
    final run = await askBuddyModel(
      ai: ai,
      filesDir: () => runtime.filesDir,
      context: facts,
      history: const [],
      prompt: prompt,
      text: prompt,
      imagePaths: const [],
      config: config,
      cancelToken: cancelToken,
      recordFailure: runtime.recordFailure,
    );
    // 用户停止不算这批失败：不退回本地顺序，也不继续后面的批次。
    if (run.cancelled) throw const StudyPlanCancelled();
    final reply = run.answer;
    if (reply == null) {
      // 配置读取失败、调用失败或没有可发送内容：这一批退回本地顺序。
      throw const _StepsUnusable('模型没有给出这一批的步骤');
    }
    if (reply.studySteps.isEmpty) {
      throw const _StepsUnusable('模型没有返回学习步骤');
    }
    return reply.studySteps;
  }

  /// 保存用户确认的顺序；`conversationId` 用于从已有讨论开始系统学习。
  Future<StudyPlanView> createPlan({
    required String materialId,
    required int pageFrom,
    required int pageTo,
    required List<StudyStepDraft> steps,
    String? goalId,
    String? conversationId,
    String? title,
  }) async {
    final requestEpoch = runtime.dataEpoch;
    if (steps.isEmpty) throw UserFailure('请先生成学习步骤');
    if (pageFrom <= 0 || pageTo < pageFrom) {
      throw UserFailure('学习计划页码范围无效');
    }
    final material = await materials.byId(materialId);
    if (material == null) throw UserFailure('未找到这份材料');
    final inRange = await materials.pagesBetween(
      materialId,
      pageFrom: pageFrom,
      pageTo: pageTo,
    );
    if (inRange.isEmpty) {
      throw UserFailure('所选范围内没有材料页面');
    }
    final problem = studyStepsProblem(
      steps: steps,
      pageNos: inRange.map((page) => page.pageNo),
      pageFrom: pageFrom,
      pageTo: pageTo,
    );
    if (problem != null) throw UserFailure(problem);
    final planTitle = title?.trim().isNotEmpty == true
        ? title!.trim()
        : '${material.title} ${material.position(pageFrom, to: pageTo)}';
    final planId = await transactions.run((txn) {
      // 生成与确认之间可能发生了整库恢复或清空：旧范围不再写回新数据。
      ensureAnswerEpoch(runtime, requestEpoch);
      return plans.createWithDrafts(
        title: planTitle,
        drafts: steps,
        materialId: materialId,
        goalId: goalId ?? material.goalId,
        conversationId: conversationId,
        pageFrom: pageFrom,
        pageTo: pageTo,
        transaction: txn,
      );
    }, label: '建立学习计划');
    return view(planId);
  }

  Future<WriteResult> setStepStatus(
    String planId,
    String stepId,
    PlanItemStatus status,
  ) => transactions.run(
    (txn) async {
      await plans.setStepStatus(
        stepId,
        status,
        expectedPlanId: planId,
        transaction: txn,
      );
      return txn.result();
    },
    label: '更新学习步骤',
    uid: newUuidV7(),
    onDuplicate: (commit) => WriteResult.committed(commit.id),
  );

  Future<WriteResult> pause(String planId) => transactions.run(
    (txn) async {
      await plans.setStatus(planId, StudyPlanStatus.paused, transaction: txn);
      return txn.result();
    },
    label: '暂停学习计划',
    uid: newUuidV7(),
    onDuplicate: (commit) => WriteResult.committed(commit.id),
  );

  Future<WriteResult> resume(String planId) => transactions.run(
    (txn) async {
      await plans.setStatus(planId, StudyPlanStatus.active, transaction: txn);
      return txn.result();
    },
    label: '继续学习计划',
    uid: newUuidV7(),
    onDuplicate: (commit) => WriteResult.committed(commit.id),
  );

  /// 从当前步骤打开一次讨论；正式学习会把这一步标为进行中。
  Future<String> startAtCurrent(
    String planId, {
    bool temporary = false,
    bool newDiscussion = false,
  }) async {
    final view = await this.view(planId);
    final plan = view.plan;
    final step = view.currentStep;
    final page = step?.pageFrom ?? plan.currentPage ?? plan.pageFrom;
    final material = plan.materialId == null
        ? null
        : await materials.byId(plan.materialId!);
    final pageLabel = materialPosition(page, isDocx: plan.materialIsDocx);
    if (!temporary && step != null && step.status == PlanItemStatus.todo) {
      await transactions.run(
        (txn) => plans.setStepStatus(
          step.id,
          PlanItemStatus.doing,
          expectedPlanId: plan.id,
          transaction: txn,
        ),
        label: '开始学习步骤',
      );
    }
    if (!temporary &&
        !newDiscussion &&
        step?.conversationId != null &&
        step!.conversationId != plan.conversationId) {
      final previous = await conversations.byId(step.conversationId!);
      if (previous != null) return previous.id;
    }
    final title = temporary
        ? '临时问题 · ${material?.title ?? '材料'}$pageLabel'
        : '${step?.title ?? '系统学习'} · $pageLabel';
    if (!temporary && step != null) {
      return transactions.run((txn) async {
        final conversationId = await conversations.create(
          title: title,
          goalId: plan.goalId,
          materialId: plan.materialId,
          pageNo: page,
          transaction: txn,
        );
        await plans.bindDiscussionToStep(
          planId: plan.id,
          stepId: step.id,
          conversationId: conversationId,
          transaction: txn,
        );
        return conversationId;
      }, label: '开始系统学习');
    }
    return conversations.create(
      title: title,
      goalId: plan.goalId,
      materialId: plan.materialId,
      pageNo: page,
    );
  }

  Future<String> startTemporary(String planId) =>
      startAtCurrent(planId, temporary: true);

  List<StudyStepDraft> _localSteps(
    List<MaterialPage> pages, {
    String? focus,
    required bool isDocx,
  }) {
    const maxSteps = 6;
    final chunk = (pages.length / maxSteps).ceil();
    final steps = <StudyStepDraft>[];
    var index = 0;
    var seq = 0;
    while (index < pages.length) {
      final group = pages.skip(index).take(chunk).toList(growable: false);
      index += group.length;
      seq++;
      final from = group.first.pageNo;
      final to = group.last.pageNo;
      final label = group
          .map((page) => page.label)
          .whereType<String>()
          .where((value) => value.trim().isNotEmpty)
          .firstOrNull;
      steps.add(
        StudyStepDraft(
          title:
              label ?? '阅读${materialPosition(from, to: to, isDocx: isDocx)}材料',
          pageFrom: from,
          pageTo: to,
          note: seq == 1 && focus != null
              ? '继续“$focus”讨论'
              : '按${isDocx ? '片段' : '页码'}顺序阅读，并用一句话记录要点。',
        ),
      );
    }
    return steps;
  }
}
