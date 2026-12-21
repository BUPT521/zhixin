import '../../domain/models/question.dart';
import '../../domain/rules/attachments.dart';
import '../../domain/rules/time_format.dart';

/// 把一行作答的字段还原成领域模型（schema 43、`attempt` 表）。
///
/// 图片列与批改列是 43 新增的：图片按 `_hashes_json` 约定解析，批改结论从
/// `grading_json` 还原，本版不认识的键留在 [AttemptGrading.extra] 里。
Attempt attemptFromFields({
  required String id,
  required String questionId,
  String answerText = '',
  String imageHashesJson = '[]',
  String approach = '',
  bool? isCorrect,
  bool usedHint = false,
  String feedback = '',
  String? gradingJson,
  String? submittedAt,
  String? createdAt,
  String? updatedAt,
  String? deletedAt,
}) => Attempt(
  id: id,
  questionId: questionId,
  answerText: answerText,
  imageHashes: decodeStoredAttachmentPaths(imageHashesJson),
  approach: approach,
  isCorrect: isCorrect,
  usedHint: usedHint,
  feedback: feedback,
  grading: AttemptGrading.decode(gradingJson),
  submittedAt: optionalDateTime(submittedAt),
  createdAt: optionalDateTime(createdAt),
  updatedAt: optionalDateTime(updatedAt),
  deletedAt: optionalDateTime(deletedAt),
);
