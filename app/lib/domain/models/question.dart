/// 独立题目与作答尝试模型（01 `question`、`attempt`、ADR-0154、ADR-0155）。
library;

import 'dart:convert' show jsonDecode;

import '../rules/coded_enum.dart';
import '../rules/mastery_rules.dart';
import '../rules/time_format.dart';
import 'chat_message.dart';
import 'material.dart' show MaterialSourceKind;
import 'study.dart' show Tag, orderedTags;
import 'zhixin_link.dart';

export '../rules/mastery_rules.dart'
    show
        MasteryTransition,
        QuestionMastery,
        manualMasteryOverride,
        nextMasteryTransition,
        Sm2State;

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

/// 一次作答的批改结论（01 `attempt.grading_json`，清单 B8）。
///
/// 除固定的六项之外，模型以后给出的新键按 A3 原样保留在 [extra] 中，写回时
/// 一并写进 `grading_json`，不因本版没有认识的键而丢弃。
class AttemptGrading {
  const AttemptGrading({
    this.result,
    this.basis,
    this.firstErrorPoint,
    this.errorLine,
    this.suggestedMastery,
    this.model,
    this.gradedAt,
    this.suggestedTags = const [],
    this.extra = const {},
  });

  final AttemptModelResult? result;
  final String? basis;
  final String? firstErrorPoint;
  final int? errorLine;
  final QuestionMastery? suggestedMastery;
  final String? model;
  final DateTime? gradedAt;

  /// 模型建议的标签名称；由界面决定是否写入题目（清单 B21）。
  final List<String> suggestedTags;
  final Map<String, Object?> extra;

  static const Set<String> _knownKeys = {
    'result',
    'basis',
    'first_error_point',
    'error_line',
    'suggested_mastery',
    'model',
    'graded_at',
    'suggested_tags',
  };

  /// 解析 `grading_json` 或已经解析好的对象；不是对象时返回 `null`。
  static AttemptGrading? decode(Object? raw) {
    var value = raw;
    if (value is String) {
      if (value.trim().isEmpty) return null;
      try {
        value = jsonDecode(value);
      } on FormatException {
        return null;
      }
    }
    if (value is! Map) return null;
    final data = <String, Object?>{
      for (final entry in value.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
    return AttemptGrading(
      result: data['result'] is String
          ? AttemptModelResult.fromValue(data['result'] as String)
          : null,
      basis: data['basis'] is String ? data['basis'] as String : null,
      firstErrorPoint: data['first_error_point'] is String
          ? data['first_error_point'] as String
          : null,
      errorLine: switch (data['error_line']) {
        final int line when line >= 1 => line,
        _ => null,
      },
      suggestedMastery: data['suggested_mastery'] is String
          ? QuestionMastery.fromValue(data['suggested_mastery'] as String)
          : null,
      model: data['model'] is String ? data['model'] as String : null,
      gradedAt: data['graded_at'] is String
          ? DateTime.tryParse(data['graded_at'] as String)
          : null,
      suggestedTags: [
        if (data['suggested_tags'] case final List values)
          for (final value in values)
            if (value is String && value.trim().isNotEmpty) value.trim(),
      ],
      extra: {
        for (final entry in data.entries)
          if (!_knownKeys.contains(entry.key)) entry.key: entry.value,
      },
    );
  }

  /// 写回 `grading_json` 的对象；空值不写入。
  Map<String, Object?> toJson() => {
    ...extra,
    if (result != null && result != AttemptModelResult.unknown)
      'result': result!.value,
    if (basis != null) 'basis': basis,
    if (firstErrorPoint != null) 'first_error_point': firstErrorPoint,
    if (errorLine != null) 'error_line': errorLine,
    if (suggestedMastery != null) 'suggested_mastery': suggestedMastery!.value,
    if (model != null) 'model': model,
    if (gradedAt != null) 'graded_at': formatDateTime(gradedAt!),
    if (suggestedTags.isNotEmpty) 'suggested_tags': suggestedTags,
  };

  bool get isEmpty =>
      result == null &&
      basis == null &&
      firstErrorPoint == null &&
      errorLine == null &&
      suggestedMastery == null &&
      model == null &&
      gradedAt == null &&
      suggestedTags.isEmpty &&
      extra.isEmpty;
}

/// 题名和正文随同一份 Markdown 同步。只解析有专用前缀和空行的首行，
/// 普通一级标题仍属于原文。
abstract final class QuestionText {
  static const _prefix = '# 题名：';

  static String encode(String title, String stem) {
    final name = title.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    return name.isEmpty ? stem : '$_prefix$name\n\n$stem';
  }

  static ({String title, String stem}) decode(String text) {
    if (text.startsWith(_prefix)) {
      final end = text.indexOf('\n\n');
      if (end > _prefix.length && text.indexOf('\n') == end) {
        return (
          title: text.substring(_prefix.length, end),
          stem: text.substring(end + 2),
        );
      }
    }
    return (title: '', stem: text);
  }
}

/// 题目详情可打开的一处材料。版本用于移除前核对用户看到的那条关联。
/// 求助只读取 [Question] 指定的材料页，其他出处不进入提问上下文。
typedef QuestionMaterialSource = ({
  String linkId,
  String linkUpdatedAt,
  String materialId,
  String title,
  MaterialSourceKind sourceKind,
  String? pageId,
  int? pageNo,
  String label,
});

/// 失效的关联只说明状态，不展示原文，也不参与求助。
class QuestionMaterialSources {
  const QuestionMaterialSources({
    this.available = const [],
    this.hasDeleted = false,
    this.hasUnavailable = false,
  });

  final List<QuestionMaterialSource> available;
  final bool hasDeleted;
  final bool hasUnavailable;
}

/// 独立题目与错题实体（01 `question`）。
class Question {
  const Question({
    required this.id,
    this.goalId,
    this.materialId,
    this.pageNo,
    this.originLink,
    this.title = '',
    this.stem = '',
    this.imageHashes = const [],
    this.referenceSolution = '',
    this.mastery = QuestionMastery.unrated,
    this.intervalDays = 0,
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
  final String title;
  final String stem;
  String get displayTitle => title.isEmpty ? displayStem : title;
  String get storedStem => QuestionText.encode(title, stem);
  final List<String> imageHashes;
  final String referenceSolution;

  /// 题目带上的标签（01 `link.kind = tag`，清单 B5）；常用标签也在其中。
  final List<Tag> tags;
  final QuestionMastery mastery;
  final int intervalDays;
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

  /// 题目上全部标签的显示名，按关联建立时间从新到旧。
  List<String> get tagNames => [for (final tag in orderedTags(tags)) tag.title];

  /// 常用标签；取证范围与模型上下文只按这一组判断。
  List<Tag> get pinnedTags => [
    for (final tag in tags)
      if (tag.isPinned) tag,
  ];

  /// 非常用标签；筛选、展示与相似题打分使用。
  List<Tag> get looseTags => [
    for (final tag in tags)
      if (!tag.isPinned) tag,
  ];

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
    String? title,
    String? stem,
    List<String>? imageHashes,
    String? referenceSolution,
    QuestionMastery? mastery,
    int? intervalDays,
    DateTime? nextReviewAt,
    bool clearNextReview = false,
    DateTime? updatedAt,
    List<Tag>? tags,
    Attempt? lastAttempt,
    Attempt? openDraft,
  }) => Question(
    id: id,
    goalId: goalId ?? this.goalId,
    materialId: materialId ?? this.materialId,
    pageNo: pageNo ?? this.pageNo,
    originLink: originLink ?? this.originLink,
    title: title ?? this.title,
    stem: stem ?? this.stem,
    imageHashes: imageHashes ?? this.imageHashes,
    referenceSolution: referenceSolution ?? this.referenceSolution,
    mastery: mastery ?? this.mastery,
    intervalDays: intervalDays ?? this.intervalDays,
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
    this.answerText = '',
    this.imageHashes = const [],
    this.approach = '',
    this.isCorrect,
    this.usedHint = false,
    this.feedback = '',
    this.grading,
    this.submittedAt,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String questionId;
  final String answerText;

  /// 作答图片的内容哈希（01 `attempt.image_hashes_json`，清单 B6）。
  final List<String> imageHashes;

  /// 旧版单独保存的作答思路。
  final String approach;
  final bool? isCorrect;

  /// 界面与模型共用同一份作答。已合并过的文字不再重复附上旧思路。
  String get fullAnswerText {
    final answer = answerText.trim();
    final extra = approach.trim();
    if (answer.isEmpty) return extra;
    if (extra.isEmpty || answer == extra || answer.endsWith('\n$extra')) {
      return answer;
    }
    return '$answer\n$extra';
  }

  /// 本次作答是否借助过提示或讲解（01 `attempt.used_hint`）。
  final bool usedHint;
  final String feedback;

  /// 模型批改结论（01 `attempt.grading_json`）；用户改判的 [isCorrect] 与它分开。
  final AttemptGrading? grading;
  final DateTime? submittedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  AttemptModelResult? get modelResult => grading?.result;
  String? get modelBasis => grading?.basis;
  String? get firstErrorPoint => grading?.firstErrorPoint;
  int? get errorLine => grading?.errorLine;
  QuestionMastery? get suggestedMastery => grading?.suggestedMastery;

  bool get submitted => submittedAt != null;
  bool get isOpen => submittedAt == null;
  bool get hintUsed => usedHint;
  bool get deleted => deletedAt != null;

  String get judgmentLabel => switch (isCorrect) {
    null => '未判分',
    true => '答对',
    false => '有误',
  };

  Attempt copyWith({
    String? answerText,
    List<String>? imageHashes,
    String? approach,
    bool? isCorrect,
    bool? usedHint,
    String? feedback,
    AttemptGrading? grading,
    DateTime? submittedAt,
    DateTime? updatedAt,
  }) => Attempt(
    id: id,
    questionId: questionId,
    answerText: answerText ?? this.answerText,
    imageHashes: imageHashes ?? this.imageHashes,
    approach: approach ?? this.approach,
    isCorrect: isCorrect ?? this.isCorrect,
    usedHint: usedHint ?? this.usedHint,
    feedback: feedback ?? this.feedback,
    grading: grading ?? this.grading,
    submittedAt: submittedAt ?? this.submittedAt,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt,
  );
}

/// 题目与最近作答组合，用于今日待复习、错题本与模型上下文。
/// 一次已提交作答与它的题目；[helpKinds] 是这次作答收到的帮助消息档位，
/// 按时间先后排列，用于核对作答判定和应用内的求助记录。
class AttemptWithQuestion {
  const AttemptWithQuestion({
    required this.attempt,
    required this.question,
    this.helpKinds = const [],
  });

  final Attempt attempt;
  final Question question;
  final List<MessageHelpKind> helpKinds;
}

/// 两个作答查询均按提交时刻、编号倒序返回。
Sm2State reviewMemory(List<Attempt> newestFirst) => newestFirst.reversed.fold(
  const Sm2State(),
  (state, attempt) => attempt.submitted
      ? state.record(attempt.isCorrect, attempt.usedHint)
      : state,
);

/// 学习库题目页签“到期”筛选的四档；只作用于题目，不影响材料与讨论。
enum RecordsDueFilter {
  overdue('已到期'),
  today('今天'),
  threeDays('三天内'),
  unscheduled('未安排复习');

  const RecordsDueFilter(this.label);

  final String label;
}
