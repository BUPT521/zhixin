import 'dart:convert';
import 'dart:typed_data';

import '../../domain/rules/embedding.dart';

/// 记忆索引目录名；与语义索引目录同级，清空本机数据时一起删除。
///
/// 记忆按记忆表的有效性核对，与证据来源的核对规则不同，因此单独一个 collection。
const String memoryIndexDirectoryName = 'memory_index';

/// 语义索引拆成的两个 collection 的目录名；两者各有独立目录与状态文件。
///
/// 文本 collection 的 schema 固定，只存正文与全文索引；向量 collection 按嵌入
/// 模型键分目录，只存向量、来源键与文本哈希。见 ADR-0030 决定第 4 条。
const String textCollectionDirectoryName = 'text';
const String vectorCollectionDirectoryName = 'vector';

/// 名次融合的平滑常数：两路候选按 1/(常数 + 名次) 相加，名次越靠前贡献越大。
///
/// 文本 collection 的全文子查询与 `SearchIndexService` 的两路融合共用这个值，
/// 拆分前后的顺序差异只来自“两路各自排序”而不是常数变化。
const int vectorFusionRankConstant = 60;

/// 索引里的一条命中：来源、片段正文与写入时的版本。
///
/// [locator] 由来源键在读取时还原（[locatorForSourceKey]），索引不再另存一份
/// 定位 JSON：命中条数最多几百条，少一次解串与一段字符串拷贝是检索热路径上的
/// 直接收益。
class StoredVector {
  const StoredVector({
    required this.sourceKey,
    required this.chunk,
    required this.content,
    required this.sourceVersion,
    required this.locator,
    required this.distance,
    this.score = 0,
  });

  final String sourceKey;
  final int chunk;

  /// 片段正文；只有文本 collection 保存正文，向量 collection 返回空串。
  final String content;
  final String sourceVersion;

  /// 来源定位；来源键认不出来时为空，调用方按候选不可用处理。
  final SemanticLocator? locator;
  final double distance;

  /// 检索得分，越大越相关；文本 collection 的 [VectorIndex.searchText] 会填，
  /// 应用层按名次融合之后也由这里带出融合分。
  final double score;
}

/// 索引条目的当前状态：用于判断来源是否需要重写正文或重新嵌入。
class IndexedSource {
  const IndexedSource({required this.sourceVersion, required this.chunks});

  final String sourceVersion;
  final int chunks;
}

/// 窗口批量写入里的一条来源。
///
/// 向量 collection 读 [hashes] 与 [vectors]，文本 collection 读 [chunks]；另一个
/// 参数在各自的实现里被忽略。文本 collection 不经过批量写入，这个类主要为
/// 一次刷新窗口里的向量写入服务。
///
/// [vectors] 默认按未单位化的原始向量理解，实现会调用 [normalizeVectorF32]
/// 归一化之后再写入；调用方已经算好单位化向量时把 [normalized] 置为 true，
/// 实现直接把缓冲交给引擎，省掉一次遍历。这样批量接口不必依赖“调用方一定
/// 已经单位化”的口头约定。[previousChunks] 是写入之前索引里这个来源的片段数，
/// 供实现按明确主键删掉缩减后的多余旧片段。
class VectorSourceWrite {
  const VectorSourceWrite({
    required this.locator,
    required this.sourceVersion,
    required this.previousChunks,
    required this.createdAt,
    this.chunks = const [],
    this.hashes = const [],
    this.vectors = const [],
    this.normalized = false,
  });

  final SemanticLocator locator;
  final String sourceVersion;

  /// 写入之前索引里这个来源的片段数；不知道时为零，表示没有旧片段要删。
  final int previousChunks;
  final String createdAt;
  final List<String> chunks;
  final List<String> hashes;
  final List<Float32List> vectors;

  /// [vectors] 是否已经是单位向量；为假时由实现负责归一化。
  final bool normalized;
}

/// 只用写入后不变的定位信息筛选候选。
sealed class VectorPrefilter {
  const VectorPrefilter();

  bool allows(SemanticLocator locator);
}

/// 保留指定材料的页面和所有讨论级来源。
final class MaterialVectorPrefilter extends VectorPrefilter {
  const MaterialVectorPrefilter(this.materialId);

  final String materialId;

  @override
  bool allows(SemanticLocator locator) =>
      locator.kind != 'material_page' || locator.materialId == materialId;
}

/// 保留当前讨论中的来源和本轮带入的来源。
final class ConversationVectorPrefilter extends VectorPrefilter {
  ConversationVectorPrefilter({
    this.conversationId,
    required Set<String> sourceKeys,
  }) : sourceKeys = Set.unmodifiable(sourceKeys);

  final String? conversationId;
  final Set<String> sourceKeys;

  @override
  bool allows(SemanticLocator locator) =>
      (conversationId != null && locator.conversationId == conversationId) ||
      sourceKeys.contains(locator.sourceKey);
}

/// 只保留给定的来源键；记忆召回用它把排序限制在本次候选之内。
final class SourceKeysVectorPrefilter extends VectorPrefilter {
  SourceKeysVectorPrefilter(Iterable<String> sourceKeys)
    : sourceKeys = Set.unmodifiable(sourceKeys);

  final Set<String> sourceKeys;

  @override
  bool allows(SemanticLocator locator) =>
      sourceKeys.contains(locator.sourceKey);
}

/// 在持有索引的 isolate 中同步执行的读写接口。
abstract interface class VectorIndex {
  EmbeddingModelSpec get spec;

  int get entryCount;

  /// 最近一次刷新后仍有索引的来源数。
  int get sourceCount;

  Map<String, IndexedSource> indexedSources(List<String> keys);

  String? meta(String key);

  void setMeta(String key, String value);

  /// 结算同一次刷新产生的统计，供实现按写入量处理持久化。
  ///
  /// [removedEntries] 是这一次刷新删除的片段条数（清理过期来源、删掉缩减之后
  /// 多出来的旧片段）。实现按“写入 + 删除”的总量决定要不要合并段；两者都是零
  /// 时只更新状态文件，不再重复刷盘。
  void finishRefresh({
    required String builtAt,
    required int sourceCount,
    required int writtenEntries,
    int removedEntries = 0,
  });

  /// 窗口批量写入：一个窗口里的多条来源一次写完。
  ///
  /// 顺序固定为：先批量写入全部 `1..n-1` 号片段，再按主键批量删除缩减来源在
  /// 旧版本里多出来的片段，最后批量写入全部 `0` 号片段。`0` 号片段仍然作为这个
  /// 来源的提交记录：中断时后面的来源读不到新的 `0` 号片段，下一次刷新按旧版本
  /// 重写，已经写好的其他片段只是被覆盖。
  ///
  /// 返回按主键删除的片段条数；[VectorSourceWrite.previousChunks] 大于本次片段
  /// 数时才会删除。
  int writeSources(List<VectorSourceWrite> writes);

  /// 写入一个来源的全部片段；片段数为零表示删除这个来源。
  ///
  /// 文本 collection 读 [chunks]（正文），向量 collection 读 [hashes] 与
  /// [vectors]；另一个参数在各自的实现里被忽略。写入顺序仍然是先写 1..n 号
  /// 片段、删除多余片段、最后写 0 号片段作为这个来源的提交记录。
  ///
  /// [previousChunks] 是写入之前索引里这个来源的片段数。给出时只在它大于本次
  /// 片段数时按明确主键删除多余旧片段；不给出时由实现自行读取当前片段数，避免
  /// 对每条新来源都发一次没有作用的过滤删除。
  void replaceSource({
    required SemanticLocator locator,
    required String sourceVersion,
    List<String> chunks = const [],
    List<String> hashes = const [],
    List<List<double>> vectors = const [],
    int? previousChunks,
    required String createdAt,
  });

  /// 删除未保留的来源，返回被删除的向量条数。
  int pruneSources(Set<String> keep);

  /// 向量检索；只有向量 collection 支持，文本 collection 返回空列表。
  List<StoredVector> search(
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  });

  /// 关键词检索；只有文本 collection 支持，向量 collection 返回空列表。
  ///
  /// 返回值按相关度从高到低，[StoredVector.score] 已填。查询是单路全文检索，
  /// 先后与分数直接取引擎的排序；两路候选在应用层再由 `SearchIndexService`
  /// 融合一次。[includeContent] 为 false 时 [StoredVector.content] 是空串，
  /// 生产路径用它省掉正文字段的读取与跨线程拷贝。
  List<StoredVector> searchText(
    String text, {
    int k = 20,
    VectorPrefilter? prefilter,
    bool includeContent = true,
  });

  void clear();

  void close();

  static void validateMetaKey(String key) {
    const supportedKeys = {
      'epoch',
      'built_at',
      'source_count',
      // 可发送范围签名：范围变化时清空向量集合（ADR-0030 决定第 5 条）。
      // 已处理到的提交编号不在状态文件里，挪进了 `revision_cursor` 的非阻塞
      // 位置（方案 3.12），所以这里不再接受 `commit_id`。
      'share_signature',
    };
    if (!supportedKeys.contains(key)) {
      throw ArgumentError.value(key, 'key', '未知的向量索引元数据键');
    }
  }

  static String jsonOf(SemanticLocator locator) => jsonEncode(locator.toJson());
}
