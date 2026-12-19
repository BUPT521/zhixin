import 'dart:convert' show jsonEncode;

import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v5.dart';

/// 知识点标签（01 `knowledge_tag` / `question_tag`）。
///
/// 主键由归属目标与规范化名称生成的 UUIDv5 决定，因此两台设备离线给同一课程
/// 添加同名标签时收敛到同一行；题目与标签的关联同样按两者组合生成主键
/// （ADR-0125 决定第 1 条）。
class KnowledgeTagRepository {
  KnowledgeTagRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static KnowledgeTag fromRow(KnowledgeTagRow row) => KnowledgeTag(
    id: row.id,
    goalId: row.goalId,
    name: row.name,
    normalizedName: row.normalizedName,
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  /// 目标内与全局的全部有效标签；[goalId] 为空时只列全局标签。
  Future<List<KnowledgeTag>> list({String? goalId}) async {
    final rows = await _db.selectGenerated((db) => db.tagsList(goalId).get());
    return rows.map(fromRow).toList(growable: false);
  }

  Future<KnowledgeTag?> byId(String id) async {
    final row = await _db.selectGenerated(
      (db) => db.tagById(id).getSingleOrNull(),
    );
    return row == null ? null : fromRow(row);
  }

  /// 一道题已经贴上的标签。
  Future<List<KnowledgeTag>> forQuestion(
    String questionId, {
    WriteTransaction? transaction,
  }) async {
    final rows = await writeExecutor(
      transaction,
      _db,
    ).selectGenerated((db) => db.tagsForQuestion(questionId).get());
    return rows.map(fromRow).toList(growable: false);
  }

  /// 整页题目各自的标签，按题目主键索引；一条语句取完，标签顺序与单题查询一致。
  Future<Map<String, List<KnowledgeTag>>> byQuestion(
    Iterable<String> questionIds,
  ) async {
    final ids = questionIds.toSet().toList(growable: false);
    if (ids.isEmpty) return const {};
    final rows = await _db.selectGenerated(
      (db) => db.tagsForQuestions(jsonEncode(ids)).get(),
    );
    final grouped = <String, List<KnowledgeTag>>{};
    for (final row in rows) {
      final tag = KnowledgeTag(
        id: row.id,
        goalId: row.goalId,
        name: row.name,
        normalizedName: row.normalizedName,
        createdAt: optionalDateTime(row.createdAt),
        updatedAt: optionalDateTime(row.updatedAt),
        deletedAt: optionalDateTime(row.deletedAt),
      );
      grouped.putIfAbsent(row.taggedQuestionId, () => []).add(tag);
    }
    return grouped;
  }

  /// 写入或复活一个标签并返回主键；同一目标下的同名标签永远是同一行。
  Future<String> ensure(
    String name, {
    String? goalId,
    WriteTransaction? transaction,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw ArgumentError('知识点标签不能为空');
    final normalized = normalizeKnowledgeTagName(trimmed);
    final id = knowledgeTagId(goalId: goalId, normalizedName: normalized);
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) =>
            db.upsertKnowledgeTag(id, goalId, trimmed, normalized, txn.stamp),
      );
      await txn.enqueueOutbox('knowledge_tag', id);
    });
    return id;
  }

  /// 给一道题贴上标签；关联主键由题目与标签决定，重复贴不会产生第二行。
  Future<void> attach(
    String questionId,
    String tagId, {
    WriteTransaction? transaction,
  }) async {
    final id = questionTagId(questionId: questionId, tagId: tagId);
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.attachQuestionTag(id, questionId, tagId, txn.stamp),
      );
      await txn.enqueueOutbox('question_tag', id);
    });
  }

  /// 摘掉一道题上的标签；软删除同样要同步。
  Future<void> detach(
    String questionId,
    String tagId, {
    WriteTransaction? transaction,
  }) async {
    final id = questionTagId(questionId: questionId, tagId: tagId);
    await _scope(transaction, (txn) async {
      final affected = await txn.executor.writeGenerated(
        (db) => db.detachQuestionTag(txn.stamp, questionId, tagId),
      );
      // 关联本来就不存在或已删除时不留悬空的待推记录，否则这条主键永远
      // 推不出去，待推送计数会一直大于零。
      if (affected > 0) await txn.enqueueOutbox('question_tag', id);
    });
  }

  /// 一次写入一组标签名：先落标签行，再按题目关联；不传标签时清空关联。
  Future<void> setForQuestion(
    String questionId,
    Iterable<String> names, {
    String? goalId,
    WriteTransaction? transaction,
  }) async {
    final wanted = <String>{};
    for (final name in names) {
      final trimmed = name.trim();
      if (trimmed.isEmpty) continue;
      wanted.add(trimmed);
    }
    await _scope(transaction, (txn) async {
      final current = await txn.executor.selectGenerated(
        (db) => db.tagsForQuestion(questionId).get(),
      );
      final currentIds = {for (final row in current) row.id};
      final wantedIds = <String>{};
      for (final name in wanted) {
        final id = knowledgeTagId(
          goalId: goalId,
          normalizedName: normalizeKnowledgeTagName(name),
        );
        wantedIds.add(id);
        await txn.executor.writeGenerated(
          (db) => db.upsertKnowledgeTag(
            id,
            goalId,
            name,
            normalizeKnowledgeTagName(name),
            txn.stamp,
          ),
        );
        await txn.enqueueOutbox('knowledge_tag', id);
        final linkId = questionTagId(questionId: questionId, tagId: id);
        await txn.executor.writeGenerated(
          (db) => db.attachQuestionTag(linkId, questionId, id, txn.stamp),
        );
        await txn.enqueueOutbox('question_tag', linkId);
      }
      for (final id in currentIds.difference(wantedIds)) {
        final linkId = questionTagId(questionId: questionId, tagId: id);
        final affected = await txn.executor.writeGenerated(
          (db) => db.detachQuestionTag(txn.stamp, questionId, id),
        );
        if (affected > 0) await txn.enqueueOutbox('question_tag', linkId);
      }
    });
  }

  /// 标签软删除；题目关联由外键级联之外的软删除单独处理。
  Future<void> delete(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.softDeleteKnowledgeTag(txn.stamp, id),
        );
        await txn.enqueueOutbox('knowledge_tag', id);
      });
}
