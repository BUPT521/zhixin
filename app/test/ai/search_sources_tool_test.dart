import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/agent_tools.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/search_sources_tool.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/score.dart';

EvidenceHit _page(int pageNo, String content) {
  return EvidenceHit(
    kind: EvidenceKind.materialPage,
    identity: EvidenceId.materialPage('mat-1', pageNo).value,
    title: '《概率论讲义》第 $pageNo 页',
    snippet: content,
    matchedText: content,
    literal: false,
    score: Score.clamp(0.5),
    location: EvidenceLocation(materialId: 'mat-1', pageNo: pageNo),
    sourceVersion: 'v$pageNo',
    text: content,
  );
}

BuddyContext _context(
  SourceSearch? search, {
  List<EvidenceHit> evidence = const [],
  List<MaterialHit> materialHits = const [],
}) {
  return BuddyContext(
    now: DateTime(2026, 11, 12, 20),
    evidence: evidence,
    materialHits: materialHits,
    sourceSearch: search,
  );
}

Future<AgentToolResult> _invoke(
  BuddyTurnTools tools,
  String name,
  Map<String, Object?> arguments, {
  String id = 'call_1',
  int extraResultTokens = 0,
}) async {
  final budget = LlmRequestBudget(timeout: const Duration(seconds: 5));
  final calls = tools.registry.prepare([
    LlmToolCall(id: id, name: name, arguments: jsonEncode(arguments)),
  ], budget);
  final batch = await tools.registry.execute(
    calls,
    budget,
    extraResultTokens: extraResultTokens,
  );
  return batch.outcomes.single.result;
}

Future<List<Map<String, Object?>>> _run(
  BuddyTurnTools tools,
  String query, {
  String id = 'call_1',
}) async {
  final result = (await _invoke(tools, searchSourcesTool, {
    'query': query,
  }, id: id)).content;
  if (result is! Map) return const [];
  return [
    for (final item in (result['results'] as List? ?? const []))
      (item as Map).cast<String, Object?>(),
  ];
}

void main() {
  test('补搜讨论保留说话人和时间，缺失时不猜测，原话不混入说明', () async {
    EvidenceHit message(String id, String content, {MessageRole? role}) =>
        EvidenceHit(
          kind: EvidenceKind.message,
          identity: EvidenceId.message(id).value,
          title: '同一讨论',
          messageRole: role,
          createdAt: role == null ? null : DateTime.utc(2026, 12, 5),
          snippet: content,
          text: content,
          matchedText: content,
          literal: true,
          score: Score.one,
          location: EvidenceLocation(conversationId: 'c', messageId: id),
        );
    final tools = BuddyTurnTools(
      _context(
        (query, limit) async => [
          message('a', '我当时省略了条件。', role: MessageRole.user),
          message('b', '要补充非零条件。', role: MessageRole.assistant),
          message('c', '条件仍待核对。'),
        ],
      ),
    );
    final hits = await _run(tools, '条件');
    expect(hits.first['role'], 'user');
    expect(hits.first['created_at'], '2026-12-05T00:00:00.000Z');
    expect(hits.first['excerpt'], '我当时省略了条件。');
    expect(hits[1]['role'], 'assistant');
    expect(hits.last.containsKey('role'), isFalse);
    expect(hits.last.containsKey('created_at'), isFalse);
  });

  test('首轮证据不足时开放补搜，每次最多五条，摘录约两百字', () async {
    final hits = [
      for (var page = 1; page <= 7; page++)
        _page(page, '条件概率第 $page 页：${'推导过程。' * 60}'),
    ];
    var queries = <String>[];
    final tools = BuddyTurnTools(
      _context((query, limit) async {
        queries.add('$query/$limit');
        return hits;
      }),
    );
    expect(
      tools.registry.schemas.map((tool) => tool.name),
      contains(searchSourcesTool),
    );

    final first = await _run(tools, '条件概率 推导');
    expect(first, hasLength(5));
    expect(queries, ['条件概率 推导/5']);
    for (final item in first) {
      final excerpt = item['excerpt']! as String;
      expect(excerpt.runes.length, lessThanOrEqualTo(201));
      expect(item['source'], startsWith('material_page/'));
    }

    final reply = tools.finish('依据补搜到的条件概率定义回答。');
    expect(reply.providedSources, hasLength(5));
    expect(reply.providedSources.first.sourceVersion, isNotNull);
  });

  test('首轮命中后仍能多次补搜，长查询完整交给检索服务', () async {
    final queries = <String>[];
    final tools = BuddyTurnTools(
      _context((query, limit) async {
        queries.add(query);
        return [_page(queries.length + 1, query)];
      }, evidence: [_page(1, '定义')]),
    );
    final terms = ['定义', '推导', '例题' * 120];
    for (final term in terms) {
      expect(await _run(tools, term), hasLength(1));
    }
    expect(queries, terms);
  });

  test('补搜与材料读取共用四万八千字的读取预算', () async {
    final budget = AgentReadBudget(250);
    final long = '条' * 400;
    final tools = BuddyTurnTools(
      _context((query, limit) async => [_page(1, long), _page(2, long)]),
    );
    // 换成可以观察剩余量的同一份预算：直接构造工具，复用公开构造入口。
    final reader = searchSourcesReader(
      (query, limit) async => [_page(1, long), _page(2, long)],
      budget: budget,
      providedSources: [],
      pages: {},
    );
    final registry = AgentToolSet([reader]);
    final request = LlmRequestBudget(timeout: const Duration(seconds: 5));
    final prepared = registry.prepare([
      LlmToolCall(
        id: 'd',
        name: searchSourcesTool,
        arguments: '{"query":"条件概率"}',
      ),
    ], request);
    final batch = await registry.execute(
      prepared,
      request,
      extraResultTokens: 0,
    );
    final result = batch.outcomes.single.result.content as Map;
    expect((result['results'] as List), hasLength(1));
    expect(budget.remaining, 49);
    expect(tools.registry.schemas, isNotEmpty);

    final emptyBudget = AgentReadBudget(0);
    final blocked = searchSourcesReader(
      (query, limit) async => [_page(1, long)],
      budget: emptyBudget,
      providedSources: [],
      pages: {},
    );
    final blockedRegistry = AgentToolSet([blocked]);
    final blockedCalls = blockedRegistry.prepare([
      LlmToolCall(
        id: 'e',
        name: searchSourcesTool,
        arguments: '{"query":"条件概率"}',
      ),
    ], request);
    final blockedBatch = await blockedRegistry.execute(
      blockedCalls,
      request,
      extraResultTokens: 0,
    );
    expect(blockedBatch.outcomes.single.result.errorCode, 'read_limit');
  });

  test('长页补搜围绕命中位置截取摘录，偏移可以直接继续读取原文', () async {
    const definition = '条件概率的定义：在事件 B 发生的条件下，事件 A 发生的概率记作 P(A|B)。';
    final content = '${'无关的前文内容。' * 225}$definition${'后续内容。' * 120}';
    final tools = BuddyTurnTools(
      _context((query, limit) async => [_page(1, content)]),
    );

    final result = await _invoke(tools, searchSourcesTool, {
      'query': '条件概率 定义',
    });
    expect(result.madeProgress, isTrue);
    final item = ((result.content as Map)['results'] as List).single as Map;
    expect(item['excerpt'], contains('条件概率的定义'));
    expect(item['offset'], greaterThan(0));
    expect(
      item['end_offset'],
      (item['offset'] as int) + 200,
      reason: '偏移按 Unicode 字符计数，与摘录正文范围一致',
    );
    expect(item['material_id'], 'mat-1');
    expect(item['page_no'], 1);

    final read = await _invoke(
      tools,
      readMaterialPageTool,
      {
        'material_id': item['material_id']! as String,
        'page_no': item['page_no']! as int,
        'offset': item['offset']! as int,
      },
      id: 'call_2',
      extraResultTokens: 500,
    );
    expect(read.errorCode, isNull);
    expect((read.content as Map)['content'], contains('条件概率的定义'));
  });

  test('重复补搜同一段降级为 unchanged，换词命中同页另一段才继续推进', () async {
    final content =
        '${'无关前文。' * 300}条件概率的定义在第一段。${'过渡内容。' * 120}'
        '贝叶斯公式给出后验概率。${'结尾。' * 80}';
    final tools = BuddyTurnTools(
      _context((query, limit) async => [_page(1, content)]),
    );

    final first = await _invoke(tools, searchSourcesTool, {'query': '条件概率'});
    expect(first.madeProgress, isTrue);
    final repeated = await _invoke(tools, searchSourcesTool, {
      'query': '条件概率',
    }, id: 'call_2');
    expect(repeated.madeProgress, isFalse);
    expect(repeated.errorCode, isNull);
    expect(repeated.content, contains('已经返回过'));

    final another = await _invoke(tools, searchSourcesTool, {
      'query': '贝叶斯公式 后验概率',
    }, id: 'call_3');
    expect(another.madeProgress, isTrue);
    final item = ((another.content as Map)['results'] as List).single as Map;
    expect(item['excerpt'], contains('贝叶斯公式'));
  });

  test('补搜到的材料页直接用来源标题，不从展示文案反解', () async {
    // Word 材料的展示文案是“《标题》片段”，没有“第 N 页”，反解会丢标题。
    const content = '条件概率的切片。';
    final hit = EvidenceHit(
      kind: EvidenceKind.materialPage,
      identity: EvidenceId.materialPage('mat-1', 1).value,
      title: '《概率论讲义》片段',
      snippet: content,
      matchedText: content,
      literal: false,
      score: Score.clamp(0.5),
      location: const EvidenceLocation(materialId: 'mat-1', pageNo: 1),
      sourceVersion: 'v1',
      materialTitle: '概率论讲义',
      text: content,
    );
    final tools = BuddyTurnTools(_context((query, limit) async => [hit]));
    await _run(tools, '条件概率');

    final reply = tools.finish('依据补搜到的材料回答。');
    expect(reply.providedSources.single.materialTitle, '概率论讲义');
  });

  test('同一材料页被多次补搜命中时 providedSources 按 pageKey 去重', () async {
    final content =
        '${'无关前文。' * 300}条件概率的定义在第一段。${'过渡内容。' * 120}'
        '贝叶斯公式给出后验概率。${'结尾。' * 80}';
    final tools = BuddyTurnTools(
      _context((query, limit) async => [_page(1, content)]),
    );
    await _run(tools, '条件概率');
    await _run(tools, '贝叶斯公式 后验概率', id: 'call_2');

    final reply = tools.finish('依据两段摘录回答。');
    expect(reply.providedSources.map((source) => source.pageKey), [
      ('mat-1', 1),
    ]);
  });

  test('search_sources 拒绝未声明的参数', () async {
    final tools = BuddyTurnTools(_context((query, limit) async => const []));
    final result = await _invoke(tools, searchSourcesTool, {
      'query': '条件概率',
      'extra': 1,
    });
    expect(result.errorCode, 'invalid_args');
    expect(result.content, '不支持参数 extra');
  });

  test('补搜取决于检索服务是否可用', () {
    final hit = _page(1, '条件概率的定义。');
    expect(
      BuddyTurnTools(_context(null)).registry.schemas.map((tool) => tool.name),
      isNot(contains(searchSourcesTool)),
    );
    expect(
      BuddyTurnTools(_context((q, l) async => [hit], evidence: [hit]))
          .registry
          .schemas
          .map((tool) => tool.name),
      contains(searchSourcesTool),
    );
    expect(
      BuddyTurnTools(
        _context(
          (q, l) async => [hit],
          materialHits: [
            const MaterialHit(
              materialId: 'mat-1',
              materialTitle: '概率论讲义',
              pageNo: 1,
              content: '条件概率的定义。',
            ),
          ],
        ),
      ).registry.schemas.map((tool) => tool.name),
      contains(searchSourcesTool),
    );
  });
}
