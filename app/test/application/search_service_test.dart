import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/application/request_gate.dart';
import 'package:zhixin/application/search_service.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';

import '../support/memory_vector_index.dart';
import '../support/direct_vector_store.dart';

import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/rules/search_terms.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/score.dart';
import 'package:zhixin/domain/models/search.dart';

import '../support/test_db.dart';

import 'package:zhixin/data/db/sql.dart';

List<EvidenceHit> _hits(PagedResult<SearchEntry> results) => [
  for (final entry in results.items) ...entry.hits,
];

EvidenceHit _singleHit(PagedResult<SearchEntry> results, EvidenceKind kind) =>
    _hits(results).singleWhere((hit) => hit.kind == kind);

String _conversationKey(String id) => 'conversation/$id';

Iterable<int?> _materialPages(PagedResult<SearchEntry> results) =>
    _hits(results)
        .where((hit) => hit.kind == EvidenceKind.materialPage)
        .map((hit) => hit.location.pageNo);

/// 关键词与语义候选都从索引取；测试用纯文本集合，种子数据写入后刷新一次。
SearchIndexService _textIndex(EvidenceRepository repository) =>
    SearchIndexService(
      repository: repository,
      indexPath: '',
      storeOpener: (_) async =>
          DirectVectorStore(MemoryVectorIndex(textOnlyModelSpec)),
    );

void main() {
  test('记录检索覆盖全部目标的讨论、题目与材料', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final materials = MaterialRepository(db);
    final repository = EvidenceRepository(db);
    final semantic = _textIndex(repository);
    final tasks = TaskRepository(db);
    final search = SearchService(
      evidence: EvidenceService(repository: repository, index: semantic),
    );

    final goalA = await tasks.createGoal(title: '概率论期末');
    final goalB = await tasks.createGoal(title: '线性代数作业');

    final probability = await conversations.create(title: '条件概率讨论');
    await conversations.setGoal(probability, goalA);
    await conversations.append(
      probability,
      role: MessageRole.user,
      content: '条件概率和独立性有什么区别',
    );
    final linear = await conversations.create(title: '矩阵的秩');
    await conversations.setGoal(linear, goalB);
    await conversations.append(
      linear,
      role: MessageRole.user,
      content: '矩阵的秩怎么求',
    );

    final question = await conversations.create(title: '第 3 章第 8 题');
    await conversations.append(
      question,
      role: MessageRole.user,
      content: '条件概率习题：求 P(A|B)',
    );
    final questionId = await questions.create(
      conversationId: question,
      stem: '条件概率习题：求 P(A|B)',
    );
    await attempts.ensureOpen(questionId);

    final material = await materials.create(
      title: '线性代数讲义',
      kind: MaterialSourceKind.pdf,
      goalId: goalB,
    );
    await materials.addPage(
      materialId: material,
      pageNo: 3,
      content: '矩阵的秩是线性无关行向量的最大个数。',
    );

    await semantic.refresh();

    // 用户主动检索不按目标过滤，两个目标的记录都能找到。
    final probabilityResults = await _searchAll(search, '条件概率');
    expect(
      probabilityResults.items.map((entry) => entry.key),
      containsAll([_conversationKey(probability), _conversationKey(question)]),
    );
    expect(
      _singleHit(
        probabilityResults,
        EvidenceKind.question,
      ).location.conversationId,
      question,
    );
    expect(
      _hits(probabilityResults)
          .any((hit) => hit.kind == EvidenceKind.materialPage),
      isFalse,
    );

    final linearResults = await _searchAll(search, '矩阵');
    expect(
      _singleHit(linearResults, EvidenceKind.message).location.conversationId,
      linear,
    );
    final linearMaterial = _singleHit(linearResults, EvidenceKind.materialPage);
    expect(linearMaterial.location.materialId, material);
    expect(linearMaterial.title, contains('线性代数讲义'));

    final rankResults = await _searchAll(search, '线性无关');
    final rankMaterial = _singleHit(rankResults, EvidenceKind.materialPage);
    expect(rankMaterial.location.materialId, material);
    expect(rankMaterial.location.pageNo, 3);

    // 整句提问也要能按其中的词找到材料页，而不是整句一起匹配。
    final natural = await _searchAll(search, '矩阵的秩是怎么定义的');
    final naturalMaterial = _singleHit(natural, EvidenceKind.materialPage);
    expect(naturalMaterial.location.materialId, material);
    expect(naturalMaterial.location.pageNo, 3);

    // 单字术语也要能检索；结果仍由记录条数决定，不再被长度门槛挡掉。
    final single = await _searchAll(search, '秩');
    expect(
      _singleHit(single, EvidenceKind.materialPage).location.materialId,
      material,
    );
  });

  test('检索关键词不再按固定个数截断', () {
    final terms = searchTerms('矩阵 行列式 特征值 特征向量 线性空间 维数 秩数 基础 向量 空间');

    expect(terms, hasLength(10));
    expect(terms.last, '空间');
  });

  test('原话与解释分别保留说话人、位置和时间，不借用讨论末尾的内容', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var now = DateTime.utc(2026, 6, 18, 9);
    final conversations = ConversationRepository(db, clock: () => now);
    final repository = EvidenceRepository(db);
    final search = SearchService(
      evidence: EvidenceService(repository: repository),
    );
    final id = await conversations.create();
    final original = await conversations.append(
      id,
      role: MessageRole.user,
      content: '我当时认为互斥的事件一定不独立。',
    );
    now = now.add(const Duration(minutes: 5));
    final explanation = await conversations.append(
      id,
      role: MessageRole.assistant,
      content: '这里还需要两个事件的概率都大于零。',
    );
    now = now.add(const Duration(days: 3));
    await conversations.append(id, role: MessageRole.user, content: '明白了。');
    for (final (word, message) in [
      ('一定不独立', original),
      ('都大于零', explanation),
    ]) {
      final page = await search.searchGroupPage(
        word,
        kind: RecordSearchKind.discussion,
      );
      final hit = page.items.single.hits.single;
      expect(hit.snippet, message.content);
      expect(hit.location.conversationId, id);
      expect(hit.location.messageId, message.id);
      expect(hit.messageRole, message.role);
      expect(hit.createdAt, message.createdAt);
      final checked = await repository.currentByIdentity(hit.identity);
      expect(checked?.copyWith(semantic: true).messageRole, message.role);
    }
    await conversations.deleteMessage(original.id);
    expect(
      (await search.searchGroupPage(
        '一定不独立',
        kind: RecordSearchKind.discussion,
      )).items,
      isEmpty,
    );
    expect(
      await repository.currentByIdentity('message/${original.id}'),
      isNull,
    );
  });

  test('完整问句排在另一人的关键词原话前面，引号和只含部分关键词的消息不补配', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repo = ConversationRepository(db);
    final repository = EvidenceRepository(db);
    final index = _textIndex(repository);
    addTearDown(index.close);
    final search = SearchService(
      evidence: EvidenceService(repository: repository, index: index),
    );
    const query = '互斥和独立有什么区别？';
    final id = await repo.create();
    final mine = await repo.append(
      id,
      role: MessageRole.user,
      content: '我知道独立的定义，互斥是什么意思？',
    );
    final exact = await repo.append(
      id,
      role: MessageRole.assistant,
      content: '先想一想，$query',
    );
    for (final text in ['先看互斥的例子。', '这里满足独立的定义。']) {
      await repo.append(id, role: MessageRole.user, content: text);
    }
    expect((await index.refresh()).failure, IndexFailure.none);
    Future<SearchEntry> find(String text) async =>
        (await search.searchGroupPage(
          text,
          kind: RecordSearchKind.discussion,
        )).items.single;
    final result = await find(query);
    expect(result.hits.first.location.messageId, exact.id);
    expect(result.hits.first.literal, isTrue);
    expect(result.otherSpeaker?.location.messageId, mine.id);
    expect(result.otherSpeaker?.literal, isFalse);
    expect((await find('“$query”')).hits.single.location.messageId, exact.id);

    // 旧索引可能仍命中这句话。两条分别提到一个词的消息不能拼成另一人的原话。
    await repo.deleteMessage(mine.id);
    expect((await find(query)).hits.single.location.messageId, exact.id);
  });

  test('讨论标题只在用户查找范围内命中，标题和正文同时命中仍定位消息', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final tasks = TaskRepository(db);
    final tag = await tasks.createGoal(title: '测度论');
    final material = await MaterialRepository(db).create(title: '第三讲');
    final repository = EvidenceRepository(db);
    final search = SearchService(
      evidence: EvidenceService(repository: repository),
    );
    final titleOnly = await conversations.create(
      title: '例 3-2 的推广 A*B',
      goalId: tag,
      materialId: material,
    );
    final msg = await conversations.append(
      titleOnly,
      role: MessageRole.user,
      content: '原题怎样推导？',
    );
    final both = await conversations.create(title: '例 3-2');
    final also = await conversations.append(
      both,
      role: MessageRole.assistant,
      content: '例 3-2 用反证法。',
    );
    final close = await conversations.create(title: '例 3-20 ACB');
    await conversations.append(close, role: MessageRole.user, content: '另一道题');
    await conversations.create(title: '例 3-2 空讨论');
    final all = await search.searchGroupPage(
      '例 3-2',
      kind: RecordSearchKind.discussion,
      countAll: true,
    );
    expect(all.total, 2);
    expect(all.items.first.hits.single.location.messageId, also.id);
    expect(all.items.last.hits, isEmpty);
    expect(all.items.last.titleMatch?.id, titleOnly);
    final escaped = await repository.discussionTitles(
      'a*b',
      scope: const EvidenceScope.userAll(),
      limit: 10,
    );
    expect(escaped.single.id, titleOnly);
    final related = (await repository.currentByIdentity('message/${msg.id}'))!;
    final fused = await search.searchGroupPage(
      '例 3-2',
      kind: RecordSearchKind.discussion,
      semanticHits: [related.copyWith(semantic: true, literal: false)],
    );
    expect(fused.total, 2);
    expect(fused.items.first.hits.single.location.messageId, also.id);
    expect(fused.items.last.titleMatch?.id, titleOnly);
    expect(fused.items.last.hits, isEmpty);
    for (final scope in [
      EvidenceScope.userGoal(tag),
      EvidenceScope.userMaterial(material),
    ]) {
      final selected = await search.searchGroupPage(
        '例 3-2',
        kind: RecordSearchKind.discussion,
        scope: scope,
      );
      expect(selected.items.single.titleMatch?.id, titleOnly);
    }
    final excluded = await repository.discussionTitles(
      '例 3-2',
      scope: EvidenceScope.answer(conversationId: titleOnly),
      limit: 10,
    );
    expect(excluded, isEmpty);
    final selected = EvidenceScope.userGoal(tag);
    final original = (await search.searchGroupPage(
      '原题怎样推导',
      kind: RecordSearchKind.discussion,
      scope: selected,
    )).items.single.hits.single;
    expect(await search.isCurrent(original, scope: selected), isTrue);
    await conversations.setGoal(titleOnly, null);
    expect(await search.isCurrent(original, scope: selected), isFalse);
    expect(
      await search.isCurrent(original, scope: const EvidenceScope.userAll()),
      isTrue,
    );
    await conversations.deleteMessage(msg.id);
    await conversations.delete(both);
    expect(
      (await search.searchGroupPage(
        '例 3-2',
        kind: RecordSearchKind.discussion,
      )).items,
      isEmpty,
    );
  });

  test('长讨论占满首批候选时，先找出更早的原话，再列仅按标题找到的讨论', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final search = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );
    final old = await conversations.create(title: '当时的问题');
    await conversations.append(
      old,
      role: MessageRole.user,
      content: '条件概率怎么算？',
    );
    final recent = await conversations.create(title: '最近的例子');
    final stamp = formatDateTime(DateTime(2026, 12, 20));
    await db.transaction((txn) async {
      for (var n = 1; n <= 801; n++) {
        await insertRow(txn, 'message', {
          'id': 'recent-$n',
          'conversation_id': recent,
          'role': 'user',
          'content': '条件概率第 $n 例。',
          'created_at': stamp,
          'updated_at': stamp,
        });
      }
    });
    for (final title in ['条件概率 第一课', '条件概率 第二课']) {
      final id = await conversations.create(title: title);
      await conversations.append(id, role: MessageRole.user, content: '读教材。');
    }
    Future<PagedResult<SearchEntry>> read(int offset) => search.searchGroupPage(
      '条件概率',
      kind: RecordSearchKind.discussion,
      pageSize: 2,
      offset: offset,
    );
    final first = await read(0);
    expect(
      first.items.map((item) => item.key),
      unorderedEquals([_conversationKey(old), _conversationKey(recent)]),
    );
    expect(first.hasMore, isTrue);
    final second = await read(first.nextOffset);
    expect(second.items, hasLength(2));
    expect(second.items.every((entry) => entry.titleMatch != null), isTrue);
    expect(second.hasMore, isFalse);
  });

  test('记录检索返回全部命中的讨论与材料页，不再每组只取六条', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final materials = MaterialRepository(db);
    final search = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );

    for (var index = 0; index < 8; index++) {
      final conversation = await conversations.create(title: '矩阵讨论 $index');
      await conversations.append(
        conversation,
        role: MessageRole.user,
        content: '矩阵的第 $index 个问题怎么算',
      );
    }
    final material = await materials.create(title: '矩阵讲义');
    for (var page = 1; page <= 8; page++) {
      await materials.addPage(
        materialId: material,
        pageNo: page,
        content: '第 $page 页讲矩阵的运算。',
      );
    }

    final results = await _searchAll(search, '矩阵');

    expect(
      _hits(results).where((hit) => hit.kind == EvidenceKind.message),
      hasLength(8),
    );
    expect(
      _hits(results).where((hit) => hit.kind == EvidenceKind.materialPage),
      hasLength(8),
    );
  });

  test('同类命中超过四十条时分页在去重之后进行，最早一条可达', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final search = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );
    final base = DateTime(2026, 10, 1);
    final ids = <String>[];
    for (var index = 0; index < 60; index++) {
      final conversation = await conversations.create(title: '矩阵讨论 $index');
      ids.add(conversation);
      await conversations.append(
        conversation,
        role: MessageRole.user,
        content: '矩阵的第 $index 个问题怎么算',
      );
      final at = formatDateTime(base.add(Duration(minutes: index)));
      await updateRow(
        db,
        'message',
        {'created_at': at},
        where: 'conversation_id = ?',
        whereArgs: [conversation],
      );
      await updateRow(
        db,
        'conversation',
        {'created_at': at, 'updated_at': at},
        where: 'id = ?',
        whereArgs: [conversation],
      );
    }

    final first = await search.searchPage('矩阵', pageSize: 20);
    expect(first.items, hasLength(20));
    expect(first.hasMore, isTrue);
    expect(first.nextOffset, 20);

    final second = await search.searchPage(
      '矩阵',
      offset: first.nextOffset,
      pageSize: 20,
    );
    final third = await search.searchPage(
      '矩阵',
      offset: second.nextOffset,
      pageSize: 20,
    );
    expect(third.items, hasLength(20));
    expect(third.hasMore, isFalse);

    final reached = {
      for (final results in [first, second, third])
        for (final entry in results.items)
          for (final hit in entry.hits) hit.location.conversationId,
    };
    expect(reached, hasLength(60));
    expect(reached, contains(ids.first), reason: '按时间倒序排列时最早一条在最后一页，也必须能翻到');

    // 同一批候选分页取到的记录，和不分页时一致。
    final all = await _searchAll(search, '矩阵');
    expect(
      _hits(all).where((hit) => hit.kind == EvidenceKind.message),
      hasLength(60),
    );
  });

  test('较早但更相关的记录排在新记录之前', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final repository = EvidenceRepository(db);
    final semantic = _textIndex(repository);
    final search = SearchService(
      evidence: EvidenceService(repository: repository, index: semantic),
    );
    final old = await conversations.create(title: '较早的矩阵讨论');
    await conversations.append(
      old,
      role: MessageRole.user,
      content: '矩阵与独立性需要同时核对，这里把两件事放在一起讲。',
    );
    await updateRow(
      db,
      'message',
      {'created_at': '2026-09-01 09:00:00'},
      where: 'conversation_id = ?',
      whereArgs: [old],
    );
    await updateRow(
      db,
      'conversation',
      {
        'created_at': '2026-09-01 09:00:00',
        'updated_at': '2026-09-01 09:00:00',
      },
      where: 'id = ?',
      whereArgs: [old],
    );
    for (var index = 0; index < 50; index++) {
      final conversation = await conversations.create(title: '新矩阵讨论 $index');
      await conversations.append(
        conversation,
        role: MessageRole.user,
        content: '矩阵的第 $index 个问题怎么算',
      );
      final at = formatDateTime(
        DateTime(2026, 10, 10).add(Duration(minutes: index)),
      );
      await updateRow(
        db,
        'message',
        {'created_at': at},
        where: 'conversation_id = ?',
        whereArgs: [conversation],
      );
      await updateRow(
        db,
        'conversation',
        {'created_at': at, 'updated_at': at},
        where: 'id = ?',
        whereArgs: [conversation],
      );
    }

    await semantic.refresh();
    final results = await search.searchPage('矩阵 独立性', pageSize: 20);
    expect(results.items.first.hits.first.location.conversationId, old);
  });

  test('用户查找按原样区分近似写法', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final materials = MaterialRepository(db);
    final material = await materials.create(title: '公式与题号');
    await materials.addPage(
      materialId: material,
      pageNo: 1,
      content: '例 3-2 求条件概率。',
    );
    await materials.addPage(
      materialId: material,
      pageNo: 2,
      content: '例 3-20 是另一道题。',
    );
    await materials.addPage(
      materialId: material,
      pageNo: 3,
      content: '函数写作 f(x)，读作 f 关于 x。',
    );
    await materials.addPage(
      materialId: material,
      pageNo: 4,
      content: '矩阵的第 b 列记作 a_b。',
    );
    await materials.addPage(
      materialId: material,
      pageNo: 5,
      content: '另一种记法 a_bc 不是同一回事。',
    );
    final search = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );

    final example = await _searchAll(search, '例 3-2');
    expect(_materialPages(example), contains(1));
    expect(_materialPages(example), isNot(contains(2)));

    final formula = await _searchAll(search, 'f(x)');
    expect(_materialPages(formula), contains(3));

    final underscore = await _searchAll(search, 'a_b');
    expect(_materialPages(underscore), contains(4));
    expect(_materialPages(underscore), isNot(contains(5)));
  });

  test('同一条学习记录的多条消息只占一页里的一个位置', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final search = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );
    final noisy = await conversations.create(title: '矩阵讨论');
    for (var index = 0; index < 3; index++) {
      await conversations.append(
        noisy,
        role: MessageRole.user,
        content: '矩阵的第 $index 个问题',
      );
    }
    final ids = <String>[noisy];
    for (var index = 0; index < 24; index++) {
      final conversation = await conversations.create(title: '其他矩阵 $index');
      ids.add(conversation);
      await conversations.append(
        conversation,
        role: MessageRole.user,
        content: '矩阵记录 $index',
      );
      await conversations.append(
        conversation,
        role: MessageRole.assistant,
        content: '矩阵回答 $index',
      );
      final at = formatDateTime(
        DateTime(2026, 10, 1).add(Duration(minutes: index)),
      );
      await updateRow(
        db,
        'message',
        {'created_at': at},
        where: 'conversation_id = ?',
        whereArgs: [conversation],
      );
      await updateRow(
        db,
        'conversation',
        {'created_at': at, 'updated_at': at},
        where: 'id = ?',
        whereArgs: [conversation],
      );
    }

    final first = await search.searchPage('矩阵', pageSize: 20);
    expect(first.items, hasLength(20));
    expect(
      first.items.where((entry) => entry.key == _conversationKey(noisy)).length,
      1,
      reason: '同一条记录只列出相关性最高的一条消息',
    );
    expect(first.hasMore, isTrue);

    final second = await search.searchPage(
      '矩阵',
      offset: first.nextOffset,
      pageSize: 20,
    );
    expect(second.items, hasLength(5));
    expect(second.hasMore, isFalse);
    final reached = {
      for (final results in [first, second])
        for (final entry in results.items)
          for (final hit in entry.hits) hit.location.conversationId,
    };
    expect(reached, hasLength(ids.length));
  });

  test('快速切换查询或筛选时只有最后一次请求生效', () {
    final gate = RequestGate();
    final first = gate.start();
    final second = gate.start();
    expect(gate.isCurrent(first), isFalse);
    expect(gate.isCurrent(second), isTrue);

    final third = gate.start();
    expect(gate.isCurrent(second), isFalse);
    expect(gate.isCurrent(third), isTrue);
  });

  test('带语义命中翻页不重不漏，翻到底时结束', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final search = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );
    final localIds = <String>[];
    for (var index = 0; index < 25; index++) {
      final id = await conversations.create(title: '矩阵记录 $index');
      localIds.add(id);
      await conversations.append(
        id,
        role: MessageRole.user,
        content: '矩阵记录 $index',
      );
    }
    final semanticIds = <String>[];
    for (var index = 0; index < 3; index++) {
      final id = await conversations.create(title: '语义记录 $index');
      semanticIds.add(id);
      await conversations.append(
        id,
        role: MessageRole.user,
        content: '线性无关 $index',
      );
    }
    final semanticHits = [
      for (var index = 0; index < semanticIds.length; index++)
        EvidenceHit(
          kind: EvidenceKind.message,
          identity: 'message/msg-${1000 + index}',
          title: '语义记录 $index',
          snippet: '线性无关 $index',
          matchedText: '线性无关 $index',
          literal: false,
          semantic: true,
          score: Score.clamp(0.5),
          location: EvidenceLocation(
            conversationId: semanticIds[index],
            messageId: 'msg-${1000 + index}',
          ),
        ),
    ];

    final pages = <PagedResult<SearchEntry>>[];
    var offset = 0;
    while (true) {
      final page = await search.searchPage(
        '矩阵',
        offset: offset,
        pageSize: 10,
        semanticHits: semanticHits,
      );
      pages.add(page);
      if (!page.hasMore) break;
      offset = page.nextOffset;
      expect(pages.length, lessThan(10));
    }

    final keys = [
      for (final page in pages)
        for (final entry in page.items) entry.key,
    ];
    expect(keys.toSet().length, keys.length, reason: '翻页不重复');
    expect(keys, hasLength(localIds.length + semanticIds.length));
    for (final id in [...localIds, ...semanticIds]) {
      expect(keys, contains(_conversationKey(id)));
    }
    expect(pages.length, 3);
    expect(pages.last.hasMore, isFalse);
    expect(
      [
        for (final page in pages)
          for (final entry in page.items) entry,
      ].any((entry) => entry.semanticRank != null),
      isTrue,
    );
  });

  test('接上下一页时按来源标识去重，已经显示过的记录不再出现', () {
    EvidenceHit hit(String id) => EvidenceHit(
      kind: EvidenceKind.message,
      identity: 'message/$id',
      title: '矩阵讨论',
      snippet: '矩阵记录 $id',
      matchedText: '矩阵记录 $id',
      literal: false,
      score: Score.clamp(0.5),
      location: EvidenceLocation(conversationId: id, messageId: 'msg-$id'),
    );
    SearchEntry entry(int id) => SearchEntry(
      key: _conversationKey('conv-$id'),
      hits: [hit('conv-$id')],
      localRank: id,
    );
    final first = PagedResult<SearchEntry>(
      items: [entry(1), entry(2)],
      hasMore: true,
      nextOffset: 2,
    );
    final next = PagedResult<SearchEntry>(
      items: [entry(2), entry(3)],
      nextOffset: 3,
    );

    // 去重由页面查找状态的 key 交给 append，已经显示过的记录不再重复追加。
    final merged = first.append(next, key: (entry) => entry.key);
    expect(merged.items.map((entry) => entry.key), [
      'conversation/conv-1',
      'conversation/conv-2',
      'conversation/conv-3',
    ]);
    expect(merged.hasMore, isFalse);
    expect(merged.nextOffset, 3);
  });
}

/// 用例要全部命中时把页大小放大，行为与原先不分页的 search 一致。
Future<PagedResult<SearchEntry>> _searchAll(
  SearchService service,
  String query, {
  EvidenceScope scope = const EvidenceScope.userAll(),
}) => service.searchPage(query, scope: scope, pageSize: 1000);
