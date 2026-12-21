import 'package:drift/drift.dart' show DatabaseConnectionUser;
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

import '../support/test_db.dart';

/// 只统计生成查询次数的执行器，其余读写原样转发给真实库。
class _CountingDatabase implements RawDatabase {
  _CountingDatabase(this._inner);

  final RawDatabase _inner;

  /// 已经执行过多少次生成查询。
  int queries = 0;

  @override
  DatabaseConnectionUser? get driftConnection => _inner.driftConnection;

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) =>
      _inner.execute(sql, arguments);

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => _inner.rawQuery(sql, arguments);

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) {
    queries++;
    return _inner.selectGenerated(query);
  }

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _inner.writeGenerated(query);

  @override
  Future<T> transaction<T>(Future<T> Function(RawExecutor txn) action) =>
      _inner.transaction(action);

  @override
  Future<T> withoutForeignKeys<T>(Future<T> Function() action) =>
      _inner.withoutForeignKeys(action);

  @override
  Future<void> close() => _inner.close();
}

class _Corpus {
  _Corpus({
    required this.goalA,
    required this.goalB,
    required this.materialA,
    required this.conversationA,
    required this.conversationB,
  });

  final String goalA;
  final String goalB;
  final String materialA;
  final String conversationA;
  final String conversationB;
}

/// 两个目标、两份材料与两条讨论：候选覆盖四类来源，范围条件各有放行与拒绝。
Future<_Corpus> _seed(RawDatabase db) async {
  final tasks = TaskRepository(db);
  final materials = MaterialRepository(db);
  final conversations = ConversationRepository(db);
  final questions = QuestionRepository(db);
  final attempts = AttemptRepository(db);

  final goalA = await tasks.createGoal(title: '概率论期末');
  final goalB = await tasks.createGoal(title: '线性代数作业');
  final materialA = await materials.create(
    title: '概率论讲义',
    kind: MaterialSourceKind.pdf,
    goalId: goalA,
  );
  for (var pageNo = 1; pageNo <= 20; pageNo++) {
    await materials.addPage(
      materialId: materialA,
      pageNo: pageNo,
      content: '第 $pageNo 页：孤立系统的熵不会减少，熵是状态函数。',
    );
  }
  final materialB = await materials.create(
    title: '线性代数讲义',
    kind: MaterialSourceKind.pdf,
    goalId: goalB,
  );
  await materials.addPage(
    materialId: materialB,
    pageNo: 1,
    content: '矩阵的秩是线性无关的列数，与熵无关。',
  );

  final conversationA = await conversations.create(title: '熵与时间');
  await conversations.setGoal(conversationA, goalA);
  for (var index = 0; index < 20; index++) {
    await conversations.append(
      conversationA,
      role: MessageRole.user,
      content: '熵增与时间箭头 $index',
    );
  }
  final questionA = await questions.create(
    goalId: goalA,
    conversationId: conversationA,
    stem: '关于熵的条件概率推导是什么？',
  );
  final attempt = await attempts.ensureOpen(questionA);
  await attempts.submit(
    attempt.id,
    answerText: '先求 P(A|B)=P(AB)/P(B)，熵的结论是 0.4。',
    isCorrect: true,
  );

  final conversationB = await conversations.create(title: '矩阵与熵');
  await conversations.setGoal(conversationB, goalB);
  await conversations.append(
    conversationB,
    role: MessageRole.user,
    content: '矩阵的秩与熵没有关系。',
  );

  return _Corpus(
    goalA: goalA,
    goalB: goalB,
    materialA: materialA,
    conversationA: conversationA,
    conversationB: conversationB,
  );
}

/// 从字面命中取一批候选：四类来源都有，标识与来源版本都与业务库一致。
Future<List<EvidenceHit>> _candidates(EvidenceRepository repository) async {
  final hits = await repository.literal(
    '熵',
    scope: const EvidenceScope.userAll(),
    limitPerKind: 100,
  );
  final seen = <String>{};
  return [
    for (final hit in hits)
      if (seen.add(hit.identity)) hit,
  ];
}

/// 逐条核对的旧做法：一次读当前行、一次判范围，按候选顺序截到 [limit] 条。
Future<({List<String> identities, int rejected})> _perHitVerification(
  EvidenceRepository repository,
  List<EvidenceHit> candidates,
  EvidenceScope scope,
  int limit,
) async {
  final identities = <String>[];
  var rejected = 0;
  for (final candidate in candidates) {
    final fresh = await repository.current(candidate);
    if (fresh == null ||
        fresh.sourceVersion != candidate.sourceVersion ||
        !await repository.inScope(fresh, scope)) {
      rejected++;
      continue;
    }
    identities.add(candidate.identity);
    if (identities.length >= limit) break;
  }
  return (identities: identities, rejected: rejected);
}

void main() {
  test('批量核对与逐条核对给出同一份结果', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final repository = EvidenceRepository(db);
    final candidates = await _candidates(repository);
    expect(candidates.length, greaterThanOrEqualTo(40));

    final scopes = <EvidenceScope>[
      const EvidenceScope.userAll(),
      EvidenceScope.userGoal(corpus.goalA),
      EvidenceScope.userGoal(corpus.goalB),
      EvidenceScope.userMaterial(corpus.materialA),
      EvidenceScope.answer(),
      EvidenceScope.answer(goalId: corpus.goalA),
      EvidenceScope.answer(conversationId: corpus.conversationA),
      EvidenceScope.answer(
        broughtIdentities: {EvidenceId.materialPage(corpus.materialA, 3).value},
      ),
      EvidenceScope.answer(
        goalId: corpus.goalB,
        broughtIdentities: {'message/unknown'},
      ),
    ];
    for (final scope in scopes) {
      for (final limit in [1, 3, candidates.length]) {
        final expected = await _perHitVerification(
          repository,
          candidates,
          scope,
          limit,
        );
        final actual = await repository.verify(
          candidates,
          scope: scope,
          limit: limit,
        );
        final reason = '${scope.origin.value}/${scope.kind.value}/limit $limit';
        expect(
          actual.hits.map((hit) => hit.identity).toList(),
          expected.identities,
          reason: reason,
        );
        expect(actual.rejected, expected.rejected, reason: reason);
      }
    }
  });

  test('更正、删除与改归属之后，批量核对与逐条核对仍一致', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final repository = EvidenceRepository(db);
    final candidates = await _candidates(repository);
    // 这两条候选改动之后应当被核对排除：一页正文换过版本，一条消息已经删除。
    final corrected = EvidenceId.materialPage(corpus.materialA, 1).value;
    final removed = candidates
        .firstWhere(
          (hit) => hit.kind == EvidenceKind.message && hit.text == '熵增与时间箭头 0',
        )
        .identity;
    expect(candidates.map((hit) => hit.identity), contains(corrected));

    // 改一页正文：这一页的版本过期，候选不再成立。
    await updateRow(
      db,
      'material_page',
      {'content': '熵的另一种表述。', 'updated_at': '2026-11-30 09:00:00'},
      where: 'material_id = ? AND page_no = ?',
      whereArgs: [corpus.materialA, 1],
    );
    // 删一条消息：这一条记录已经不在。
    await deleteRows(db, 'message', where: "content = '熵增与时间箭头 0'");
    // 改一条讨论的归属：目标范围因此不再放行这条讨论里的来源。
    await ConversationRepository(db).setGoal(corpus.conversationB, null);

    final scopes = <EvidenceScope>[
      const EvidenceScope.userAll(),
      EvidenceScope.userGoal(corpus.goalB),
      EvidenceScope.answer(goalId: corpus.goalA),
    ];
    for (final scope in scopes) {
      final expected = await _perHitVerification(
        repository,
        candidates,
        scope,
        candidates.length,
      );
      final actual = await repository.verify(
        candidates,
        scope: scope,
        limit: candidates.length,
      );
      expect(
        actual.hits.map((hit) => hit.identity).toList(),
        expected.identities,
      );
      expect(actual.rejected, expected.rejected);
    }
    final current = await repository.verify(
      candidates,
      scope: const EvidenceScope.userAll(),
      limit: candidates.length,
    );
    expect(current.hits.map((hit) => hit.identity), isNot(contains(corrected)));
    expect(current.hits.map((hit) => hit.identity), isNot(contains(removed)));
  });

  test('核对查询次数按来源种类计数，不随候选条数增长', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final counting = _CountingDatabase(db);
    final repository = EvidenceRepository(counting);
    final candidates = await _candidates(repository);
    expect(candidates.length, greaterThanOrEqualTo(40));

    counting.queries = 0;
    final whole = await repository.verify(
      candidates,
      scope: const EvidenceScope.userAll(),
      limit: candidates.length,
    );
    expect(whole.hits, hasLength(candidates.length));
    // 四类来源各一次读取，范围一次判断，与候选条数无关。
    expect(counting.queries, lessThanOrEqualTo(8));

    counting.queries = 0;
    await repository.verify(
      candidates.take(10).toList(),
      scope: EvidenceScope.userGoal(corpus.goalA),
      limit: 10,
    );
    expect(counting.queries, lessThanOrEqualTo(8));

    // 逐条核对十条候选已经要二十次查询，成批核对一整批也到不了这个数。
    counting.queries = 0;
    for (final candidate in candidates.take(10)) {
      final fresh = await repository.current(candidate);
      if (fresh != null) {
        await repository.inScope(fresh, const EvidenceScope.userAll());
      }
    }
    expect(counting.queries, 20);
  });

  test('材料页按页主键取证：写入主键与纯函数一致，核对读回材料编号与页码', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final repository = EvidenceRepository(db);

    // 写入的材料页主键与纯函数推出的一致：页面、投影与索引共用同一种算法。
    final pageId = materialPageId(corpus.materialA, 3);
    final rows = await db.rawQuery(
      'SELECT id, material_id, page_no FROM material_page WHERE id = ?',
      [pageId],
    );
    expect(rows, hasLength(1));
    expect(rows.single['material_id'], corpus.materialA);
    expect(rows.single['page_no'], 3);

    // 字面命中按页主键标识，读回的定位仍是展示用的材料编号与页码。
    final hits = await repository.literal(
      '熵',
      scope: const EvidenceScope.userAll(),
      limitPerKind: 100,
    );
    final hit = hits.firstWhere(
      (hit) =>
          hit.kind == EvidenceKind.materialPage &&
          hit.identity == EvidenceId.page(pageId).value,
    );
    expect(hit.location.materialId, corpus.materialA);
    expect(hit.location.pageNo, 3);
    final current = await repository.current(hit);
    expect(current?.identity, hit.identity);
    expect(current?.location.pageNo, 3);

    // 本轮带入的来源只放行这一页：范围判定同样按页主键比较。
    final verified = await repository.verify(
      [hit],
      scope: EvidenceScope.answer(broughtIdentities: {hit.identity}),
      limit: 5,
    );
    expect(verified.hits.map((item) => item.identity), [hit.identity]);

    // 页被删除之后，按标识核对与按标识单读都返回空。
    await deleteRows(db, 'material_page', where: 'id = ?', whereArgs: [pageId]);
    expect(await repository.current(hit), isNull);
    expect(await repository.currentByIdentity(hit.identity), isNull);
  });
}
