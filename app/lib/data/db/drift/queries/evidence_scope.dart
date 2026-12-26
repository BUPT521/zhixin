// ignore_for_file: recursive_getters

import 'package:drift/drift.dart';

import '../../../../domain/models/evidence.dart';
import '../../../../domain/models/evidence_id.dart';
import '../../../vector/vector_index.dart';
import '../app_database.dart';
import '../tables.dart';

/// 检索范围规则的唯一实现：把一次查找的 [EvidenceScope] 变成一条 SQL 条件。
///
/// 43 起关联统一存在 `link` 表（B4），范围判定改用相关子查询：题目、讨论与
/// 材料的常用标签、材料页与来源讨论都按关联查，不再读对象行上的标量列。
class EvidenceScopeRule {
  EvidenceScopeRule(this.db, this.scope, {this.helpThreadQuestionId});

  final AppDatabase db;
  final EvidenceScope scope;

  /// 当前讨论作为求助线程时对应的题目主键；由 [helpThreadQuestionIdFor] 先解析。
  ///
  /// 范围条件里不能再把表名写死进 SQL：命中查询会用 `db.alias` 把 question 与
  /// attempt 换成 q、a，条件必须由带别名的列表达式构造。
  final String? helpThreadQuestionId;

  /// 对话级消息范围条件。
  Expression<bool>? message(Conversations c, Messages msg) {
    final active = c.deletedAt.isNull() & msg.deletedAt.isNull();
    final filter = _scopeFilter(
      sourceTable: 'conversation',
      sourceId: c.id,
      conversationCondition: (conversationId) => c.id.equals(conversationId),
      questionCondition: (questionId) => _threadOfQuestion(c, questionId),
      itemId: msg.id,
      kind: 'message',
    );
    return filter == null ? active : active & filter;
  }

  /// 独立题目的范围条件。
  Expression<bool>? question(Questions q) {
    final active = q.deletedAt.isNull();
    final filter = _scopeFilter(
      sourceTable: 'question',
      sourceId: q.id,
      questionCondition: q.id.equals,
      conversationCondition: (conversationId) =>
          _originFrom(
            sourceTable: 'question',
            sourceId: q.id,
            conversationId: conversationId,
          ) |
          _helpThread(q.id),
      itemId: q.id,
      kind: 'question',
    );
    return filter == null ? active : active & filter;
  }

  /// 已提交作答的范围条件。
  Expression<bool>? answer(Questions q, Attempts a) {
    final active =
        q.deletedAt.isNull() & a.deletedAt.isNull() & a.submittedAt.isNotNull();
    final filter = _scopeFilter(
      sourceTable: 'question',
      sourceId: q.id,
      questionCondition: q.id.equals,
      conversationCondition: (conversationId) =>
          _originFrom(
            sourceTable: 'question',
            sourceId: q.id,
            conversationId: conversationId,
          ) |
          _helpThread(q.id),
      itemId: a.id,
      kind: 'attempt',
    );
    return filter == null ? active : active & filter;
  }

  /// 材料页的范围条件。
  Expression<bool>? material(Materials m, MaterialPages mp) {
    final active = m.deletedAt.isNull() & mp.deletedAt.isNull();
    switch (scope.origin) {
      case EvidenceOrigin.user:
        final filter = switch (scope.kind) {
          EvidenceScopeKind.all => null,
          EvidenceScopeKind.goal => _tagged('material', m.id, scope.goalId!),
          EvidenceScopeKind.material => mp.materialId.equals(scope.materialId!),
        };
        return filter == null ? active : active & filter;
      case EvidenceOrigin.answer:
        final clauses = <Expression<bool>>[];
        if (scope.attachedMaterialIds.isNotEmpty) {
          clauses.add(m.id.isIn(scope.attachedMaterialIds));
        }
        for (final identity in scope.broughtIdentities) {
          // 43 起带入的材料页标识是 `material_page/<页主键>`，直接按页主键比较。
          final pageId = EvidenceId.tryParse(identity)?.pageId;
          if (pageId == null) continue;
          clauses.add(mp.id.equals(pageId));
        }
        if (scope.goalId != null) {
          clauses.add(
            _tagged('material', m.id, scope.goalId!) |
                _untagged('material', m.id),
          );
        }
        return active &
            (clauses.isEmpty ? const Constant(false) : _anyOf(clauses));
    }
  }

  /// 用户查找与作答追溯共用的范围条件。
  Expression<bool>? _scopeFilter({
    required String sourceTable,
    required Expression<String> sourceId,
    required Expression<bool> Function(String conversationId)
    conversationCondition,
    required Expression<bool> Function(String questionId) questionCondition,
    required Expression<String> itemId,
    required String kind,
  }) {
    switch (scope.origin) {
      case EvidenceOrigin.user:
        return switch (scope.kind) {
          EvidenceScopeKind.all => null,
          EvidenceScopeKind.goal => _tagged(
            sourceTable,
            sourceId,
            scope.goalId!,
          ),
          EvidenceScopeKind.material => _aboutMaterial(
            sourceTable,
            sourceId,
            scope.materialId!,
          ),
        };
      case EvidenceOrigin.answer:
        final clauses = <Expression<bool>>[];
        if (scope.questionId case final questionId?) {
          clauses.add(questionCondition(questionId));
        } else if (scope.goalId == null) {
          final conversationId = scope.conversationId;
          if (conversationId != null) {
            clauses.add(conversationCondition(conversationId));
          }
        } else {
          clauses.add(
            _tagged(sourceTable, sourceId, scope.goalId!) |
                _untagged(sourceTable, sourceId),
          );
        }
        for (final identity in scope.broughtIdentities) {
          final parsed = EvidenceId.tryParse(identity);
          final id = parsed?.primaryId;
          if (id == null) continue;
          if (parsed!.kind == kind) clauses.add(itemId.equals(id));
        }
        return _anyOf(clauses);
    }
  }

  /// 标签或题干相同都不能代替作答编号与题目编号的对应关系。
  Expression<bool> _threadOfQuestion(Conversations c, String questionId) {
    final attempt = db.alias(db.attempts, 'thread_attempt');
    final question = db.alias(db.questions, 'thread_question');
    final sub = db.selectOnly(attempt)
      ..addColumns([attempt.id])
      ..join([innerJoin(question, question.id.equalsExp(attempt.questionId))])
      ..where(
        attempt.id.equalsExp(c.attemptId) &
            attempt.deletedAt.isNull() &
            question.id.equals(questionId) &
            question.deletedAt.isNull(),
      );
    return existsQuery(sub);
  }

  /// 主体是否带常用标签 [tagId]；标签本身已删除时不算。
  Expression<bool> _tagged(
    String sourceTable,
    Expression<String> sourceId,
    String tagId,
  ) {
    final link = db.alias(db.links, 'l_tag');
    final tag = db.alias(db.tags, 't_tag');
    final sub = db.selectOnly(link)
      ..addColumns([link.id])
      ..join([innerJoin(tag, tag.id.equalsExp(link.targetId))])
      ..where(
        link.sourceTable.equals(sourceTable) &
            link.sourceId.equalsExp(sourceId) &
            link.kind.equals('tag') &
            link.targetTable.equals('tag') &
            link.targetId.equals(tagId) &
            link.deletedAt.isNull() &
            tag.deletedAt.isNull() &
            tag.isPinned.equals(true),
      );
    return existsQuery(sub);
  }

  /// 主体是否没有常用标签（原范围里的“未归属”）。
  Expression<bool> _untagged(String sourceTable, Expression<String> sourceId) {
    final link = db.alias(db.links, 'l_untag');
    final tag = db.alias(db.tags, 't_untag');
    final sub = db.selectOnly(link)
      ..addColumns([link.id])
      ..join([innerJoin(tag, tag.id.equalsExp(link.targetId))])
      ..where(
        link.sourceTable.equals(sourceTable) &
            link.sourceId.equalsExp(sourceId) &
            link.kind.equals('tag') &
            link.targetTable.equals('tag') &
            link.deletedAt.isNull() &
            tag.deletedAt.isNull() &
            tag.isPinned.equals(true),
      );
    return notExistsQuery(sub);
  }

  /// 主体是否关联了材料 [materialId] 或它的任一页。
  Expression<bool> _aboutMaterial(
    String sourceTable,
    Expression<String> sourceId,
    String materialId,
  ) {
    final link = db.alias(db.links, 'l_about');
    final page = db.alias(db.materialPages, 'p_about');
    final sub = db.selectOnly(link)
      ..addColumns([link.id])
      ..join([
        leftOuterJoin(
          page,
          page.id.equalsExp(link.targetId) &
              link.targetTable.equals('material_page'),
        ),
      ])
      ..where(
        link.sourceTable.equals(sourceTable) &
            link.sourceId.equalsExp(sourceId) &
            link.kind.equals('about') &
            link.deletedAt.isNull() &
            ((link.targetTable.equals('material') &
                    link.targetId.equals(materialId)) |
                (link.targetTable.equals('material_page') &
                    page.deletedAt.isNull() &
                    page.materialId.equals(materialId))),
      );
    return existsQuery(sub);
  }

  /// 主体是否有一条来源指向讨论 [conversationId] 本身或它的某条消息。
  Expression<bool> _originFrom({
    required String sourceTable,
    required Expression<String> sourceId,
    required String conversationId,
  }) {
    final link = db.alias(db.links, 'l_origin');
    final message = db.alias(db.messages, 'm_origin');
    final sub = db.selectOnly(link)
      ..addColumns([link.id])
      ..join([
        leftOuterJoin(
          message,
          message.id.equalsExp(link.targetId) &
              link.targetTable.equals('message'),
        ),
      ])
      ..where(
        link.sourceTable.equals(sourceTable) &
            link.sourceId.equalsExp(sourceId) &
            link.kind.equals('origin') &
            link.deletedAt.isNull() &
            ((link.targetTable.equals('conversation') &
                    link.targetId.equals(conversationId)) |
                (link.targetTable.equals('message') &
                    message.deletedAt.isNull() &
                    message.conversationId.equals(conversationId))),
      );
    return existsQuery(sub);
  }

  static Expression<bool> _anyOf(List<Expression<bool>> clauses) {
    if (clauses.isEmpty) return const Constant(false);
    var result = clauses.first;
    for (final clause in clauses.skip(1)) {
      result = result | clause;
    }
    return result;
  }

  /// 求助线程归属：题目的主键是否等于当前讨论关联作答的题目。
  ///
  /// 用列表达式比较而不是拼 SQL 文本，查询把 question 别名成 q 时 drift 会渲染
  /// 成 `q.id = ?`，不会出现 `"question"."id"` 找不到列的问题。
  Expression<bool> _helpThread(Expression<String> questionIdColumn) {
    final questionId = helpThreadQuestionId;
    if (questionId == null) return const Constant(false);
    return questionIdColumn.equals(questionId);
  }
}

/// 解析当前讨论作为求助线程时关联的题目主键（conversation.attempt_id →
/// attempt.question_id）；没有讨论、不是作答来源或讨论不是求助线程时返回空。
Future<String?> helpThreadQuestionIdFor(
  AppDatabase db,
  EvidenceScope scope,
) async {
  final conversationId = scope.conversationId;
  if (scope.origin != EvidenceOrigin.answer ||
      scope.questionId != null ||
      conversationId == null) {
    return null;
  }
  return db.helpThreadQuestionId(conversationId).getSingleOrNull();
}

({String sql, List<Object> values})? renderInSql(
  DatabaseConnectionUser db,
  Expression<bool>? expression,
) {
  if (expression == null) return null;
  final context = GenerationContext.fromDb(db)..hasMultipleTables = true;
  expression.writeInto(context);
  return (sql: context.sql, values: context.boundVariables.cast<Object>());
}

VectorPrefilter? vectorPrefilterFor(EvidenceScope scope) {
  if (scope.isUserSearch) {
    return switch (scope.kind) {
      EvidenceScopeKind.all => null,
      EvidenceScopeKind.goal => null,
      EvidenceScopeKind.material => MaterialVectorPrefilter(scope.materialId!),
    };
  }
  if (scope.goalId != null) return null;
  // 43 起索引不再保存讨论编号（B19），讨论范围的候选在召回之后用 SQL 按
  // `link` 判断，向量层只负责召回。
  return null;
}

Future<Set<String>> hitsInScope(
  AppDatabase db,
  List<EvidenceHit> hits,
  EvidenceScope scope,
) async {
  final pageIds = <String>{};
  final messageIds = <String>{};
  final questionIds = <String>{};
  final attemptIds = <String>{};
  for (final hit in hits) {
    final parsed = EvidenceId.tryParse(hit.identity);
    final primary = parsed?.primaryId;
    if (parsed == null || primary == null) continue;
    switch (parsed.kind) {
      case 'material_page':
        pageIds.add(primary);
      case 'message':
        messageIds.add(primary);
      case 'question':
        questionIds.add(primary);
      case 'attempt':
        attemptIds.add(primary);
    }
  }
  final allowed = <String>{};
  final rule = EvidenceScopeRule(
    db,
    scope,
    helpThreadQuestionId: await helpThreadQuestionIdFor(db, scope),
  );
  if (pageIds.isNotEmpty) {
    final material = db.materials;
    final page = db.materialPages;
    final query = db.selectOnly(page)
      ..join([innerJoin(material, material.id.equalsExp(page.materialId))])
      ..addColumns([page.id])
      ..where(
        page.id.isIn(pageIds) &
            (rule.material(material, page) ?? const Constant(true)),
      );
    for (final row in await query.get()) {
      allowed.add(EvidenceId.page(row.read(page.id)!).value);
    }
  }
  if (messageIds.isNotEmpty) {
    final conversation = db.conversations;
    final message = db.messages;
    final query = db.selectOnly(message)
      ..join([
        innerJoin(
          conversation,
          conversation.id.equalsExp(message.conversationId),
        ),
      ])
      ..addColumns([message.id])
      ..where(
        message.id.isIn(messageIds) &
            (rule.message(conversation, message) ?? const Constant(true)),
      );
    for (final row in await query.get()) {
      allowed.add(EvidenceId.message(row.read(message.id)!).value);
    }
  }
  if (questionIds.isNotEmpty) {
    final question = db.questions;
    final query = db.selectOnly(question)
      ..addColumns([question.id])
      ..where(
        question.id.isIn(questionIds) &
            (rule.question(question) ?? const Constant(true)),
      );
    for (final row in await query.get()) {
      allowed.add(EvidenceId.question(row.read(question.id)!).value);
    }
  }
  if (attemptIds.isNotEmpty) {
    final question = db.questions;
    final attempt = db.attempts;
    final query = db.selectOnly(attempt)
      ..join([innerJoin(question, question.id.equalsExp(attempt.questionId))])
      ..addColumns([attempt.id])
      ..where(
        attempt.id.isIn(attemptIds) &
            (rule.answer(question, attempt) ?? const Constant(true)),
      );
    for (final row in await query.get()) {
      allowed.add(EvidenceId.attempt(row.read(attempt.id)!).value);
    }
  }
  return allowed;
}

Future<bool> hitInScope(
  AppDatabase db,
  EvidenceHit hit,
  EvidenceScope scope,
) async {
  final rule = EvidenceScopeRule(
    db,
    scope,
    helpThreadQuestionId: await helpThreadQuestionIdFor(db, scope),
  );
  switch (hit.kind) {
    case EvidenceKind.materialPage:
      // 单条核对按命中标识里的页主键查，展示用的材料编号与页码不参与判断。
      final pageId = EvidenceId.tryParse(hit.identity)?.pageId;
      if (pageId == null) return false;
      final material = db.materials;
      final page = db.materialPages;
      final query = db.selectOnly(page)
        ..join([innerJoin(material, material.id.equalsExp(page.materialId))])
        ..addColumns([page.id])
        ..where(
          page.id.equals(pageId) &
              (rule.material(material, page) ?? const Constant(true)),
        )
        ..limit(1);
      return (await query.get()).isNotEmpty;
    case EvidenceKind.message:
      final messageId = hit.location.messageId;
      if (messageId == null) return false;
      final conversation = db.conversations;
      final message = db.messages;
      final query = db.selectOnly(message)
        ..join([
          innerJoin(
            conversation,
            conversation.id.equalsExp(message.conversationId),
          ),
        ])
        ..addColumns([message.id])
        ..where(
          message.id.equals(messageId) &
              (rule.message(conversation, message) ?? const Constant(true)),
        )
        ..limit(1);
      return (await query.get()).isNotEmpty;
    case EvidenceKind.question:
      final questionId = hit.location.questionId ?? hit.location.conversationId;
      if (questionId == null) return false;
      final question = db.questions;
      final query = db.selectOnly(question)
        ..addColumns([question.id])
        ..where(
          question.id.equals(questionId) &
              (rule.question(question) ?? const Constant(true)),
        )
        ..limit(1);
      return (await query.get()).isNotEmpty;
    case EvidenceKind.answer:
      final attemptId = hit.location.attemptId;
      if (attemptId == null) return false;
      final question = db.questions;
      final attempt = db.attempts;
      final query = db.selectOnly(attempt)
        ..join([innerJoin(question, question.id.equalsExp(attempt.questionId))])
        ..addColumns([attempt.id])
        ..where(
          attempt.id.equals(attemptId) &
              (rule.answer(question, attempt) ?? const Constant(true)),
        )
        ..limit(1);
      return (await query.get()).isNotEmpty;
    case EvidenceKind.unknown:
      return false;
  }
}
