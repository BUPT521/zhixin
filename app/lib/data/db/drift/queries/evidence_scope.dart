// ignore_for_file: recursive_getters

import 'package:drift/drift.dart';

import '../../../../domain/models/evidence.dart';
import '../../../../domain/models/evidence_id.dart';
import '../../../vector/vector_index.dart';
import '../app_database.dart';
import '../tables.dart';

/// 检索范围规则的唯一实现：把一次查找的 [EvidenceScope] 变成一条 SQL 条件。
class EvidenceScopeRule {
  const EvidenceScopeRule(this.scope);

  final EvidenceScope scope;

  /// 对话级消息范围条件。
  Expression<bool>? message(Conversations c, Messages msg) {
    final active = c.deletedAt.isNull() & msg.deletedAt.isNull();
    final filter = _goalOrMaterialScope(
      goalIdColumn: c.goalId,
      materialIdColumn: c.materialId,
      conversationCondition: (conversationId) => c.id.equals(conversationId),
      kind: 'message',
      itemIdColumn: msg.id,
    );
    return filter == null ? active : active & filter;
  }

  /// 独立题目的范围条件。
  Expression<bool>? question(Questions q) {
    final active = q.deletedAt.isNull();
    final filter = _goalOrMaterialScope(
      goalIdColumn: q.goalId,
      materialIdColumn: q.materialId,
      conversationCondition: (conversationId) =>
          q.originLink.like('zhixin://conversation/$conversationId%') |
          _helpThreadClause('"question"."id"', conversationId),
      kind: 'question',
      itemIdColumn: q.id,
    );
    return filter == null ? active : active & filter;
  }

  /// 已提交作答的范围条件。
  Expression<bool>? answer(Questions q, Attempts a) {
    final active =
        q.deletedAt.isNull() & a.deletedAt.isNull() & a.submittedAt.isNotNull();
    final filter = _goalOrMaterialScope(
      goalIdColumn: q.goalId,
      materialIdColumn: q.materialId,
      conversationCondition: (conversationId) =>
          q.originLink.like('zhixin://conversation/$conversationId%') |
          _helpThreadClause('"attempt"."question_id"', conversationId),
      kind: 'attempt',
      itemIdColumn: a.id,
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
          EvidenceScopeKind.goal => m.goalId.equals(scope.goalId!),
          EvidenceScopeKind.material => mp.materialId.equals(scope.materialId!),
        };
        return filter == null ? active : active & filter;
      case EvidenceOrigin.answer:
        final pages = <Expression<bool>>[];
        for (final identity in scope.broughtIdentities) {
          final parsed = EvidenceId.tryParse(identity);
          if (parsed?.kind != 'material_page') continue;
          final materialId = parsed!.primaryId;
          final pageNo = parsed.pageNo;
          if (materialId == null || pageNo == null) continue;
          pages.add(
            mp.materialId.equals(materialId) & mp.pageNo.equals(pageNo),
          );
        }
        if (scope.goalId == null) {
          return active &
              (pages.isEmpty ? const Constant(false) : _anyOf(pages));
        }
        final clauses = <Expression<bool>>[
          m.goalId.equals(scope.goalId!) | m.goalId.isNull(),
          ...pages,
        ];
        return active & _anyOf(clauses);
    }
  }

  Expression<bool>? _goalOrMaterialScope({
    required TextColumn goalIdColumn,
    required TextColumn materialIdColumn,
    required Expression<bool> Function(String conversationId)
    conversationCondition,
    required String kind,
    required TextColumn itemIdColumn,
  }) {
    switch (scope.origin) {
      case EvidenceOrigin.user:
        return switch (scope.kind) {
          EvidenceScopeKind.all => null,
          EvidenceScopeKind.goal => goalIdColumn.equals(scope.goalId!),
          EvidenceScopeKind.material => materialIdColumn.equals(
            scope.materialId!,
          ),
        };
      case EvidenceOrigin.answer:
        final clauses = <Expression<bool>>[];
        if (scope.goalId == null) {
          if (scope.conversationId != null) {
            clauses.add(conversationCondition(scope.conversationId!));
          }
        } else {
          clauses.add(
            goalIdColumn.equals(scope.goalId!) | goalIdColumn.isNull(),
          );
        }
        for (final identity in scope.broughtIdentities) {
          final parsed = EvidenceId.tryParse(identity);
          final id = parsed?.primaryId;
          if (id == null) continue;
          if (parsed!.kind == kind) {
            clauses.add(itemIdColumn.equals(id));
          }
        }
        return _anyOf(clauses);
    }
  }

  static Expression<bool> _anyOf(List<Expression<bool>> clauses) {
    if (clauses.isEmpty) return const Constant(false);
    var result = clauses.first;
    for (final clause in clauses.skip(1)) {
      result = result | clause;
    }
    return result;
  }

  /// 求助线程归属：题目是否是某条讨论里作答对应的题目（会话经 attempt_id 关联）。
  static Expression<bool> _helpThreadClause(
    String questionColumn,
    String conversationId,
  ) {
    final escaped = conversationId.replaceAll("'", "''");
    return CustomExpression<bool>(
      '$questionColumn IN ('
      'SELECT a.question_id FROM attempt a '
      "JOIN conversation c ON c.attempt_id = a.id WHERE c.id = '$escaped')",
    );
  }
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
  return ConversationVectorPrefilter(
    conversationId: scope.conversationId,
    sourceKeys: {
      for (final identity in scope.broughtIdentities)
        if (identity.isNotEmpty) identity,
    },
  );
}

Future<Set<String>> hitsInScope(
  AppDatabase db,
  List<EvidenceHit> hits,
  EvidenceScope scope,
) async {
  final materialIds = <String>{};
  final pageNos = <int>{};
  final pageKeys = <String>{};
  final messageIds = <String>{};
  final questionIds = <String>{};
  final attemptIds = <String>{};
  for (final hit in hits) {
    final parsed = EvidenceId.tryParse(hit.identity);
    final primary = parsed?.primaryId;
    if (parsed == null || primary == null) continue;
    switch (parsed.kind) {
      case 'material_page':
        final pageNo = parsed.pageNo;
        if (pageNo == null) continue;
        materialIds.add(primary);
        pageNos.add(pageNo);
        pageKeys.add(hit.identity);
      case 'message':
        messageIds.add(primary);
      case 'question':
        questionIds.add(primary);
      case 'attempt':
        attemptIds.add(primary);
    }
  }
  final allowed = <String>{};
  final rule = EvidenceScopeRule(scope);
  if (pageKeys.isNotEmpty) {
    final material = db.materials;
    final page = db.materialPages;
    final query = db.selectOnly(page)
      ..join([innerJoin(material, material.id.equalsExp(page.materialId))])
      ..addColumns([page.materialId, page.pageNo])
      ..where(
        page.materialId.isIn(materialIds) &
            page.pageNo.isIn(pageNos) &
            (rule.material(material, page) ?? const Constant(true)),
      );
    for (final row in await query.get()) {
      final key = EvidenceId.materialPage(
        row.read(page.materialId)!,
        row.read(page.pageNo)!,
      ).value;
      if (pageKeys.contains(key)) allowed.add(key);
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
  final rule = EvidenceScopeRule(scope);
  switch (hit.kind) {
    case EvidenceKind.materialPage:
      final materialId = hit.location.materialId;
      final pageNo = hit.location.pageNo;
      if (materialId == null || pageNo == null) return false;
      final material = db.materials;
      final page = db.materialPages;
      final query = db.selectOnly(page)
        ..join([innerJoin(material, material.id.equalsExp(page.materialId))])
        ..addColumns([page.materialId])
        ..where(
          page.materialId.equals(materialId) &
              page.pageNo.equals(pageNo) &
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
