/// 题目页的值对象与纯规则：草稿、判定、掌握度建议、订正快照与错行定位。
///
/// 这些内容不依赖具体控件，复习与订正两套界面都从同一份读取；掌握度与下次复习
/// 日期只调用 `mastery_rules.dart`，不在这里另写一套规则。
library;

import '../../application/answer_outcome.dart';
import '../../domain/models/question.dart';
import '../../domain/rules/time_format.dart';

/// 草稿的三项内容：答案步骤、思路与作答图片。
class AnswerDraft {
  const AnswerDraft({
    this.answer = '',
    this.solution = '',
    this.images = const [],
  });

  factory AnswerDraft.from(Attempt? attempt) {
    if (attempt == null) return const AnswerDraft();
    return AnswerDraft(
      answer: attempt.answerText,
      solution: attempt.approach,
      images: attempt.imageHashes,
    );
  }

  /// 旧作答两栏只在读回时合并。此后每次保存只写统一文本，避免重复追加。
  factory AnswerDraft.forEditing(Attempt? attempt) => AnswerDraft(
    answer: attempt?.fullAnswerText ?? '',
    images: attempt?.imageHashes ?? const [],
  );

  final String answer;
  final String solution;

  /// 作答图片的内容哈希，按添加顺序排列（01 `attempt.image_hashes_json`）。
  final List<String> images;

  bool get hasContent =>
      answer.trim().isNotEmpty ||
      solution.trim().isNotEmpty ||
      images.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is AnswerDraft &&
      other.answer.trim() == answer.trim() &&
      other.solution.trim() == solution.trim() &&
      _sameImages(other.images, images);

  @override
  int get hashCode =>
      Object.hash(answer.trim(), solution.trim(), Object.hashAll(images));

  static bool _sameImages(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }
}

/// 草稿自动保存的状态：没有草稿时为 idle，输入后先 saving，落库后 saved。
enum DraftSaveStatus { idle, saving, saved, failed }

/// 模型结论在界面上的说法：`uncertain` 写“待核实”，其余与模型标签一致。
String verdictLabel(AttemptModelResult result) => switch (result) {
  AttemptModelResult.correct => '正确',
  AttemptModelResult.partial => '部分正确',
  AttemptModelResult.wrong => '有误',
  AttemptModelResult.uncertain => '待核实',
  AttemptModelResult.unknown => '待核实',
};

/// 作答结果与应用内的提示记录分开表达，未记录提示不代表独立完成。
String attemptSummary(Attempt attempt) {
  final result = attempt.isCorrect == null ? '未判定' : attempt.judgmentLabel;
  return attempt.usedHint ? '$result，有提示或讲解记录' : result;
}

/// 订正视图要展示的一份固定快照。
///
/// 确认提交之后开放尝试会变成已提交，订阅读到的新视图不再有草稿；订正与回执都读
/// 这份快照，页面因此不会在确认后跳回“草稿为空”。撤销时删掉本次提交再回到表单，
/// 仍用同一份快照，参考解法与历次作答不重新从收起视图里取。
class CorrectionForm {
  CorrectionForm({
    required this.attemptId,
    required this.answer,
    required this.approach,
    this.images = const [],
    this.selfRated = false,
    required this.usedHint,
    required this.masteryBefore,
    this.reviewBefore,
    required this.intervalBefore,
    required this.history,
    required this.referenceSolution,
    required this.conversationId,
  });

  /// 直接判定的作答撤销后回到题目，允许重新选择对错。
  final bool selfRated;

  final String attemptId;
  final String answer;
  final String approach;

  /// 本次作答的图片，确认时与答案、思路一起写进 `attempt.image_hashes_json`。
  final List<String> images;

  /// 应用是否为本次作答交付过有效的提示或讲解（01 `attempt.used_hint`）。
  final bool usedHint;

  /// 订正前的掌握度与间隔，用于预览本次提交后的复习建议。
  final QuestionMastery masteryBefore;
  final int intervalBefore;
  final DateTime? reviewBefore;

  /// 本次作答之前的已提交尝试，按时间从新到旧；为空表示第一次做。
  final List<Attempt> history;
  final String referenceSolution;
  final String? conversationId;

  AttemptModelResult? modelResult;
  String modelBasis = '';
  QuestionMastery? suggestedMastery;
  int? errorLine;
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

  List<String> get answerLines => answer.split(RegExp(r'\r?\n'));

  /// 首个错行下标（从 0 起）；优先使用结构化 `errorLine`，超出范围或为空时退回文本定位。
  int? get errorLineIndex {
    final line = errorLine;
    if (line != null && line >= 1 && line <= answerLines.length) {
      return line - 1;
    }
    return firstErrorLineIndex(firstErrorPoint, answerLines);
  }

  /// “错在哪”一行：模型的首个出错点优先，其次用纠错反馈补上；与说明重复时不重复。
  String? get wrongWhereText {
    final point = firstErrorPoint?.trim() ?? '';
    if (point.isNotEmpty) return point;
    final feedback = gradeFeedback.trim();
    if (feedback.isEmpty || feedback == gradeText.trim()) return null;
    return feedback;
  }

  /// 仅预览用户的选择，模型建议不参与调度。
  MasteryTransition masteryPlan({
    required bool? verdict,
    required QuestionMastery? manualOverride,
    required DateTime now,
  }) => nextMasteryTransition(
    currentMastery: masteryBefore,
    currentIntervalDays: intervalBefore,
    currentNextReviewAt: reviewBefore,
    masteryOverride: manualOverride,
    isCorrect: verdict,
    memory: reviewMemory(history),
    usedHint: usedHint,
    now: now,
  );
}

/// 下次复习按本地日历日显示。
String nextReviewText(DateTime next, DateTime now) {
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
    this.title = '',
    required this.stem,
    required this.referenceSolution,
  });

  final String title;
  final String stem;
  final String referenceSolution;
}
