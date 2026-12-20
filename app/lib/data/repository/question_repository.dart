import 'dart:convert' show jsonDecode, jsonEncode;

import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import '../../domain/models/question.dart';
import '../../domain/models/zhixin_link.dart';
import '../../domain/rules/attachments.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 独立题目（01 `question`）：题干、参考解法、掌握度、间隔复习调度、知识点标签
/// 与来源讨论链接。
///
/// 写入一律经 [WriteTransactions]：业务行与 `sync_outbox` 同一次提交，推送阶段
/// 按表依赖顺序把脏行发到服务端（ADR-0125）。
class QuestionRepository {
  QuestionRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static Question fromRow(QuestionRow row) => Question(
    id: row.id,
    goalId: row.goalId,
    materialId: row.materialId,
    pageNo: row.pageNo,
    originLink: ZhixinLink.tryParse(row.originLink),
    stem: row.stem,
    imageHashes: decodeStoredAttachmentPaths(row.imageHashesJson),
    referenceSolution: row.referenceSolution,
    tags: decodeQuestionTags(row.tags),
    mastery: QuestionMastery.fromValue(row.mastery),
    intervalDays: row.intervalDays,
    reviewCount: row.reviewCount,
    nextReviewAt: optionalDateTime(row.nextReviewAt),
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

  Future<int> dueCount(DateTime now) => _db.selectGenerated(
    (db) => db.dueQuestionCount(formatDateTime(now)).getSingle(),
  );

  /// 主动复习队列：按课程与标签交集筛选，包含已掌握题；先列到期题，组内按
  /// 最久未练排序，同一时刻按题目 ID 升序。
  Future<List<Question>> reviewQueue({
    String? goalId,
    List<String> tagNames = const [],
    required DateTime now,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db
          .reviewQuestions(goalId, jsonEncode(tagNames), formatDateTime(now))
          .get(),
    );
    return rows.map(fromRow).toList(growable: false);
  }

  /// 题库列表：按课程、材料、掌握度或知识点筛选，按最近练习时间倒序。
  Future<List<Question>> list({
    String? goalId,
    String? materialId,
    QuestionMastery? mastery,
    String? tagName,
    int? limit,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db
          .questionsList(goalId, materialId, mastery?.value, tagName, limit)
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

  Future<Question?> load(String id, {WriteTransaction? transaction}) =>
      byId(id, transaction: transaction);

  /// 新建一道题；主键由写入方生成，图片以内容哈希保存。
  ///
  /// 来源讨论既可以传 [originLink]，也可以传旧的会话与消息标识，内部统一合成
  /// `zhixin://conversation/<id>[#<消息>]` 链接。
  Future<String> create({
    String? id,
    String? goalId,
    String? materialId,
    int? pageNo,
    ZhixinLink? originLink,
    String? conversationId,
    String? originMessageId,
    String stem = '',
    List<String> imageHashes = const [],
    String referenceSolution = '',
    List<String> tags = const [],
    QuestionMastery mastery = QuestionMastery.unmastered,
    int intervalDays = 0,
    int reviewCount = 0,
    DateTime? nextReviewAt,
    WriteTransaction? transaction,
  }) async {
    final questionId = id ?? newUuidV7();
    final images = [
      for (final hash in imageHashes)
        if (hash.trim().isNotEmpty) hash.trim(),
    ];
    final link =
        originLink ??
        (conversationId == null
            ? null
            : ZhixinLink.of(
                ZhixinLinkKind.conversation,
                conversationId,
                messageId: originMessageId,
              ));
    final normalizedTags = normalizeQuestionTags(tags);
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.insertQuestion(
          questionId,
          goalId,
          materialId,
          pageNo,
          link?.uri,
          stem.trim(),
          images.isEmpty ? '[]' : _encodeHashes(images),
          referenceSolution,
          normalizedTags.isEmpty ? '[]' : jsonEncode(normalizedTags),
          mastery.value,
          intervalDays,
          reviewCount,
          nextReviewAt == null ? null : formatDateTime(nextReviewAt),
          txn.stamp,
        ),
      );
      await txn.enqueueOutbox('question', questionId);
    });
    return questionId;
  }

  static String _encodeHashes(List<String> hashes) => jsonEncode(hashes);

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

  /// 改写来源讨论链接；传空表示清空来源。
  Future<void> setOriginLink(
    String id,
    ZhixinLink? link, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('question', id, {'origin_link': link?.uri}),
  );

  /// 一次提交结算之后的掌握度、间隔与到期时间；[MasteryTransition] 已保证
  /// 已掌握时到期时间为空。
  Future<void> applySchedule(
    String id,
    MasteryTransition transition, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('question', id, {
      'mastery': transition.mastery.value,
      'interval_days': transition.intervalDays,
      'review_count': transition.reviewCount,
      'next_review_at': transition.nextReviewAt == null
          ? null
          : formatDateTime(transition.nextReviewAt!),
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

  /// 覆盖知识点名称数组；去空白、去重并保持字典序，多端并发按后写覆盖。
  Future<void> setTags(
    String questionId,
    Iterable<String> names, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.updateQuestionTags(
        jsonEncode(normalizeQuestionTags(names)),
        txn.stamp,
        questionId,
      ),
    );
    await txn.enqueueOutbox('question', questionId);
  });

  Future<List<String>> tagsFor(String questionId) async {
    final question = await byId(questionId);
    return question?.tags ?? const [];
  }

  /// 软删除题目；历史作答与标签保留，题目恢复后原来的标签仍在。
  Future<void> delete(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.softDeleteQuestion(txn.stamp, id),
        );
        await txn.enqueueOutbox('question', id);
      });

  Future<void> restore(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.restoreQuestion(txn.stamp, id),
        );
        await txn.enqueueOutbox('question', id);
      });
}

/// 解析 `question.tags` 的 JSON 名称数组；损坏或非数组时按空处理。
List<String> decodeQuestionTags(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  } on FormatException {
    return const [];
  }
}

/// 标签名称的写入规范化：去首尾空白、丢弃空名、去重并稳定排序。
List<String> normalizeQuestionTags(Iterable<String> names) {
  final unique = <String>{
    for (final name in names)
      if (name.trim().isNotEmpty) name.trim(),
  }.toList(growable: false);
  unique.sort();
  return unique;
}
