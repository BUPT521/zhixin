import '../rules/content_identity.dart' as identity;
import '../rules/text.dart' show personaTextLimit, truncateCodePoints;
import 'chat_message.dart';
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

typedef MaterialPageLookup = Future<MaterialHit?> Function(
  String materialId,
  int pageNo,
);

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

  String get promptText => truncateCodePoints(text, personaTextLimit);
}

/// 本轮实际选入历史、提示与工具结果的内容。重发原请求时仍须核对这些来源。
typedef BuddyRequestSources = ({
  Iterable<Memory> memories,
  Iterable<MaterialHit> pages,
  Iterable<EvidenceHit> hits,
  Iterable<Attempt> attempts,
  List<ChatMessage> history,
  List<String> imageHashes,
});

/// 授权或来源已经变化，整轮停止。不能当成网络中断保存半截回答或重试。
final class BuddySourcesChanged implements Exception {
  const BuddySourcesChanged();
}

/// 生成回答所需的最小上下文（支持单流对话、提示、讲解与批改，01 §3.1/3.3）。
class BuddyContext {
  const BuddyContext({
    required this.now,
    this.persona,
    this.goal,
    this.goals = const [],
    this.availableTags = const [],
    this.openItems,
    this.planWindow,
    this.recentAttempts = const [],
    this.memories = const [],
    this.question,
    this._attempt,
    this.mode = BuddyMode.chat,
    this.material,
    this.materialPage,
    this.attachedMaterials = const [],
    this.materialHits = const [],
    this.relatedRecords = const [],
    this.evidence = const [],
    this.sourceSearch,
    this.sourcesCurrent,
    this.memorySearch,
    this.memoryLookup,
    this.materialPageLookup,
    this.onMemoryRead,
    this.questionAttemptsLookup,
    this.conversationId,
    this.currentTurnImageHashes = const [],
  });

  final DateTime now;
  final Future<bool> Function(BuddyRequestSources sources)? sourcesCurrent;
  final BuddyPersona? persona;
  final Tag? goal;
  final List<Tag> goals;
  final List<String> availableTags;

  /// 未完成的待办；为 null 表示这一轮没有读取，与“读取后没有待办”的
  /// 空列表区分开，提示词不会在没读的时候写成“没有”。
  final List<PlanItem>? openItems;
  final ({DateTime start, DateTime endExclusive})? planWindow;
  final List<AttemptWithQuestion> recentAttempts;
  final List<Memory> memories;

  /// 提示和工具共用同一份可见列表，未展示的记忆不能通过猜测编号修改。
  Iterable<Memory> get promptMemories sync* {
    var remaining = memoryPromptBudgetChars;
    for (final memory in identity.uniqueById(memories, (memory) => memory.id)) {
      if (!memory.isValidAt(now)) continue;
      final length = memory.content.trim().runes.length;
      if (length == 0) continue;
      if (length > remaining) break;
      remaining -= length;
      yield memory;
    }
  }

  final Question? question;
  final Attempt? _attempt;

  /// 提示词和批改工具只能引用仍在当前题目下的作答。
  Attempt? get attempt {
    final value = _attempt;
    if (value == null || value.deleted) return null;
    if (question != null && value.questionId != question!.id) return null;
    return value;
  }

  final BuddyMode mode;
  final Material? material;
  final MaterialPage? materialPage;

  /// 本轮显式附入的文件。附上一页或命中某页不会获得同等读取范围。
  final List<Material> attachedMaterials;
  final List<MaterialHit> materialHits;
  final List<RelatedRecord> relatedRecords;
  final List<EvidenceHit> evidence;
  final SourceSearch? sourceSearch;
  final MemorySearch? memorySearch;
  final MemoryLookup? memoryLookup;

  /// 按页读取本轮显式附入的文件，或补读命中页的邻页；调用方复核权限与软删。
  final MaterialPageLookup? materialPageLookup;
  final MemoryRead? onMemoryRead;
  final QuestionAttemptsLookup? questionAttemptsLookup;
  final String? conversationId;

  /// 本轮用户消息自带的图片哈希列表（按消息顶层 `image_hashes_json` 顺序）。
  /// 供 `propose_questions` 按 `image_indices` 索引归属到具体题目。
  final List<String> currentTurnImageHashes;

  /// 图片可能缺失或被去重，提案和提示词共用模型实际收到的图片顺序。
  /// 追问时随请求重发的旧图不属于本轮消息。
  List<String> visibleTurnImages(List<String>? attachedImageHashes) =>
      attachedImageHashes == null
      ? currentTurnImageHashes
      : attachedImageHashes
            .where(currentTurnImageHashes.contains)
            .toList(growable: false);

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

/// 由 `propose_questions` 提取的独立题目提案。
class QuestionProposalDraft {
  const QuestionProposalDraft({
    required this.stem,
    this.title = '',
    this.referenceSolution = '',
    this.suggestedTags = const [],
    this.materialId,
    this.pageNo,
    this.imageHashes = const [],
  });

  final String title;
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
    this.errorLine,
    this.feedback = '',
    this.suggestedMastery,
    this.suggestedTags = const [],
  });

  final String attemptId;
  final AttemptModelResult modelResult;
  final String modelBasis;
  final String? firstErrorPoint;

  /// 作答文本中首个出错的行号（从 1 开始）；模型未指定或无法定位时为空。
  final int? errorLine;
  final String feedback;
  final QuestionMastery? suggestedMastery;
  final List<String> suggestedTags;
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
  final List<CitationDraft> citations;
  final List<QuestionProposalDraft> questionProposals;
  final GradeAttemptDraft? gradeResult;
  final List<CitationSource> providedSources;
}
