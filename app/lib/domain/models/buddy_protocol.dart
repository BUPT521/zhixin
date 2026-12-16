import '../rules/content_identity.dart' as identity;
import 'conversation.dart';
import 'evidence.dart';
import 'material.dart';
import 'memory.dart';
import 'memory_draft.dart';
import 'question.dart';
import 'study.dart';

export 'memory_draft.dart';

enum BuddyMode {
  chat('chat'),
  hint('hint'),
  explain('explain'),
  check('check'),
  grade('grade');

  const BuddyMode(this.value);

  final String value;
}

typedef SourceSearch = Future<List<EvidenceHit>> Function(
  String query,
  int limit,
);

typedef MemorySearch = Future<List<Memory>> Function(String query, int limit);

typedef MemoryLookup = Future<Memory?> Function(String id);

typedef MemoryRead = void Function(Memory memory);

typedef QuestionAttemptsLookup = Future<List<Attempt>> Function(
  String questionId, {
  int limit,
});

/// 当前启用的人格在提示词里的最小表示。
class BuddyPersona {
  const BuddyPersona({required this.name, required this.text});

  final String name;
  final String text;
}

/// 生成回答所需的最小上下文（支持单流对话、分级提示、过程检查与批改，01 §3.1/3.3）。
class BuddyContext {
  const BuddyContext({
    required this.now,
    this.persona,
    this.goal,
    this.goals = const [],
    this.availableTags = const [],
    this.openItems = const [],
    this.recentAttempts = const [],
    this.memories = const [],
    this.question,
    this.attempt,
    this.hintLevel,
    this.reviewMode = false,
    this.revealHistoryInReview = false,
    this.mode = BuddyMode.chat,
    this.material,
    this.materialPage,
    this.materialHits = const [],
    this.relatedRecords = const [],
    this.evidence = const [],
    this.sourceSearch,
    this.memorySearch,
    this.memoryLookup,
    this.onMemoryRead,
    this.questionAttemptsLookup,
    this.conversationId,
  });

  final DateTime now;
  final BuddyPersona? persona;
  final LearningGoal? goal;
  final List<LearningGoal> goals;
  final List<KnowledgeTag> availableTags;
  final List<PlanItem> openItems;
  final List<AttemptWithQuestion> recentAttempts;
  final List<Memory> memories;

  /// 提示和工具共用同一份可见列表，未展示的记忆不能通过猜测编号修改。
  Iterable<Memory> get promptMemories sync* {
    var remaining = memoryPromptBudgetChars;
    for (final memory in identity.uniqueById(memories, (memory) => memory.id)) {
      final length = memory.content.trim().runes.length;
      if (length == 0) continue;
      if (length > remaining) break;
      remaining -= length;
      yield memory;
    }
  }

  final Question? question;
  final Attempt? attempt;

  /// 请求分级提示时的目标等级（1..5）。
  final int? hintLevel;

  /// 是否处于今日待复习防剧透模式（ADR-0123 决定第 3 条）。
  final bool reviewMode;

  /// 用户是否已显式选择直接看完整讲解（解除复习屏蔽）。
  final bool revealHistoryInReview;
  final BuddyMode mode;
  final Material? material;
  final MaterialPage? materialPage;
  final List<MaterialHit> materialHits;
  final List<RelatedRecord> relatedRecords;
  final List<EvidenceHit> evidence;
  final SourceSearch? sourceSearch;
  final MemorySearch? memorySearch;
  final MemoryLookup? memoryLookup;
  final MemoryRead? onMemoryRead;
  final QuestionAttemptsLookup? questionAttemptsLookup;
  final String? conversationId;

  /// 复习尚未提交且未点选直接看完整讲解时，必须屏蔽参考解法与历史答案（ADR-0123）。
  bool get hideSpoilers =>
      reviewMode &&
      !revealHistoryInReview &&
      (attempt == null || !attempt!.submitted);

  Iterable<MaterialHit> get additionalMaterialHits sync* {
    final included = <(String, int)>{
      if (material != null) ?materialPage?.pageKey,
    };
    for (final hit in materialHits) {
      if (included.add(hit.pageKey)) yield hit;
    }
  }

  bool get hasMaterial => materialPage != null;
}

/// 由 `propose_question` 提取的独立题目提案。
class QuestionProposalDraft {
  const QuestionProposalDraft({
    required this.stem,
    this.referenceSolution = '',
    this.suggestedTags = const [],
    this.materialId,
    this.pageNo,
    this.imageHashes = const [],
  });

  final String stem;
  final String referenceSolution;
  final List<String> suggestedTags;
  final String? materialId;
  final int? pageNo;
  final List<String> imageHashes;
  String get contentId => identity.contentId('question-proposal', [
    stem.trim(),
    materialId,
    pageNo,
    imageHashes,
  ]);
}

/// 由 `grade_attempt` 给出的批改结论与掌握度建议。
class GradeAttemptDraft {
  const GradeAttemptDraft({
    required this.attemptId,
    required this.modelResult,
    this.modelBasis = '',
    this.firstErrorPoint,
    this.feedback = '',
    this.suggestedMastery,
    this.suggestedTags = const [],
  });

  final String attemptId;
  final AttemptModelResult modelResult;
  final String modelBasis;
  final String? firstErrorPoint;
  final String feedback;
  final QuestionMastery? suggestedMastery;
  final List<String> suggestedTags;
}

class NextStepDraft {
  const NextStepDraft({
    required this.title,
    this.note,
    this.estimatedMinutes,
    this.questionId,
    this.materialId,
    this.pageNo,
  });

  final String title;
  final String? note;
  final int? estimatedMinutes;
  final String? questionId;
  final String? materialId;
  final int? pageNo;

  String get contentId => identity.contentId('next-step', [
    title.trim(),
    note?.trim() ?? '',
    estimatedMinutes,
    questionId ?? '',
    materialId ?? '',
    pageNo,
  ]);
}

class CitationDraft {
  const CitationDraft({
    required this.materialId,
    required this.pageNo,
    required this.quote,
  });

  final String materialId;
  final int pageNo;
  final String quote;

  String get contentId =>
      identity.contentId('citation', [materialId, pageNo, quote.trim()]);
}

/// 模型一轮返回的结构化产物。
class BuddyReply {
  const BuddyReply({
    required this.text,
    this.memories = const [],
    this.nextSteps = const [],
    this.citations = const [],
    this.questionProposals = const [],
    this.gradeResult,
    this.providedSources = const [],
    this.stopped = false,
    this.interrupted = false,
    this.interruptedReason,
    this.truncated = false,
    this.toolsSkipped = false,
  });

  final String text;
  final bool stopped;
  final bool interrupted;
  final String? interruptedReason;
  final bool truncated;
  final bool toolsSkipped;
  final List<MemoryDraft> memories;
  final List<NextStepDraft> nextSteps;
  final List<CitationDraft> citations;
  final List<QuestionProposalDraft> questionProposals;
  final GradeAttemptDraft? gradeResult;
  final List<CitationSource> providedSources;
}
