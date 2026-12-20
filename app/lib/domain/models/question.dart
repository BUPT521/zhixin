/// 独立题目与作答尝试模型（01 `question`、`attempt`、ADR-0154、ADR-0155）。
library;

import '../rules/coded_enum.dart';
import '../rules/mastery_rules.dart';
import 'study.dart';
import 'zhixin_link.dart';

export '../rules/mastery_rules.dart'
    show
        MasteryTransition,
        QuestionMastery,
        manualMasteryOverride,
        nextMasteryTransition,
        skippedNextReviewAt,
        Sm2State;

/// 一轮复习的来处：每日复习与主动抽查的标题、跳过菜单和完成回执各按来处显示。
enum LearningRoundKind {
  daily('复习'),
  active('抽查');

  const LearningRoundKind(this.label);

  final String label;
}

/// 模型批改或检查的结论取值（01 `attempt.model_result`）。
enum AttemptModelResult implements CodedEnum {
  correct('correct', '正确'),
  partial('partial', '部分正确'),
  wrong('wrong', '有误'),
  uncertain('uncertain', '无法确定'),
  unknown('', '未知');

  const AttemptModelResult(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static AttemptModelResult fromValue(String? value) =>
      codedValueOr(AttemptModelResult.values, value, unknown: unknown);
}

/// 独立题目与错题实体（01 `question`）。
class Question {
  const Question({
    required this.id,
    this.goalId,
    this.materialId,
    this.pageNo,
    this.originLink,
    this.stem = '',
    this.imageHashes = const [],
    this.referenceSolution = '',
    this.mastery = QuestionMastery.unmastered,
    this.intervalDays = 0,
    this.reviewCount = 0,
    this.nextReviewAt,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
    this.tags = const [],
    this.lastAttempt,
    this.openDraft,
  });

  final String id;
  final String? goalId;
  final String? materialId;
  final int? pageNo;

  /// 来源讨论链接（`zhixin://conversation/<id>[#<message_id>]`），无外键。
  final ZhixinLink? originLink;
  final String stem;
  final List<String> imageHashes;
  final String referenceSolution;

  /// 规范化后的知识点名称数组（01 `question.tags`）。
  final List<String> tags;
  final QuestionMastery mastery;
  final int intervalDays;
  final int reviewCount;
  final DateTime? nextReviewAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  // 只读派生与联查字段：
  final Attempt? lastAttempt;
  final Attempt? openDraft;

  /// 来源讨论的会话主键（来自 [originLink]）。
  String? get conversationId => originLink?.conversationId;

  /// 来源讨论中精确到的那条消息主键（来自 [originLink]）。
  String? get originMessageId => originLink?.messageId;

  bool get hasImages => imageHashes.isNotEmpty;
  bool get deleted => deletedAt != null;
  bool get hasOpenDraft => openDraft != null;

  /// 题干摘要；纯图题在题库与复习队列中展示“图片题目”或已补充的模型提炼题干。
  String get displayStem {
    final text = stem.trim();
    if (text.isNotEmpty) return text;
    return hasImages ? '图片题目' : '未命名题目';
  }

  /// 是否应进入“今日待复习”到期队列（01 §3.1）。
  bool isDueAt(DateTime now) {
    if (deleted || mastery == QuestionMastery.mastered) return false;
    final due = nextReviewAt;
    return due != null && !due.toUtc().isAfter(now.toUtc());
  }

  Question copyWith({
    String? goalId,
    String? materialId,
    int? pageNo,
    ZhixinLink? originLink,
    String? stem,
    List<String>? imageHashes,
    String? referenceSolution,
    QuestionMastery? mastery,
    int? intervalDays,
    int? reviewCount,
    DateTime? nextReviewAt,
    bool clearNextReview = false,
    DateTime? updatedAt,
    List<String>? tags,
    Attempt? lastAttempt,
    Attempt? openDraft,
  }) => Question(
    id: id,
    goalId: goalId ?? this.goalId,
    materialId: materialId ?? this.materialId,
    pageNo: pageNo ?? this.pageNo,
    originLink: originLink ?? this.originLink,
    stem: stem ?? this.stem,
    imageHashes: imageHashes ?? this.imageHashes,
    referenceSolution: referenceSolution ?? this.referenceSolution,
    mastery: mastery ?? this.mastery,
    intervalDays: intervalDays ?? this.intervalDays,
    reviewCount: reviewCount ?? this.reviewCount,
    nextReviewAt: clearNextReview ? null : (nextReviewAt ?? this.nextReviewAt),
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt,
    tags: tags ?? this.tags,
    lastAttempt: lastAttempt ?? this.lastAttempt,
    openDraft: openDraft ?? this.openDraft,
  );
}

/// 一次围绕某道题目的作答与批改结论（01 `attempt`）。
class Attempt {
  const Attempt({
    required this.id,
    required this.questionId,
    this.sourceMessageId,
    this.answerText = '',
    this.solutionNote = '',
    this.isCorrect,
    this.usedHint = false,
    this.feedback = '',
    this.modelResult,
    this.modelBasis,
    this.submittedAt,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String questionId;
  final String? sourceMessageId;
  final String answerText;
  final String solutionNote;
  final bool? isCorrect;

  /// 本次作答是否借助过提示或讲解（01 `attempt.used_hint`）。
  final bool usedHint;
  final String feedback;
  final AttemptModelResult? modelResult;
  final String? modelBasis;
  final DateTime? submittedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  bool get submitted => submittedAt != null;
  bool get isOpen => submittedAt == null;
  bool get hintUsed => usedHint;
  bool get deleted => deletedAt != null;

  String get judgmentLabel => switch (isCorrect) {
    null => '未判分',
    true => usedHint ? '提示下做对' : '独立做对',
    false => '有误',
  };

  Attempt copyWith({
    String? answerText,
    String? solutionNote,
    bool? isCorrect,
    bool? usedHint,
    String? feedback,
    AttemptModelResult? modelResult,
    String? modelBasis,
    DateTime? submittedAt,
    DateTime? updatedAt,
  }) => Attempt(
    id: id,
    questionId: questionId,
    sourceMessageId: sourceMessageId,
    answerText: answerText ?? this.answerText,
    solutionNote: solutionNote ?? this.solutionNote,
    isCorrect: isCorrect ?? this.isCorrect,
    usedHint: usedHint ?? this.usedHint,
    feedback: feedback ?? this.feedback,
    modelResult: modelResult ?? this.modelResult,
    modelBasis: modelBasis ?? this.modelBasis,
    submittedAt: submittedAt ?? this.submittedAt,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt,
  );
}

/// 题目与最近作答组合，用于今日待复习、错题本与模型上下文。
class AttemptWithQuestion {
  const AttemptWithQuestion({required this.attempt, required this.question});

  final Attempt attempt;
  final Question question;
}

/// 两个作答查询均按提交时刻、编号倒序返回。
Sm2State reviewMemory(List<Attempt> newestFirst) => newestFirst.reversed.fold(
  const Sm2State(),
  (state, attempt) => attempt.submitted
      ? state.record(attempt.isCorrect, attempt.usedHint)
      : state,
);
