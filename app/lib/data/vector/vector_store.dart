import '../../domain/rules/embedding.dart';
import 'vector_index.dart';

/// 语义索引的异步入口。
///
/// 界面线程只调用这些方法，索引的打开、建表、读写都由实现放到后台
/// isolate 里完成；句柄本身不含数据库连接，可以安全地留在界面侧。
abstract interface class VectorStore {
  EmbeddingModelSpec get spec;

  Future<int> entryCount();

  Future<int> sourceCount();

  Future<Map<String, IndexedSource>> indexedSources(List<String> keys);

  Future<String?> meta(String key);

  Future<void> setMeta(String key, String value);

  /// 结算同一次刷新的统计；[removedEntries] 是这一次删除的片段条数，实现按
  /// “写入 + 删除”的总量决定要不要合并段。
  Future<void> finishRefresh({
    required String builtAt,
    required int sourceCount,
    required int writtenEntries,
    int removedEntries = 0,
  });

  /// 窗口批量写入：一个窗口里的多条来源一次写完。
  ///
  /// 顺序与 [VectorIndex.writeSources] 一致：先写 `1..n-1` 号片段，再按主键删除
  /// 缩减来源多出来的旧片段，最后写 `0` 号片段作提交记录。返回删除的片段条数。
  Future<int> writeSources(List<VectorSourceWrite> writes);

  /// 写入一个来源的全部片段；文本 collection 读 [chunks]，向量 collection 读
  /// [hashes] 与 [vectors]，片段数为零表示删除这个来源。
  ///
  /// [previousChunks] 给出时只在它大于本次片段数时删除多余旧片段。
  Future<void> replaceSource({
    required SemanticLocator locator,
    required String sourceVersion,
    List<String> chunks = const [],
    List<String> hashes = const [],
    List<List<double>> vectors = const [],
    int? previousChunks,
    required String createdAt,
  });

  Future<int> pruneSources(Set<String> keep);

  /// 向量检索；只有向量 collection 支持，文本 collection 返回空列表。
  Future<List<StoredVector>> search(
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  });

  /// 关键词检索；只有文本 collection 支持，向量 collection 返回空列表。
  ///
  /// [includeContent] 为 false 时不取回正文，生产检索随后会按当前记录重算摘要。
  Future<List<StoredVector>> searchText(
    String text, {
    int k = 20,
    VectorPrefilter? prefilter,
    bool includeContent = true,
  });

  Future<void> clear();

  Future<void> close();
}

/// 后台索引操作失败；异常原文与调用栈留在本机诊断记录里，界面只据此说明
/// 哪一步没有完成。
class VectorStoreFailure implements Exception {
  const VectorStoreFailure(this.message);

  final String message;

  @override
  String toString() => '向量索引操作失败：$message';
}

/// 索引已经关闭，之后的调用直接失败，不再发给后台线程。
class VectorStoreClosedException implements Exception {
  const VectorStoreClosedException();

  @override
  String toString() => '向量索引已经关闭';
}
