import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import '../../domain/models/question.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/attachments.dart';
import '../../domain/rules/mastery_rules.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';
import 'knowledge_tag_repository.dart';

/// 独立题目（01 `question`）：题干、参考解法、掌握度、间隔复习调度与知识点关联。
///
/// 写入一律经 [WriteTransactions]：业务行与 `sync_outbox` 同一次提交，推送阶段
/// 按表依赖顺序把脏行发到服务端（ADR-0125）。
class QuestionRepository {
  QuestionRepository(
    this._db, {
    required this.tags,
    Clock clock = systemClock,
  }) : _clock = clock;

  final RawDatabase _db;
  final KnowledgeTagRepository tags;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static Question fromRow(QuestionRow row) => Question(
    id: row.id,
    goalId: row.goalId,
    conversationId: row.conversationId,
    originMessageId: row.originMessageId,
    materialId: row.materialId,
    pageNo: row.pageNo,
    stem: row.stem,
    imageHashes: decodeStoredAttachmentPaths(row.imageHashesJson),
    referenceSolution: row.referenceSolution,
    mastery: QuestionMastery.fromValue(row.mastery),
    hintLevel: row.hintLevel,
    intervalDays: row.intervalDays,
    reviewCount: row.reviewCount,
    nextReviewAt: optionalDateTime(row.nextReviewAt),
    lastAttemptedAt: optionalDateTime(row.lastAttemptedAt),
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  /// 今日待复习的到期队列：未掌握且已到下次复习时间，按到期时间升序。
  Future<List<Question>> due(DateTime now) async {
    final rows = await _db.selectGenerated(
      (db) => db.dueQuestionsQueue(formatDateTime(now)).get(),
    );
    return rows.map(fromRow).toList(growable: false);
  }

  Future<int> dueCount(DateTime now) =>
      _db.selectGenerated((db) => db.dueQuestionCount(formatDateTime(now)).getSingle());

  /// 题库列表：按目标、材料、掌握度或知识点筛选，按最近练习时间倒序。
  Future<List<Question>> list({
    String? goalId,
    String? materialId,
    QuestionMastery? mastery,
    String? tagId,
    int? limit,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db
          .questionsList(
            goalId,
            materialId,
            mastery == null ? null : mastery.value,
            tagId,
            limit,
          )
          .get(),
    );
    return rows.map(fromRow).toList(growable: false);
  }

  Future<List<Question>> ofConversation(String conversationId) async {
    final rows = await _db.selectGenerated(
      (db) => db.questionsOfConversation(conversationId).get(),
    );
    return rows.map(fromRow).toList(growable: false);
  }

  Future<Question?> byId(String id, {WriteTransaction? transaction}) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.questionById(id).getSingleOrNull(),
    );
    return row == null ? null : fromRow(row);
  }

  /// 带知识点标签的题目；学习页、题库与复习队列都按这一份读。
  Future<Question?> load(String id, {WriteTransaction? transaction}) async {
    final question = await byId(id, transaction: transaction);
    if (question == null) return null;
    final attached = await tags.forQuestion(id);
    return question.copyWith(tags: attached);
  }

  /// 新建一道题；主键由写入方生成，图片以内容哈希保存。
  Future<String> create({
    String? id,
    String? goalId,
    String? conversationId,
    String? originMessageId,
    String? materialId,
    int? pageNo,
    String stem = '',
    List<String> imageHashes = const [],
    String referenceSolution = '',
    QuestionMastery mastery = QuestionMastery.unmastered,
    int hintLevel = 0,
    int intervalDays = 0,
    int reviewCount = 0,
    DateTime? nextReviewAt,
    DateTime? lastAttemptedAt,
    WriteTransaction? transaction,
  }) async {
    final questionId = id ?? newUuidV7();
    final images = [
      for (final hash in imageHashes)
        if (hash.trim().isNotEmpty) hash.trim(),
    ];
    await _scope(
      transaction,
      (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.insertQuestion(
            questionId,
            goalId,
            conversationId,
            originMessageId,
            materialId,
            pageNo,
            stem.trim(),
            images.isEmpty ? '[]' : _encodeHashes(images),
            referenceSolution,
            mastery.value,
            hintLevel.clamp(minHintLevel, maxHintLevelLimit),
            intervalDays,
            reviewCount,
            nextReviewAt == null ? null : formatDateTime(nextReviewAt),
            lastAttemptedAt == null ? null : formatDateTime(lastAttemptedAt),
            txn.stamp,
          ),
        );
        await txn.enqueueOutbox('question', questionId);
      },
    );
    return questionId;
  }

  static String _encodeHashes(List<String> hashes) {
    final buffer = StringBuffer('[');
    for (var index = 0; index < hashes.length; index++) {
      if (index > 0) buffer.write(',');
      buffer.write('"${hashes[index]}"');
    }
    buffer.write(']');
    return buffer.toString();
  }

  /// 改写题干、题图、参考解法与出处；掌握度与调度只经 [applySchedule] 变化。
  Future<void> updateContent(
    String id, {
    required String stem,
    String? goalId,
    String? materialId,
    int? pageNo,
    List<String> imageHashes = const [],
    String referenceSolution = '',
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('question', id, {
      'stem': stem.trim(),
      'goal_id': goalId,
      'material_id': materialId,
      'page_no': pageNo,
      'image_hashes_json': _encodeHashes(imageHashes),
      'reference_solution': referenceSolution,
    }),
  );

  /// 分级提示实际交付有效正文之后才推进层级（ADR-0123 决定第 3 条）。
  Future<void> raiseHintLevel(
    String id,
    int level, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.updateQuestionHintLevel(
          level.clamp(minHintLevel, maxHintLevelLimit),
          txn.stamp,
          id,
        ),
      );
      await txn.enqueueOutbox('question', id);
    },
  );

  /// 一次提交结算之后的掌握度、间隔与到期时间；[MasteryTransition] 已保证
  /// 已掌握时到期时间为空。
  Future<void> applySchedule(
    String id,
    MasteryTransition transition, {
    int? hintLevel,
    DateTime? lastAttemptedAt,
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('question', id, {
      'mastery': transition.mastery.value,
      if (hintLevel != null)
        'hint_level': hintLevel.clamp(minHintLevel, maxHintLevelLimit),
      'interval_days': transition.intervalDays,
      'review_count': transition.reviewCount,
      'next_review_at': transition.nextReviewAt == null
          ? null
          : formatDateTime(transition.nextReviewAt!),
      'last_attempted_at': lastAttemptedAt == null
          ? null
          : formatDateTime(lastAttemptedAt),
    }),
  );

  /// 复习队列里手动跳过：到期时间顺延到次日，掌握度与间隔保持不变。
  Future<void> skipReview(
    String id,
    DateTime now, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('question', id, {
      'next_review_at': formatDateTime(skippedNextReviewAt(now)),
    }),
  );

  /// 只记下本次开始练习，不改掌握度。
  Future<void> markAttempted(
    String id,
    DateTime at, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('question', id, {
      'last_attempted_at': formatDateTime(at),
    }),
  );

  Future<void> setTags(
    String questionId,
    Iterable<String> names, {
    String? goalId,
    WriteTransaction? transaction,
  }) => tags.setForQuestion(
    questionId,
    names,
    goalId: goalId,
    transaction: transaction,
  );

  Future<List<KnowledgeTag>> tagsFor(String questionId) =>
      tags.forQuestion(questionId);

  /// 软删除题目；题目与标签的关联一并软删除，历史作答保留在回收站期内。
  Future<void> delete(
    String id, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.softDeleteQuestion(txn.stamp, id),
      );
      await txn.enqueueOutbox('question', id);
      await txn.executor.writeGenerated(
        (db) => db.softDeleteQuestionTagsForQuestion(txn.stamp, id),
      );
      final links = await txn.executor.selectGenerated(
        (db) => db.tagsForQuestion(id).get(),
      );
      for (final link in links) {
        await txn.enqueueOutbox('question_tag', link.id);
      }
    },
  );

  Future<void> restore(
    String id, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) async {
      await txn.executor.writeGenerated((db) => db.restoreQuestion(txn.stamp, id));
      await txn.enqueueOutbox('question', id);
    },
  );
}
