import '../../domain/models/question.dart';
import '../../domain/rules/time_format.dart';

/// 把一行作答的字段还原成领域模型（Schema 41、`attempt` 表）。
Attempt attemptFromFields({
  required String id,
  required String questionId,
  String? sourceMessageId,
  String answerText = '',
  String solutionNote = '',
  bool? isCorrect,
  int maxHintLevel = 0,
  String feedback = '',
  String? modelResult,
  String? modelBasis,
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
  solutionNote: solutionNote,
  isCorrect: isCorrect,
  maxHintLevel: maxHintLevel,
  feedback: feedback,
  modelResult: modelResult == null
      ? null
      : AttemptModelResult.fromValue(modelResult),
  modelBasis: modelBasis,
  redoOfAttemptId: redoOfAttemptId,
  submittedAt: optionalDateTime(submittedAt),
  createdAt: optionalDateTime(createdAt),
  updatedAt: optionalDateTime(updatedAt),
  deletedAt: optionalDateTime(deletedAt),
);
