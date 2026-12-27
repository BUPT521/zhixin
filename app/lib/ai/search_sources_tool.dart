import 'dart:math' as math;

import '../domain/models/buddy_protocol.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/evidence.dart';
import '../domain/models/material.dart';
import '../domain/rules/search_terms.dart';
import '../domain/rules/time_format.dart';
import 'agent_tools.dart';
import 'evidence_excerpt.dart';
import 'llm_client.dart';
import 'prompt_text.dart';

const searchSourcesTool = 'search_sources';

bool canSearchSources(BuddyContext context) => context.sourceSearch != null;

AgentTool searchSourcesReader(
  SourceSearch search, {
  required AgentReadBudget budget,
  required List<CitationSource> providedSources,
  required Map<(String, int), MaterialHit> pages,
  void Function(EvidenceHit hit)? onRead,
  Set<(String, int)>? seedKeys,
}) {
  final reader = _SourceReader(
    search: search,
    budget: budget,
    providedSources: providedSources,
    pages: pages,
    onRead: onRead,
    seedKeys: seedKeys,
  );
  return QueryTool(
    serialGroup: 'material_read',
    schema: LlmTool(
      name: searchSourcesTool,
      description: PromptText.instance['tool.search_sources'],
      parameters: {
        'type': 'object',
        'properties': {
          'query': {
            'type': 'string',
            'minLength': 1,
            'description': PromptText.instance['tool.search_sources.query'],
          },
        },
        'required': ['query'],
        'additionalProperties': false,
      },
    ),
    execute: (args, resultTokens) =>
        reader.read((args['query'] as String).trim()),
  );
}

class _SourceReader {
  _SourceReader({
    required this.search,
    required this.budget,
    required this.providedSources,
    required this.pages,
    this.onRead,
    this.seedKeys,
  });

  static const int maxResults = 5;
  static const int excerptLength = 200;

  final SourceSearch search;
  final void Function(EvidenceHit hit)? onRead;
  final AgentReadBudget budget;
  final List<CitationSource> providedSources;

  /// 补搜到的材料页加进本轮可补读的页，模型可以继续用材料读取工具分段读原文。
  final Map<(String, int), MaterialHit> pages;
  final Set<(String, int)>? seedKeys;

  /// 每条来源本轮已经返回过的摘录范围；同一段再次命中不算新进展。
  final _seen = <String, List<({int start, int end})>>{};

  Future<AgentToolResult> read(String query) async {
    if (query.isEmpty) {
      return const AgentToolResult.invalid('query 不能为空');
    }
    if (budget.exhausted) {
      return const AgentToolResult.error('read_limit', '本轮材料读取已达上限，请根据已有内容回答');
    }
    final hits = await search(query, maxResults);
    if (hits.isEmpty) {
      return const AgentToolResult.unchanged('没有找到匹配的记录');
    }
    final results = <Map<String, Object?>>[];
    var skipped = 0;
    for (final hit in hits.take(maxResults)) {
      final text = hit.text.trim().isEmpty ? hit.snippet : hit.text;
      final excerpt = _excerpt(text, hit, query);
      final ranges = _seen.putIfAbsent(hit.identity, () => []);
      final repeated = ranges.any(
        (range) => excerpt.start < range.end && range.start < excerpt.end,
      );
      if (repeated) {
        skipped++;
        continue;
      }
      if (!budget.take(excerpt.text.runes.length)) break;
      onRead?.call(hit);
      ranges.add((start: excerpt.start, end: excerpt.end));
      results.add({
        'source': hit.identity,
        'kind': hit.kind.value,
        'title': hit.title,
        if (hit.kind == EvidenceKind.message &&
            hit.messageRole != null &&
            hit.messageRole != MessageRole.unknown)
          'role': hit.messageRole!.value,
        if (hit.createdAt case final at?) 'created_at': formatDateTime(at),
        'excerpt': excerpt.text,
        'offset': excerpt.start,
        'end_offset': excerpt.end,
      });
      final materialId = hit.location.materialId;
      final pageNo = hit.location.pageNo;
      if (hit.kind == EvidenceKind.materialPage &&
          materialId != null &&
          pageNo != null) {
        final materialTitle = hit.materialTitle ?? '材料';
        final key = (materialId, pageNo);
        pages.putIfAbsent(
          key,
          () => MaterialHit(
            materialId: materialId,
            materialTitle: materialTitle,
            pageNo: pageNo,
            content: hit.text,
          ),
        );
        seedKeys?.add(key);
        if (!providedSources.any((source) => source.pageKey == key)) {
          providedSources.add(
            CitationSource(
              materialId: materialId,
              pageNo: pageNo,
              content: hit.text,
              materialTitle: materialTitle,
              sourceVersion: hit.sourceVersion,
            ),
          );
        }
        results.last['material_id'] = materialId;
        results.last['page_no'] = pageNo;
      }
    }
    if (results.isEmpty) {
      if (skipped > 0) {
        return const AgentToolResult.unchanged(
          '这组结果本轮已经返回过，请直接使用之前的内容；需要新内容请换用不同的关键词',
        );
      }
      return const AgentToolResult.error('read_limit', '本轮材料读取已达上限，请根据已有内容回答');
    }
    return AgentToolResult({'query': query, 'results': results});
  }

  /// 围绕查询词所在位置截取摘录，并带回它在原文中的 Unicode 字符范围。
  ///
  /// 先用完整查询在页内出现的所有位置里挑覆盖不同查询词最多的窗口；没有
  /// 字面命中时沿用检索给出的片段或字面命中位置；都没有才从开头截取。
  static _Excerpt _excerpt(String text, EvidenceHit hit, String query) {
    final runes = text.runes.toList(growable: false);
    final total = runes.length;
    if (total <= excerptLength) {
      return _Excerpt(
        text: evidenceExcerpt(hit, text, runeOffset: 0),
        start: 0,
        end: total,
      );
    }
    final anchor =
        _bestAnchor(runes, query) ??
        _snippetAnchor(text, hit.snippet) ??
        _offsetAnchor(text, hit.location.offset) ??
        0;
    final start = (anchor - excerptLength ~/ 3).clamp(0, total - excerptLength);
    final end = start + excerptLength;
    final body = String.fromCharCodes(runes.sublist(start, end));
    final shown = evidenceExcerpt(hit, body, runeOffset: start);
    return _Excerpt(
      text: '${start > 0 ? '…' : ''}$shown${end < total ? '…' : ''}',
      start: start,
      end: end,
    );
  }

  /// 查询里至少一个词出现在正文时，选覆盖不同查询词最多的命中位置。
  static int? _bestAnchor(List<int> runes, String query) {
    final terms = {
      for (final term in searchTerms(query))
        if (term.trim().isNotEmpty) term.toLowerCase(),
    };
    if (terms.isEmpty || runes.isEmpty) return null;
    final text = String.fromCharCodes(runes);
    final lower = text.toLowerCase();
    // 少数语言转小写会改变长度，此时字面位置不可靠，退回摘要或开头。
    if (lower.length != text.length) return null;
    final maxStart = math.max(0, runes.length - excerptLength);
    int? best;
    var bestScore = 0;
    for (final term in terms) {
      var from = 0;
      var checked = 0;
      while (checked < 128) {
        final at = lower.indexOf(term, from);
        if (at < 0) break;
        final anchor = text.substring(0, at).runes.length;
        final start = (anchor - excerptLength ~/ 3).clamp(0, maxStart);
        final end = math.min(runes.length, start + excerptLength);
        final window = String.fromCharCodes(runes.sublist(start, end))
            .toLowerCase();
        var score = 0;
        for (final other in terms) {
          if (window.contains(other)) score++;
        }
        if (score > bestScore) {
          bestScore = score;
          best = anchor;
        }
        from = at + term.length;
        checked++;
      }
    }
    return best;
  }

  /// 语义命中没有字面位置时，用检索摘要的正文找回它在大致原文里的位置。
  static int? _snippetAnchor(String text, String snippet) {
    var core = snippet.trim();
    if (core.startsWith('…')) core = core.substring(1);
    if (core.endsWith('…')) core = core.substring(0, core.length - 1);
    core = core.trim();
    if (core.isEmpty) return null;
    final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final at = normalized.indexOf(core);
    if (at < 0 || normalized.isEmpty) return null;
    return (at / normalized.length * text.runes.length).round();
  }

  /// 字面检索返回从 1 开始的 code unit 位置，换算为 read 工具的 rune 偏移。
  static int? _offsetAnchor(String text, int? offset) {
    if (offset == null || offset <= 0) return null;
    final end = math.min(offset - 1, text.length);
    return text.substring(0, end).runes.length;
  }
}

class _Excerpt {
  const _Excerpt({required this.text, required this.start, required this.end});

  final String text;
  final int start;
  final int end;
}
