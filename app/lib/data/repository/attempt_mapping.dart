import '../../domain/models/question.dart';
import '../../domain/rules/time_format.dart';

/// 把一行作答的字段还原成领域模型。
///
/// 作答行在五处查询里以不同形状出现：作答表整行、讨论列表带前缀的联表结果、
/// 记录列表的最近一条作答、题目行里的最近一次作答、证据检索的作答行。字段
/// 映射只保留这一份，新增或改名时五处一起生效；各查询只负责把字段名对上。
Attempt attemptFromFields({
  required String id,
  required String conversationId,
  String? questionMessageId,
  String? sessionId,
  String? redoOfAttemptId,
  String? userAnswer,
  String? solution,
  String? sourceMessageId,
  bool? isCorrect,
  bool? independent,
  String? feedback,
  String? modelResult,
  String? modelBasis,
  String? modelAt,
  String? userBasis,
  bool delayed = false,
  String? submittedAt,
  String? createdAt,
  List<HelpEntry> helps = const [],
}) => Attempt(
  id: id,
  conversationId: conversationId,
  questionMessageId: questionMessageId,
  sessionId: sessionId,
  redoOfAttemptId: redoOfAttemptId,
  userAnswer: userAnswer,
  solution: solution,
  sourceMessageId: sourceMessageId,
  isCorrect: isCorrect,
  independent: independent,
  helps: helps,
  feedback: feedback,
  modelResult: modelResult,
  modelBasis: modelBasis,
  modelAt: optionalDateTime(modelAt),
  userBasis: userBasis,
  delayed: delayed,
  submittedAt: optionalDateTime(submittedAt),
  createdAt: optionalDateTime(createdAt),
);
