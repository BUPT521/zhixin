import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/agent_tools.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/material_page_tool.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/score.dart';

/// 读原文的两个入口：补搜没有字面命中时按检索给出的偏移截取摘录；材料页只能
/// 在本轮已经检索出的页里分段读，同一段不会重复返回，读取共用一份字数预算。
void main() {
  const page = MaterialHit(
    materialId: 'mat-1',
    materialTitle: '概率论讲义',
    pageNo: 1,
    content: '条件概率的定义：在事件 B 发生的条件下，事件 A 发生的概率记作 P(A|B)。',
  );

  Future<AgentToolResult> readPage(
    AgentToolSet tools,
    Map<String, Object?> arguments, {
    int resultTokens = 2000,
  }) async {
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 2));
    final prepared = tools.prepare([
      LlmToolCall(
        id: 'call_1',
        name: readMaterialPageTool,
        arguments: jsonEncode(arguments),
      ),
    ], budget);
    final batch = await tools.execute(
      prepared,
      budget,
      extraResultTokens: resultTokens,
    );
    return batch.outcomes.single.result;
  }

  test('同一段原文再次读取时返回前一次的范围，不重复占用预算', () async {
    final readBudget = AgentReadBudget(1000);
    final tools = AgentToolSet([
      materialPageReader({page.pageKey: page}, readBudget: readBudget),
    ]);

    final first = await readPage(tools, {'material_id': 'mat-1', 'page_no': 1});
    expect(first.errorCode, isNull);
    final body = first.content as Map;
    expect(body['content'], page.content);
    expect(body['offset'], 0);
    expect(body['end_offset'], page.content.runes.length);
    expect(body['title'], '概率论讲义');
    expect(body['content_id'], startsWith('material:'));
    expect(readBudget.remaining, 1000 - page.content.runes.length);

    final repeated = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 1,
    });
    expect(repeated.errorCode, isNull);
    expect(repeated.madeProgress, isFalse);
    final repeatedBody = repeated.content as Map;
    expect(repeatedBody['note'], '这段原文已在本轮返回，请使用前一次结果');
    expect(repeatedBody['offset'], 0);
    expect(repeatedBody['end_offset'], page.content.runes.length);
    expect(readBudget.remaining, 1000 - page.content.runes.length);
  });

  test('位置超出这一页的长度时按没有原文报告，不在本轮结果里的页不可读', () async {
    final tools = AgentToolSet([
      materialPageReader({page.pageKey: page}),
    ]);

    final beyond = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 1,
      'offset': 500,
    });
    expect(beyond.errorCode, 'offset_out_of_range');
    expect(beyond.content, '该位置没有可读取的原文');

    final missing = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 2,
    });
    expect(missing.errorCode, 'page_unavailable');
    expect(missing.content, '这页材料不在本轮检索结果中');
  });

  test('读取预算用完时按上限拒绝，不返回空正文', () async {
    final tools = AgentToolSet([
      materialPageReader({page.pageKey: page}, readBudget: AgentReadBudget(0)),
    ]);
    final result = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 1,
    });
    expect(result.errorCode, 'read_limit');
    expect(result.content, '本轮材料读取已达上限，请根据已有内容回答');
  });

  test('结果里的固定字段就放不下时按上下文不足报告，不返回空正文', () async {
    // 标题本身很长、调用方给的额度又只剩包装开销时，一个字符也放不进去。
    final longTitle = MaterialHit(
      materialId: 'mat-1',
      materialTitle: '长' * 200,
      pageNo: 1,
      content: page.content,
    );
    final tools = AgentToolSet([
      materialPageReader({longTitle.pageKey: longTitle}),
    ]);
    final result = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 1,
    }, resultTokens: 0);
    expect(result.errorCode, 'context_limit');
    expect(result.content, '本轮上下文不足以继续读取，请根据已有材料回答');
  });

  test('已授权材料的邻页可通过 lookup 补读并登记进 providedSources，越权或非邻页拒绝', () async {
    final provided = <CitationSource>[];
    final readBudget = AgentReadBudget(1000);
    final neighbor = const MaterialHit(
      materialId: 'mat-1',
      materialTitle: '概率论讲义',
      pageNo: 2,
      content: '第 2 页的定理证明。',
    );
    var lookupCalls = 0;
    final tools = AgentToolSet([
      materialPageReader(
        {page.pageKey: page},
        readBudget: readBudget,
        providedSources: provided,
        pageLookup: (materialId, pageNo) async {
          lookupCalls++;
          if (materialId == 'mat-1' && pageNo == 2) return neighbor;
          return null;
        },
      ),
    ]);

    // 未授权的其他材料页不可读，也不会触发 lookup。
    final otherMaterial = await readPage(tools, {
      'material_id': 'mat-2',
      'page_no': 1,
    });
    expect(otherMaterial.errorCode, 'page_unavailable');
    expect(lookupCalls, 0);

    // 跳页（非邻页）不可读，也不会触发 lookup。
    final farPage = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 4,
    });
    expect(farPage.errorCode, 'page_unavailable');
    expect(lookupCalls, 0);

    // 邻页（第 2 页）可读，共享预算，并登记进 providedSources。
    final readNeighbor = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 2,
    });
    expect(readNeighbor.errorCode, isNull);
    expect(lookupCalls, 1);
    expect((readNeighbor.content as Map)['content'], neighbor.content);
    expect(provided.map((source) => source.pageKey), [('mat-1', 2)]);
    expect(readBudget.remaining, 1000 - neighbor.content.runes.length);

    // 已经补读到的第 2 页不会成为新的种子页，不能继续链式读取第 3 页。
    final chained = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 3,
    });
    expect(chained.errorCode, 'page_unavailable');
    expect(lookupCalls, 1);
  });

  test('read_material_page 拒绝非正页码和未声明参数', () async {
    final tools = AgentToolSet([
      materialPageReader({page.pageKey: page}),
    ]);
    final zeroPage = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 0,
    });
    expect(zeroPage.errorCode, 'invalid_args');
    expect(zeroPage.content, 'page_no 必须大于或等于 1');

    final unknownKey = await readPage(tools, {
      'material_id': 'mat-1',
      'page_no': 1,
      'extra': true,
    });
    expect(unknownKey.errorCode, 'invalid_args');
    expect(unknownKey.content, '不支持参数 extra');
  });

  test('search_sources 命中的新材料页可补读其相邻页，但仍不链式扩展两跳', () async {
    final page5 = EvidenceHit(
      kind: EvidenceKind.materialPage,
      identity: EvidenceId.materialPage('mat-1', 5).value,
      title: '《概率论讲义》第 5 页',
      snippet: '大数定律',
      matchedText: '大数定律',
      literal: false,
      score: Score.clamp(0.6),
      location: const EvidenceLocation(materialId: 'mat-1', pageNo: 5),
      sourceVersion: 'v5',
      materialTitle: '概率论讲义',
      text: '第 5 页：大数定律。',
    );
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 12, 20),
        materialHits: const [page],
        sourceSearch: (query, limit) async => [page5],
        materialPageLookup: (materialId, pageNo) async => MaterialHit(
          materialId: materialId,
          materialTitle: '概率论讲义',
          pageNo: pageNo,
          content: '第 $pageNo 页原文。',
        ),
      ),
    );
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 2));
    final searchCalls = tools.registry.prepare([
      LlmToolCall(
        id: 'search_1',
        name: searchSourcesTool,
        arguments: jsonEncode({'query': '大数定律'}),
      ),
    ], budget);
    await tools.registry.execute(searchCalls, budget, extraResultTokens: 2000);

    final page6 = await readPage(tools.registry, {
      'material_id': 'mat-1',
      'page_no': 6,
    });
    expect(page6.errorCode, isNull);
    final page7 = await readPage(tools.registry, {
      'material_id': 'mat-1',
      'page_no': 7,
    });
    expect(page7.errorCode, 'page_unavailable');
  });

  test('读取因预算上限或偏移越界失败时不登记 providedSources', () async {
    final provided = <CitationSource>[];
    final exhausted = AgentToolSet([
      materialPageReader(
        {page.pageKey: page},
        readBudget: AgentReadBudget(0),
        providedSources: provided,
      ),
    ]);
    final limitResult = await readPage(exhausted, {
      'material_id': 'mat-1',
      'page_no': 1,
    });
    expect(limitResult.errorCode, 'read_limit');
    expect(provided, isEmpty);

    final outOfRange = AgentToolSet([
      materialPageReader({page.pageKey: page}, providedSources: provided),
    ]);
    final rangeResult = await readPage(outOfRange, {
      'material_id': 'mat-1',
      'page_no': 1,
      'offset': 500,
    });
    expect(rangeResult.errorCode, 'offset_out_of_range');
    expect(provided, isEmpty);
  });

  test('补搜没有字面命中时按检索给出的偏移截取摘录', () async {
    // 语义命中只给出大致位置：查询词不在正文里，摘要也对不上，只剩位置可用。
    final content = '甲' * 300 + '乙' * 100;
    final hit = EvidenceHit(
      kind: EvidenceKind.materialPage,
      identity: EvidenceId.materialPage('mat-1', 1).value,
      title: '《概率论讲义》第 1 页',
      snippet: '',
      matchedText: '',
      literal: false,
      score: Score.clamp(0.5),
      location: const EvidenceLocation(
        materialId: 'mat-1',
        pageNo: 1,
        offset: 201,
      ),
      sourceVersion: 'v1',
      text: content,
    );
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 12, 20),
        sourceSearch: (query, limit) async => [hit],
      ),
    );
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 2));
    final prepared = tools.registry.prepare([
      LlmToolCall(
        id: 'call_1',
        name: searchSourcesTool,
        arguments: jsonEncode({'query': '不存在的词'}),
      ),
    ], budget);
    final batch = await tools.registry.execute(
      prepared,
      budget,
      extraResultTokens: 0,
    );
    final result = batch.outcomes.single.result;
    expect(result.errorCode, isNull);

    final item = ((result.content as Map)['results'] as List).single as Map;
    expect(item['offset'], 134, reason: '位置从 1 开始，换算成码位之后往前挪三分之一');
    expect(item['end_offset'], 334);
    expect(item['excerpt'], '…${'甲' * 166}${'乙' * 34}…');
    expect((item['excerpt']! as String).runes.length, 202, reason: '两端各一个省略号');
    expect(item['material_id'], 'mat-1');
    expect(item['page_no'], 1);
  });
}
