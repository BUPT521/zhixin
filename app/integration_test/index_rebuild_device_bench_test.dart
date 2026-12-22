import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:zhixin/data/vector/embedding_codec.dart';
import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/vector_store_isolate.dart';
import 'package:zhixin/domain/rules/embedding.dart';

import 'support/rss_sampler.dart';

/// PLK110 上单一混合 collection 的本地重建段测量。
///
/// 走生产的 [IsolateVectorStore] 与窗口批量写入，只把业务库读取和网络嵌入留在
/// 外面：语料是固定种子生成的 [INDEX_BENCH_SOURCES] 个来源，每个来源
/// [INDEX_BENCH_CHUNKS] 个片段，向量维度 [INDEX_BENCH_DIM]。正文、全文索引、
/// 标量过滤字段与向量写进同一个 collection，收尾调用生产同样的 `finishRefresh`。
///
/// 在 `app/` 下接一台 arm64 真机运行：
///
/// ```
/// flutter test integration_test/index_rebuild_device_bench_test.dart -d <序列号> \
///   --dart-define=INDEX_BENCH_SOURCES=1500 --dart-define=INDEX_BENCH_CHUNKS=3 \
///   --dart-define=INDEX_BENCH_DIM=1024 --dart-define=INDEX_BENCH_QUERIES=20
/// ```
///
/// 每次启动只跑一轮并输出一行 `INDEX_DEVICE_BENCH {...}`；连续启动两次取较小值。
/// 计时包含后台 isolate 的消息往返，内存用 `/proc/self/status` 的 VmRSS 每 10
/// 毫秒采样一次，表示整个进程（含索引 isolate）；网络嵌入与真实嵌入费用不在其中。
const _sources = int.fromEnvironment('INDEX_BENCH_SOURCES', defaultValue: 1500);
const _chunksPerSource = int.fromEnvironment(
  'INDEX_BENCH_CHUNKS',
  defaultValue: 3,
);
const _dim = int.fromEnvironment('INDEX_BENCH_DIM', defaultValue: 1024);
const _queries = int.fromEnvironment('INDEX_BENCH_QUERIES', defaultValue: 20);
const _windowChunks = 96;

String _chunkText(int source, int chunk) =>
    '第 $source 份材料的第 $chunk 段讲的是矩阵的秩与线性方程组的解，'
    '这一段用来说明单集合索引重建的正文规模。';

Float32List _vector(math.Random random, int dim) {
  final raw = List<double>.generate(dim, (_) => random.nextDouble() * 2 - 1);
  return normalizeVectorF32(raw);
}

int _directoryBytes(Directory dir) {
  var bytes = 0;
  if (!dir.existsSync()) return 0;
  for (final entity in dir.listSync(recursive: true, followLinks: false)) {
    if (entity is File) {
      try {
        bytes += entity.lengthSync();
      } on FileSystemException {
        // 正在写的文件读不到大小，忽略。
      }
    }
  }
  return bytes;
}

int _median(List<int> values) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2];
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('PLK110 单一混合 collection 的索引重建耗时、占用与进程内存', (tester) async {
    final documents = await getApplicationDocumentsDirectory();
    final benchRoot = Directory(
      p.join(documents.path, 'index_rebuild_device_bench'),
    );
    if (benchRoot.existsSync()) benchRoot.deleteSync(recursive: true);
    benchRoot.createSync(recursive: true);
    addTearDown(() {
      try {
        benchRoot.deleteSync(recursive: true);
      } on FileSystemException {
        // 清不掉时留在应用私有目录里，下次运行开头再删。
      }
    });

    final runRoot = p.join(benchRoot.path, 'run');
    final documentsPath = p.join(runRoot, 'documents');
    final spec = EmbeddingModelSpec(id: 'bench-embed', dim: _dim);
    final random = math.Random(20261214);
    final sampler = RssSampler()..start();
    final rssBefore = sampler.startRss;
    final openWatch = Stopwatch()..start();
    final store = await IsolateVectorStore.open(
      path: documentsPath,
      spec: spec,
    );
    openWatch.stop();
    sampler.sample();

    var writeMicros = 0;
    var writeCalls = 0;
    var writtenEntries = 0;
    var removedEntries = 0;
    final queryVectors = <Float32List>[];
    final textLatency = <int>[];
    final vectorLatency = <int>[];
    final hybridLatency = <int>[];
    late RefreshMaintenance maintenance;
    late int entries;
    var closeMs = 0;
    var finishMs = 0;
    int? textHits;
    try {
      var window = <VectorSourceWrite>[];
      var windowSize = 0;

      Future<void> flushWindow() async {
        if (window.isEmpty) return;
        final watch = Stopwatch()..start();
        removedEntries += await store.writeSources(window);
        watch.stop();
        writeMicros += watch.elapsedMicroseconds;
        writeCalls += 1;
        writtenEntries += windowSize;
        window = <VectorSourceWrite>[];
        windowSize = 0;
        sampler.sample();
      }

      for (var source = 0; source < _sources; source++) {
        final locator = SemanticLocator(
          kind: 'material_page',
          sourceKey: 'material_page/bench-$source',
        );
        final chunks = List<String>.generate(
          _chunksPerSource,
          (chunk) => _chunkText(source, chunk),
        );
        final hashes = [for (final chunk in chunks) embeddingTextHash(chunk)];
        final vectors = [
          for (var i = 0; i < chunks.length; i++) _vector(random, _dim),
        ];
        if (source % 50 == 0) queryVectors.add(vectors.first);
        window.add(
          VectorSourceWrite(
            locator: locator,
            sourceVersion: 'v1',
            previousChunks: 0,
            createdAt: '2026-12-23 00:00:00',
            chunks: chunks,
            hashes: hashes,
            vectors: vectors,
            normalized: true,
          ),
        );
        windowSize += chunks.length;
        if (windowSize >= _windowChunks) await flushWindow();
      }
      await flushWindow();

      final finishWatch = Stopwatch()..start();
      maintenance = await store.finishRefresh(
        builtAt: '2026-12-23 00:05:00',
        sourceCount: _sources,
        writtenEntries: writtenEntries,
      );
      finishWatch.stop();
      finishMs = finishWatch.elapsedMilliseconds;
      sampler.sample();

      final queriesToRun = math.min(_queries, queryVectors.length);
      for (var queryIndex = 0; queryIndex < queriesToRun; queryIndex++) {
        final textWatch = Stopwatch()..start();
        final textResult = await store.searchText('矩阵的秩', k: 40);
        textWatch.stop();
        textLatency.add(textWatch.elapsedMicroseconds);
        if (queryIndex == 0) textHits = textResult.hits.length;

        final vectorWatch = Stopwatch()..start();
        await store.search(queryVectors[queryIndex], k: 40);
        vectorWatch.stop();
        vectorLatency.add(vectorWatch.elapsedMicroseconds);

        final hybridWatch = Stopwatch()..start();
        await store.searchHybrid('矩阵的秩', queryVectors[queryIndex], k: 40);
        hybridWatch.stop();
        hybridLatency.add(hybridWatch.elapsedMicroseconds);
        sampler.sample();
      }
      entries = await store.entryCount();
      expect(entries, _sources * _chunksPerSource);
    } finally {
      final closeWatch = Stopwatch()..start();
      await store.close();
      closeWatch.stop();
      closeMs = closeWatch.elapsedMilliseconds;
      sampler.stop();
    }

    final result = <String, Object?>{
      'sources': _sources,
      'chunks_per_source': _chunksPerSource,
      'dim': _dim,
      'entries': entries,
      'open_ms': openWatch.elapsedMilliseconds,
      'write_ms': writeMicros / 1000,
      'write_calls': writeCalls,
      'written_entries': writtenEntries,
      'removed_entries': removedEntries,
      'finish_ms': finishMs,
      'flush_ms': maintenance.flushMs,
      'optimize_ms': maintenance.optimizeMs,
      'optimized': maintenance.optimized,
      'close_ms': closeMs,
      'text_query_median_ms': _median(textLatency) / 1000,
      'vector_query_median_ms': _median(vectorLatency) / 1000,
      'hybrid_query_median_ms': _median(hybridLatency) / 1000,
      'queries': textLatency.length,
      'text_hits': textHits,
      'index_mb': _directoryBytes(Directory(documentsPath)) / (1024 * 1024),
      'rss_before_mb': rssBefore / (1024 * 1024),
      'rss_after_mb': readRssBytes() / (1024 * 1024),
      'rss_peak_mb': sampler.peak / (1024 * 1024),
    };
    IntegrationTestWidgetsFlutterBinding.instance.reportData = {
      'index_rebuild_bench': result,
    };
    // ignore: avoid_print
    print('INDEX_DEVICE_BENCH ${jsonEncode(result)}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
