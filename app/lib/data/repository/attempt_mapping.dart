import '../../domain/models/question.dart';
import '../../domain/rules/time_format.dart';

/// 把一行作答的字段还原成领域模型（Schema 37、`attempt` 表）。
Attempt attemptFromFields({
  required String id,
  required String questionId,
  String? sourceMessageId,
  String answerText = '',
  String draftText = '',
  String solutionNote = '',
  bool? isCorrect,
  int maxHintLevel = 0,
  String feedback = '',
  String? modelResult,
  String? modelBasis,
  String? userBasis,
  String? redoOfAttemptId,
  String? submittedAt,
  String? createdAt,
  String? updatedAt,
  String? deletedAt,
}) => Attempt(
  id: id,
  questionId: questionId,
  sourceMessageId: sourceMessageId,
  answerText: answerText,
  draftText: draftText,
  solutionNote: solutionNote,
  isCorrect: isCorrect,
  maxHintLevel: maxHintLevel,
  feedback: feedback,
  modelResult: modelResult == null
      ? null
      : AttemptModelResult.fromValue(modelResult),
  modelBasis: modelBasis,
  userBasis: userBasis,
  redoOfAttemptId: redoOfAttemptId,
  submittedAt: optionalDateTime(submittedAt),
  createdAt: optionalDateTime(createdAt),
  updatedAt: optionalDateTime(updatedAt),
  deletedAt: optionalDateTime(deletedAt),
);
