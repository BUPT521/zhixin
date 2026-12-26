import 'dart:math' as math;

import '../domain/models/buddy_protocol.dart';
import '../domain/models/evidence.dart';
import '../domain/models/material.dart';
import '../domain/rules/content_identity.dart';
import 'agent_tools.dart';
import 'llm_client.dart';
import 'llm_context_budget.dart';
import 'prompt_text.dart';
import 'search_sources_tool.dart';

const readMaterialPageTool = 'read_material_page';

/// 补读的材料页来自首轮检索、当前材料邻页或本轮补搜；补搜还没有返回材料页时
/// 也登记读取工具，模型看到补搜结果后可以继续分段读取原文。
bool canReadMaterial(BuddyContext context) =>
    context.additionalMaterialHits.isNotEmpty ||
    (context.attachedMaterials.isNotEmpty &&
        context.materialPageLookup != null) ||
    (context.material != null &&
        context.materialPage != null &&
        context.materialPageLookup != null) ||
    canSearchSources(context);

AgentTool materialPageReader(
  Map<(String, int), MaterialHit> pages, {
  AgentReadBudget? readBudget,
  List<CitationSource>? providedSources,
  MaterialPageLookup? pageLookup,
  Set<String> attachedMaterialIds = const {},
  Set<(String, int)>? seedKeys,
}) {
  final reader = _MaterialReader(
    pages,
    readBudget ?? AgentReadBudget(),
    providedSources: providedSources,
    pageLookup: pageLookup,
    attachedMaterialIds: attachedMaterialIds,
    seedKeys: seedKeys ?? pages.keys.toSet(),
  );
  return QueryTool(
    serialGroup: 'material_read',
    schema: LlmTool(
      name: readMaterialPageTool,
      description: PromptText.instance['tool.read_material_page'],
      parameters: {
        'type': 'object',
        'properties': {
          'material_id': {'type': 'string'},
          'page_no': {'type': 'integer', 'minimum': 1},
          'offset': {'type': 'integer', 'minimum': 0},
        },
        'required': ['material_id', 'page_no'],
        'additionalProperties': false,
      },
    ),
    execute: (args, resultTokens) {
      return reader.read(
        args['material_id'] as String,
        args['page_no'] as int,
        args['offset'] as int? ?? 0,
        resultTokens,
      );
    },
  );
}

typedef _ReadRange = ({String id, int start, int end, bool hasMore});

/// 读取本轮已检索出的材料页，或经 [pageLookup] 补读同材料的邻页并登记来源。
class _MaterialReader {
  _MaterialReader(
    Map<(String, int), MaterialHit> pages,
    this.budget, {
    this.providedSources,
    this.pageLookup,
    required this.attachedMaterialIds,
    required this._seedKeys,
  }) : _pages = pages;

  static const _chunkSize = 8000;
  final Map<(String, int), MaterialHit> _pages;

  /// 本轮初始授权或经补搜命中的页；邻页补读只围绕这些页展开，避免链式翻遍整本书。
  final Set<(String, int)> _seedKeys;
  final Set<String> attachedMaterialIds;
  final AgentReadBudget budget;
  final List<CitationSource>? providedSources;
  final MaterialPageLookup? pageLookup;
  final _reads = <(String, int), List<_ReadRange>>{};

  bool _isAdjacentAuthorized(String materialId, int pageNo) =>
      _seedKeys.contains((materialId, pageNo - 1)) ||
      _seedKeys.contains((materialId, pageNo + 1));

  void _recordProvided(MaterialHit hit) {
    final sources = providedSources;
    if (sources == null) return;
    if (sources.any((source) => source.pageKey == hit.pageKey)) return;
    sources.add(
      CitationSource(
        materialId: hit.materialId,
        pageNo: hit.pageNo,
        content: hit.content,
        materialTitle: hit.materialTitle,
      ),
    );
  }

  Future<AgentToolResult> read(
    String materialId,
    int pageNo,
    int offset,
    int resultTokens,
  ) async {
    final key = (materialId, pageNo);
    var hit = _pages[key];
    // 整份文件只在本轮显式带入时按页开放。每次重新读取，不能在用户删除
    // 文件或切换空间后继续返回首轮或补搜时留下的旧正文。
    if (attachedMaterialIds.contains(materialId) ||
        (hit == null && _isAdjacentAuthorized(materialId, pageNo))) {
      hit = pageNo < 1 ? null : await pageLookup?.call(materialId, pageNo);
      if (hit != null && hit.pageKey != key) hit = null;
    }
    if (hit == null) {
      return const AgentToolResult.error('page_unavailable', '这页材料不在本轮检索结果中');
    }
    final activeHit = hit;
    final reads = _reads.putIfAbsent(key, () => []);
    var size = math.min(_chunkSize, budget.remaining);
    var index = 0;
    for (; index < reads.length; index++) {
      final read = reads[index];
      if (offset < read.start) {
        size = math.min(size, read.start - offset);
        break;
      }
      if (offset < read.end) {
        return AgentToolResult.unchanged({
          'material_id': materialId,
          'page_no': pageNo,
          'offset': read.start,
          'end_offset': read.end,
          'content_id': read.id,
          'note': '这段原文已在本轮返回，请使用前一次结果',
          'next_offset': ?_nextUnreadOffset(
            reads,
            index + 1,
            read.end,
            read.hasMore,
          ),
        });
      }
    }
    if (budget.remaining == 0) {
      return const AgentToolResult.error('read_limit', '本轮材料读取已达上限，请根据已有内容回答');
    }

    final runes = activeHit.content.runes.skip(offset).take(size + 1).toList();
    if (runes.isEmpty) {
      return const AgentToolResult.error('offset_out_of_range', '该位置没有可读取的原文');
    }
    var count = math.min(size, runes.length);
    AgentToolResult resultFor(int length, String content, String id) {
      final end = offset + length;
      final hasMore = runes.length > length;
      return AgentToolResult({
        'material_id': materialId,
        'page_no': pageNo,
        'title': activeHit.materialTitle,
        'offset': offset,
        'end_offset': end,
        'content_id': id,
        'content': content,
        if (budget.remaining > length)
          'next_offset': ?_nextUnreadOffset(reads, index, end, hasMore),
        if (hasMore && budget.remaining == length)
          'note': '本轮材料读取已达上限，请根据已有内容回答',
      });
    }

    // 内容标识的长度固定，按完整回执估算容量，再登记实际返回的范围。
    final placeholder = 'material:${'0' * 64}';
    bool fits(int length) =>
        estimateLlmTextTokens(
          resultFor(
            length,
            String.fromCharCodes(runes.take(length)),
            placeholder,
          ).encoded,
        ) <=
        resultTokens;
    if (!fits(count)) {
      var low = 0;
      var high = count;
      while (low + 1 < high) {
        final middle = (low + high) ~/ 2;
        if (fits(middle)) {
          low = middle;
        } else {
          high = middle;
        }
      }
      count = low;
    }
    if (count == 0) {
      return const AgentToolResult.error(
        'context_limit',
        '本轮上下文不足以继续读取，请根据已有材料回答',
      );
    }
    final end = offset + count;
    final hasMore = runes.length > count;
    final content = String.fromCharCodes(runes.take(count));
    final id = contentId('material', [materialId, pageNo, offset, content]);
    final result = resultFor(count, content, id);
    reads.insert(index, (id: id, start: offset, end: end, hasMore: hasMore));
    budget.remaining -= count;
    // 已送出的摘录仍在请求历史中，补读时不能覆盖首份快照。
    if (!_pages.containsKey(key)) _pages[key] = activeHit;
    _recordProvided(activeHit);
    return result;
  }

  int? _nextUnreadOffset(
    List<_ReadRange> reads,
    int index,
    int end,
    bool hasMore,
  ) {
    if (budget.remaining == 0) return null;
    while (index < reads.length && reads[index].start == end) {
      final next = reads[index++];
      end = next.end;
      hasMore = next.hasMore;
    }
    return hasMore ? end : null;
  }
}
