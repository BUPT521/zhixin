import 'dart:typed_data';

import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/domain/rules/search_terms.dart';
import 'package:zhixin/data/vector/vector_index.dart';

/// 纯 Dart 的索引实现，只给测试用，生产走 `ZvecVectorIndex`；关键词匹配口径
/// 与 zvec 的实现一致，改动排序时两处一起改。
///
/// 与 zvec 的实现一样按 spec 分成两种 collection：纯文本 spec 只接受正文、
/// 提供关键词检索；其余 spec 只接受向量与文本哈希、提供向量检索。
class MemoryVectorIndex implements VectorIndex {
  MemoryVectorIndex(this.spec);

  @override
  final EmbeddingModelSpec spec;

  final _metadata = <String, String>{'epoch': '0', 'source_count': '0'};
  final _sources = <String, _MemorySource>{};

  bool get _textOnly => spec.id == textOnlyModelSpec.id;

  @override
  int get entryCount =>
      _sources.values.fold(0, (count, source) => count + source.count);

  @override
  int get sourceCount => int.parse(_metadata['source_count']!);

  /// 当前索引里的来源键；只给测试核对覆盖范围，生产实现不暴露这个读法。
  Iterable<String> get sourceKeys => _sources.keys;

  @override
  Map<String, IndexedSource> indexedSources(List<String> keys) {
    final result = <String, IndexedSource>{};
    for (final key in keys) {
      final source = _sources[key];
      if (source == null) continue;
      result[key] = IndexedSource(
        sourceVersion: source.version,
        chunks: source.count,
        hasVector: !_textOnly && source.vectors.isNotEmpty,
      );
    }
    return result;
  }

  @override
  String? meta(String key) {
    VectorIndex.validateMetaKey(key);
    return _metadata[key];
  }

  @override
  void setMeta(String key, String value) {
    VectorIndex.validateMetaKey(key);
    // 来源戳表与 zvec 实现保持同一口径：空串表示清空这一项。
    if (key == 'source_stamps' && value.isEmpty) {
      _metadata.remove(key);
      return;
    }
    _metadata[key] = value;
  }

  @override
  RefreshMaintenance finishRefresh({
    required String builtAt,
    required int sourceCount,
    required int writtenEntries,
    int removedEntries = 0,
  }) {
    _metadata.addAll({'built_at': builtAt, 'source_count': '$sourceCount'});
    return RefreshMaintenance.none;
  }

  @override
  int writeSources(List<VectorSourceWrite> writes) {
    var deleted = 0;
    for (final write in writes) {
      final sourceKey = write.locator.sourceKey;
      final count = write.chunks.length;
      final hasVectors = !_textOnly && write.vectors.isNotEmpty;
      if (hasVectors &&
          (write.hashes.length != count || write.vectors.length != count)) {
        throw ArgumentError('片段数与向量数不一致');
      }
      final previous = _sources[sourceKey]?.count ?? 0;
      if (previous > count) deleted += previous - count;
      if (count == 0) {
        _sources.remove(sourceKey);
        continue;
      }
      _sources[sourceKey] = _MemorySource(
        locator: write.locator,
        version: write.sourceVersion,
        count: count,
        chunks: List.of(write.chunks),
        vectors: hasVectors ? write.vectors : const [],
      );
    }
    return deleted;
  }

  @override
  void replaceSource({
    required SemanticLocator locator,
    required String sourceVersion,
    List<String> chunks = const [],
    List<String> hashes = const [],
    List<List<double>> vectors = const [],
    int? previousChunks,
    required String createdAt,
  }) {
    final sourceKey = locator.sourceKey;
    final count = chunks.length;
    final hasVectors = !_textOnly && vectors.isNotEmpty;
    if (hasVectors && (hashes.length != count || vectors.length != count)) {
      throw ArgumentError('片段数与向量数不一致');
    }
    if (count == 0) {
      _sources.remove(sourceKey);
      return;
    }
    _sources[sourceKey] = _MemorySource(
      locator: locator,
      version: sourceVersion,
      count: count,
      chunks: List.of(chunks),
      vectors: hasVectors
          ? [for (final vector in vectors) _prepareVector(vector)]
          : const [],
    );
  }

  @override
  int pruneSources(Set<String> keep) {
    final before = entryCount;
    if (keep.isEmpty) {
      clear();
      return before;
    }
    _sources.removeWhere((key, _) => !keep.contains(key));
    return before - entryCount;
  }

  @override
  List<StoredVector> search(
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) {
    if (_textOnly || k <= 0) return const [];
    final vector = _prepareVector(query);
    final matches = <StoredVector>[];
    for (final source in _sources.values) {
      if (prefilter != null && !prefilter.allows(source.locator)) continue;
      for (var chunk = 0; chunk < source.vectors.length; chunk++) {
        matches.add(
          StoredVector(
            sourceKey: source.locator.sourceKey,
            chunk: chunk,
            // 向量 collection 不存正文，摘要由应用层按当前记录重新计算。
            content: '',
            sourceVersion: source.version,
            locator: source.locator,
            distance: cosineDistance(vector, source.vectors[chunk]),
          ),
        );
      }
    }
    matches.sort((left, right) => left.distance.compareTo(right.distance));
    return matches.take(k).toList();
  }

  /// 关键词检索：按查询二元组在正文里的出现次数排序，分数越大越相关。
  @override
  List<StoredVector> searchText(
    String text, {
    int k = 20,
    VectorPrefilter? prefilter,
    bool includeContent = true,
  }) {
    if (k <= 0) return const [];
    final terms = bigrams(text.trim()).toSet();
    if (terms.isEmpty) return const [];
    final matches = <StoredVector>[];
    for (final source in _sources.values) {
      if (prefilter != null && !prefilter.allows(source.locator)) continue;
      for (var chunk = 0; chunk < source.chunks.length; chunk++) {
        final content = source.chunks[chunk];
        // 测试替身按子串出现次数判断关键词相关度，与引擎按词频排序的口径
        // 接近；分词细节不必逐字一致。
        final overlap = terms.fold(
          0,
          (count, term) => count + _occurrences(content, term),
        );
        if (overlap == 0) continue;
        matches.add(
          StoredVector(
            sourceKey: source.locator.sourceKey,
            chunk: chunk,
            content: includeContent ? content : '',
            sourceVersion: source.version,
            locator: source.locator,
            distance: 0,
            score: overlap.toDouble(),
          ),
        );
      }
    }
    matches.sort((left, right) {
      final byScore = right.score.compareTo(left.score);
      if (byScore != 0) return byScore;
      return _entryKey(left).compareTo(_entryKey(right));
    });
    return matches.take(k).toList();
  }

  /// 混合检索：与 `fuseCandidates([searchText, search])` 同一口径——两路各取
  /// 前 [k] 条，按名次倒数 1/(常数 + 名次) 相加，同来源同片段只保留一条，
  /// 再取前 [k] 条。分数、距离与正文的填法和 zvec 实现一致：融合分写进
  /// [StoredVector.score]，距离固定为 0，正文为空串。
  @override
  List<StoredVector> searchHybrid(
    String text,
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) {
    if (k <= 0) return const [];
    final textMatches = searchText(
      text,
      k: k,
      prefilter: prefilter,
      includeContent: false,
    );
    // 空查询向量不进 search：向量一路缺席时不该触发维度校验；文本 collection
    // 本身也没有向量一路。
    final vectorMatches = _textOnly || query.isEmpty
        ? const <StoredVector>[]
        : search(query, k: k, prefilter: prefilter);
    final scores = <String, double>{};
    final rows = <String, StoredVector>{};
    for (final route in [textMatches, vectorMatches]) {
      for (var index = 0; index < route.length; index++) {
        final row = route[index];
        final key = _entryKey(row);
        scores[key] =
            (scores[key] ?? 0) + 1 / (vectorFusionRankConstant + index + 1);
        rows.putIfAbsent(key, () => row);
      }
    }
    final keys = rows.keys.toList(growable: false);
    keys.sort((left, right) {
      final byScore = scores[right]!.compareTo(scores[left]!);
      if (byScore != 0) return byScore;
      return left.compareTo(right);
    });
    return [
      for (final key in keys.take(k))
        StoredVector(
          sourceKey: rows[key]!.sourceKey,
          chunk: rows[key]!.chunk,
          content: '',
          sourceVersion: rows[key]!.sourceVersion,
          locator: locatorForSourceKey(rows[key]!.sourceKey),
          distance: 0,
          score: scores[key]!,
        ),
    ];
  }

  static String _entryKey(StoredVector match) =>
      '${match.sourceKey}#${match.chunk}';

  /// 子串 [term] 在 [content] 里出现的次数，用来近似引擎的词频。
  static int _occurrences(String content, String term) {
    var count = 0;
    var from = 0;
    while (true) {
      final at = content.indexOf(term, from);
      if (at < 0) return count;
      count++;
      from = at + 1;
    }
  }

  Float32List _prepareVector(List<double> vector) {
    if (vector.length != spec.dim) {
      throw ArgumentError.value(vector.length, 'dimension', '需要 ${spec.dim} 维');
    }
    return normalizeVectorF32(vector);
  }

  @override
  void clear() {
    _sources.clear();
    _metadata.remove('built_at');
    _metadata.remove('source_stamps');
    _metadata['source_count'] = '0';
    // 已处理到的提交编号不在状态里：它记在 `revision_cursor` 的非阻塞位置，
    // 清空时由检索索引服务把那个位置归零，下一次按全量扫描重建（方案 3.12）。
  }

  @override
  void close() => clear();
}

class _MemorySource {
  const _MemorySource({
    required this.locator,
    required this.version,
    required this.count,
    required this.chunks,
    required this.vectors,
  });

  final SemanticLocator locator;
  final String version;

  /// 片段条数；文本 collection 取正文条数，向量 collection 取向量条数。
  final int count;
  final List<String> chunks;
  final List<Float32List> vectors;
}
