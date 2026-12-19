/// 题目页的值对象与纯规则：草稿、自评、掌握度建议、订正快照与错行定位。
///
/// 这些内容不依赖具体控件，复习与订正两套界面都从同一份读取；掌握度与下次复习
/// 日期只调用 `mastery_rules.dart`，不在这里另写一套规则。
library;

import '../../application/answer_outcome.dart';
import '../../domain/models/question.dart';
import '../../domain/rules/time_format.dart';

/// 草稿的五项内容：四段文字与旧版自评。
///
/// 界面现在只直接编辑答案与思路；困难（feedback）、核对依据（checkable）与自评
/// 仍从旧草稿读回并随提交写回，避免历史数据在精简界面时丢失。比较只看四段文字，
/// 旧自评不参与“是否有未保存改动”的判断。
class AnswerDraft {
  const AnswerDraft({
    this.answer = '',
    this.solution = '',
    this.feedback = '',
    this.checkable = '',
    this.correct,
  });

  factory AnswerDraft.from(Attempt? attempt) {
    if (attempt == null) return const AnswerDraft();
    return AnswerDraft(
      answer: attempt.draftText,
      solution: attempt.solutionNote,
      feedback: attempt.feedback,
      checkable: attempt.userBasis ?? '',
      correct: attempt.isCorrect,
    );
  }

  final String answer;
  final String solution;
  final String feedback;
  final String checkable;
  final bool? correct;

  bool get hasContent =>
      answer.trim().isNotEmpty ||
      solution.trim().isNotEmpty ||
      feedback.trim().isNotEmpty ||
      checkable.trim().isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is AnswerDraft &&
      other.answer.trim() == answer.trim() &&
      other.solution.trim() == solution.trim() &&
      other.feedback.trim() == feedback.trim() &&
      other.checkable.trim() == checkable.trim();

  @override
  int get hashCode => Object.hash(
    answer.trim(),
    solution.trim(),
    feedback.trim(),
    checkable.trim(),
  );
}

/// 草稿自动保存的状态：没有草稿时为 idle，输入后先 saving，落库后 saved。
enum DraftSaveStatus { idle, saving, saved, failed }

/// 订正视图里“这次算”的三选一；还没选（没有模型批改）用空值表示。
enum SelfEvaluation {
  correct('做对了'),
  wrong('做错了'),
  undecided('暂不判断');

  const SelfEvaluation(this.label);

  final String label;

  /// 写入 `attempt.is_correct` 的取值；“暂不判断”为 null，结算保持原档与原间隔。
  bool? get isCorrect => switch (this) {
    SelfEvaluation.correct => true,
    SelfEvaluation.wrong => false,
    SelfEvaluation.undecided => null,
  };
}

/// 按批改结论预选自评：correct 做对了、wrong 做错了、partial/uncertain 暂不判断。
/// 没有批改结论时返回空，界面上三项都不预选。
SelfEvaluation? initialSelfEvaluation(AttemptModelResult? result) =>
    switch (result) {
      AttemptModelResult.correct => SelfEvaluation.correct,
      AttemptModelResult.wrong => SelfEvaluation.wrong,
      AttemptModelResult.partial ||
      AttemptModelResult.uncertain => SelfEvaluation.undecided,
      AttemptModelResult.unknown => null,
      null => null,
    };

/// 模型结论在界面上的说法：`uncertain` 写“待核实”，其余与模型标签一致。
String verdictLabel(AttemptModelResult result) => switch (result) {
  AttemptModelResult.correct => '正确',
  AttemptModelResult.partial => '部分正确',
  AttemptModelResult.wrong => '有误',
  AttemptModelResult.uncertain => '待核实',
  AttemptModelResult.unknown => '待核实',
};

/// 模型判 partial/uncertain 时没有替用户选对错，订正视图要说明这一点。
bool needsUndecidedReason(AttemptModelResult? result) =>
    result == AttemptModelResult.partial ||
    result == AttemptModelResult.uncertain;

/// 掌握度文案：`unknown` 在界面上按未掌握显示。
String masteryLabel(QuestionMastery mastery) =>
    mastery == QuestionMastery.unknown
    ? QuestionMastery.unmastered.label
    : mastery.label;

/// 一次作答的一句话摘要：提示层级与自评结果。
String attemptSummary(Attempt attempt) {
  final String verdict;
  if (attempt.isCorrect == false) {
    verdict = '自评做错';
  } else if (attempt.isCorrect == null) {
    verdict = '暂不判断';
  } else if (attempt.maxHintLevel > 0) {
    verdict = '自评做对';
  } else {
    verdict = '独立做对';
  }
  if (attempt.maxHintLevel > 0) {
    return '用到提示 L${attempt.maxHintLevel}，$verdict';
  }
  return verdict;
}

/// 订正视图要展示的一份固定快照。
///
/// 确认提交之后开放尝试会变成已提交，订阅读到的新视图不再有草稿；订正与回执都读
/// 这份快照，页面因此不会在确认后跳回“草稿为空”。撤销时删掉本次提交再回到表单，
/// 仍用同一份快照，参考解法与历次作答不重新从防剧透视图里取。
class CorrectionForm {
  CorrectionForm({
    required this.attemptId,
    required this.answer,
    required this.solutionNote,
    required this.feedback,
    required this.userBasis,
    required this.maxHintLevel,
    required this.masteryBefore,
    required this.intervalBefore,
    required this.reviewCountBefore,
    required this.history,
    required this.referenceSolution,
    required this.conversationId,
    this.modelIsCorrect,
  });

  final String attemptId;
  final String answer;
  final String solutionNote;
  final String feedback;
  final String? userBasis;
  final int maxHintLevel;

  /// 订正前的掌握度与调度，历史行的“当时掌握度”和本轮建议都用这一份。
  final QuestionMastery masteryBefore;
  final int intervalBefore;
  final int reviewCountBefore;

  /// 本次作答之前的已提交尝试，按时间从新到旧；为空表示第一次做。
  final List<Attempt> history;
  final String referenceSolution;
  final String? conversationId;

  /// 模型批改写入 `is_correct` 的判定快照；只作记录，不参与自评结算。
  bool? modelIsCorrect;

  AttemptModelResult? modelResult;
  String modelBasis = '';
  String? firstErrorPoint;
  String gradeText = '';
  String gradeFeedback = '';
  String? gradeNotice;
  SavedAnswerStatus? gradeStatus;

  /// 是否已经发起过模型批改；没发过（没有模型）与发过但失败要分开显示。
  bool gradeAttempted = false;

  /// 是否拿到了可展示的模型结论。
  bool graded = false;
  bool grading = false;

  /// 历次作答每一行的“当时掌握度”。
  ///
  /// 按现行规则从首次作答依次推导每次作答后的掌握度；推导结果与订正前的掌握度、
  /// 间隔和复习次数完全一致时才逐行展示，对不上（手动改档、旧数据或规则变化）
  /// 时统一退回 [masteryBefore]。
  late final List<QuestionMastery> historyMasteries = deriveHistoryMasteries(
    history: history,
    masteryBefore: masteryBefore,
    intervalBefore: intervalBefore,
    reviewCountBefore: reviewCountBefore,
  );

  List<String> get answerLines => answer.split(RegExp(r'\r?\n'));

  /// 首个错行下标（从 0 起）；批改没有指出可对应的行时为空。
  int? get errorLineIndex => firstErrorLineIndex(firstErrorPoint, answerLines);

  /// “错在哪”一行：模型的首个出错点优先，其次用纠错反馈补上；与说明重复时不重复。
  String? get wrongWhereText {
    final point = firstErrorPoint?.trim() ?? '';
    if (point.isNotEmpty) return point;
    final feedback = gradeFeedback.trim();
    if (feedback.isEmpty || feedback == gradeText.trim()) return null;
    return feedback;
  }

  /// 按当前自评与手动改档算建议掌握度与下次复习日期。
  ///
  /// 自评是唯一结算依据：选“做对了/做错了”按选中项，选“暂不判断”或没有预选时
  /// 按未判定处理，与 `LearningService.submit` 的口径一致；手动改档直接走
  /// `manualMasteryOverride`。模型判分只作展示，不替用户决定这次算不算。
  MasteryPlan masteryPlan({
    required SelfEvaluation? selection,
    required QuestionMastery? manualOverride,
    required DateTime now,
  }) {
    if (manualOverride != null && manualOverride != QuestionMastery.unknown) {
      return MasteryPlan(
        manual: true,
        transition: manualMasteryOverride(
          targetMastery: manualOverride,
          currentIntervalDays: intervalBefore,
          currentReviewCount: reviewCountBefore,
          now: now,
        ),
      );
    }
    final effective = selection?.isCorrect;
    return MasteryPlan(
      manual: false,
      transition: nextMasteryTransition(
        currentMastery: masteryBefore,
        currentIntervalDays: intervalBefore,
        currentReviewCount: reviewCountBefore,
        isCorrect: effective,
        memory: reviewMemory(history),
        maxHintLevel: maxHintLevel,
        now: now,
      ),
    );
  }
}

/// 一次建议的结果，以及它是否来自手动改档。
class MasteryPlan {
  const MasteryPlan({required this.transition, required this.manual});

  final MasteryTransition transition;
  final bool manual;

  QuestionMastery get mastery => transition.mastery;
  DateTime? get nextReviewAt => transition.nextReviewAt;
}

/// 从首次作答按现行掌握度规则重放到本轮之前，得到每次作答之后的掌握度。
///
/// [history] 按时间从新到旧传入，结果按同一顺序返回。重放后的掌握度、间隔与
/// 复习次数与订正前的题目状态完全一致，说明历史里没有被手动改档跳过或漏掉的
/// 推进，可以按每次作答后的掌握度逐行展示；对不上（手动改档、旧数据或规则
/// 变化）时统一退回 [masteryBefore]，不用推导值冒充历史快照。
List<QuestionMastery> deriveHistoryMasteries({
  required List<Attempt> history,
  required QuestionMastery masteryBefore,
  required int intervalBefore,
  required int reviewCountBefore,
}) {
  if (history.isEmpty) return const [];
  final ordered = [...history]
    ..sort((left, right) {
      final leftAt =
          left.submittedAt ??
          left.createdAt ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final rightAt =
          right.submittedAt ??
          right.createdAt ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final order = leftAt.compareTo(rightAt);
      return order == 0 ? left.id.compareTo(right.id) : order;
    });
  final byAttempt = <String, QuestionMastery>{};
  var mastery = QuestionMastery.unmastered;
  var intervalDays = 0;
  var reviewCount = 0;
  var memory = const Sm2State();
  for (final attempt in ordered) {
    final transition = nextMasteryTransition(
      currentMastery: mastery,
      memory: memory,
      currentIntervalDays: intervalDays,
      currentReviewCount: reviewCount,
      isCorrect: attempt.isCorrect,
      maxHintLevel: attempt.maxHintLevel,
      now:
          attempt.submittedAt ??
          attempt.createdAt ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
    memory = memory.record(attempt.isCorrect, attempt.maxHintLevel);
    mastery = transition.mastery;
    intervalDays = transition.intervalDays;
    reviewCount = transition.reviewCount;
    byAttempt[attempt.id] = mastery;
  }
  if (mastery != masteryBefore ||
      intervalDays != intervalBefore ||
      reviewCount != reviewCountBefore) {
    return [for (final _ in history) masteryBefore];
  }
  return [
    for (final attempt in history) byAttempt[attempt.id] ?? masteryBefore,
  ];
}

/// 下次复习的说法：有日期时写“12月20日（3 天后）”，已掌握写退出每日复习。
String nextReviewText(DateTime? next, DateTime now) {
  if (next == null) return '不再自动复习（可在学习库里抽查）';
  final localNext = next.toLocal();
  final localNow = now.toLocal();
  final days = DateTime.utc(localNext.year, localNext.month, localNext.day)
      .difference(DateTime.utc(localNow.year, localNow.month, localNow.day))
      .inDays;
  if (days <= 0) return '${monthDay(next)}（今天）';
  return '${monthDay(next)}（$days 天后）';
}

/// 从批改的首个出错点里找出对应草稿的行号（0 起）。
///
/// 模型给的是自由文本，可能写“第 3 行”“第三步移项”“第二行符号反了”。先按行/步
/// 的中文或阿拉伯数字取行号；取不到数字时再拿原文和各行做包含匹配，匹配不到就
/// 不标错行，不猜。
int? firstErrorLineIndex(String? firstErrorPoint, List<String> lines) {
  final point = firstErrorPoint?.trim() ?? '';
  if (point.isEmpty || lines.isEmpty) return null;
  final match = RegExp(r'第\s*([0-9]+|[零一二两三四五六七八九十百]+)\s*[行步处]')
      .firstMatch(point);
  if (match != null) {
    final raw = match.group(1)!;
    final number = int.tryParse(raw) ?? _chineseNumber(raw);
    if (number != null && number >= 1 && number <= lines.length) {
      return number - 1;
    }
  }
  final normalized = point.replaceAll(RegExp(r'\s+'), '');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].replaceAll(RegExp(r'\s+'), '');
    if (line.length >= 4 && normalized.contains(line)) return i;
  }
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].replaceAll(RegExp(r'\s+'), '');
    if (normalized.length >= 4 && line.contains(normalized)) return i;
  }
  return null;
}

int? _chineseNumber(String raw) {
  const digits = <String, int>{
    '零': 0,
    '一': 1,
    '二': 2,
    '两': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  var total = 0;
  var current = 0;
  for (final rune in raw.runes) {
    final char = String.fromCharCode(rune);
    if (char == '百') {
      total += (current == 0 ? 1 : current) * 100;
      current = 0;
    } else if (char == '十') {
      total += (current == 0 ? 1 : current) * 10;
      current = 0;
    } else if (digits.containsKey(char)) {
      current = digits[char]!;
    } else {
      return null;
    }
  }
  return total + current;
}

/// “编辑题目”对话框的保存结果。
class QuestionEditResult {
  const QuestionEditResult({
    required this.stem,
    required this.referenceSolution,
    required this.tagNames,
  });

  final String stem;
  final String referenceSolution;
  final List<String> tagNames;
}

/// 画在草稿上的数学符号栏；顺序固定，点按插入到光标处。
const List<String> quizMathSymbols = [
  '∫',
  '√',
  '²',
  'ⁿ',
  'π',
  '∞',
  '≤',
  '≥',
  '≠',
  '→',
  '±',
  '×',
  '∑',
];
