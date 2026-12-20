import 'dart:async';
import 'dart:math' as math;

import 'embedding_client.dart';

/// 索引刷新里一次批量嵌入的分片、并发与尝试次数。
///
/// 生产参数取 20 条、8000 字符、并发 4、最多两次批量尝试。20 条与生产路由的
/// `max_batch` 对齐；8000 字符让 20 条 320 字符的最大片段仍能同批。
class EmbeddingBatchPolicy {
  const EmbeddingBatchPolicy({
    required this.maxItems,
    required this.maxChars,
    required this.concurrency,
    required this.batchAttempts,
  }) : assert(maxItems > 0),
       assert(maxChars > 0),
       assert(concurrency > 0),
       assert(batchAttempts > 0);

  static const EmbeddingBatchPolicy production = EmbeddingBatchPolicy(
    maxItems: 20,
    maxChars: 8000,
    concurrency: 4,
    batchAttempts: 2,
  );

  final int maxItems;
  final int maxChars;
  final int concurrency;
  final int batchAttempts;
}

/// 按 [policy] 的条数与字符上限切分；单条超过字符上限时仍单独成批，不丢弃。
List<List<T>> embeddingBatches<T>(
  List<T> jobs,
  String Function(T) textOf, {
  EmbeddingBatchPolicy policy = EmbeddingBatchPolicy.production,
}) {
  final batches = <List<T>>[];
  var current = <T>[];
  var chars = 0;
  for (final job in jobs) {
    final length = textOf(job).length;
    if (current.isNotEmpty &&
        (current.length >= policy.maxItems ||
            chars + length > policy.maxChars)) {
      batches.add(current);
      current = <T>[];
      chars = 0;
    }
    current.add(job);
    chars += length;
  }
  if (current.isNotEmpty) batches.add(current);
  return batches;
}

/// 把未命中缓存的片段交给批量嵌入，失败时沿用两次批量尝试与逐条回退。
///
/// [ensureCurrent] 沿用刷新窗口的代次检查：每次请求与重试前调用，已过期时抛错
/// 终止。遇到 [EmbeddingSourceUnavailable] 时记下来源错误并停下所有并发 worker，
/// 不再重试或逐条回退。任务的 `hash` 只用于回填结果，`text` 才是发给模型的内容。
Future<
  ({Map<String, List<double>> vectors, EmbeddingSourceUnavailable? sourceDown})
>
runEmbeddingBatches({
  required EmbeddingClient embedder,
  required List<({String hash, String text})> missing,
  required bool writeCache,
  required void Function() ensureCurrent,
  EmbeddingSourceUnavailable? sourceDown,
  EmbeddingBatchPolicy policy = EmbeddingBatchPolicy.production,
}) async {
  final vectors = <String, List<double>>{};
  if (missing.isEmpty || sourceDown != null) {
    return (vectors: vectors, sourceDown: sourceDown);
  }
  final batches = embeddingBatches(missing, (job) => job.text, policy: policy);
  var nextBatch = 0;
  Future<void> worker() async {
    while (sourceDown == null) {
      final index = nextBatch++;
      if (index >= batches.length) return;
      ensureCurrent();
      final batch = batches[index];
      final texts = [for (final job in batch) job.text];
      var got = const <List<double>>[];
      var ok = false;
      for (var attempt = 0; attempt < policy.batchAttempts; attempt++) {
        try {
          got = await embedder.embedBatch(
            texts,
            purpose: EmbeddingPurpose.document,
            writeCache: writeCache,
          );
          ok = got.length == texts.length;
        } on EmbeddingSourceUnavailable catch (error) {
          ensureCurrent();
          sourceDown ??= error;
          return;
        } catch (_) {
          ensureCurrent();
          ok = false;
        }
        if (ok) break;
      }
      if (ok) {
        for (var i = 0; i < batch.length; i++) {
          vectors[batch[i].hash] = got[i];
        }
        continue;
      }
      for (final job in batch) {
        ensureCurrent();
        try {
          vectors[job.hash] = await embedder.embed(
            job.text,
            purpose: EmbeddingPurpose.document,
            writeCache: writeCache,
          );
        } on EmbeddingSourceUnavailable catch (error) {
          ensureCurrent();
          sourceDown ??= error;
          return;
        } catch (_) {
          ensureCurrent();
        }
      }
    }
  }

  await Future.wait([
    for (
      var index = 0;
      index < math.min(policy.concurrency, batches.length);
      index++
    )
      worker(),
  ]);
  return (vectors: vectors, sourceDown: sourceDown);
}
