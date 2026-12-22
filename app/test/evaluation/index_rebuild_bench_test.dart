import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/vector/embedding_codec.dart';
import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/zvec_vector_index.dart';
import 'package:zhixin/domain/rules/embedding.dart';

/// 单一混合 collection 的索引重建本机基准：写入、收尾与查询的耗时和进程内存。
///
/// 全量重建由业务库读取、切片、网络嵌入、写入与整理组成。网络嵌入要真实服务，
/// 业务库与 isolate 由各自用例覆盖，这里只量直接调用 [ZvecVectorIndex] 的本地
/// 写入、收尾与查询，口径与 ADR-0124 后的生产目录一致：一个 collection 同时保存
/// 正文、全文索引、标量过滤字段与可选向量。真机版本见
/// `integration_test/index_rebuild_device_bench_test.dart`。
///
/// 只在显式打开时运行，正常测试与 CI 里整组跳过：
///
/// ```
/// ZHIXIN_INDEX_BENCH=1 flutter test test/evaluation/index_rebuild_bench_test.dart
/// ```
///
/// 可用环境变量调规模：`ZHIXIN_BENCH_SOURCES`（默认 1500 个来源）、
/// `ZHIXIN_BENCH_CHUNKS`（每个来源的片段数，默认 3）、`ZHIXIN_BENCH_DIM`
/// （向量维度，默认 1024）、`ZHIXIN_BENCH_QUERIES`（查询次数，默认 20）。
///
/// [文档]: ../../../docs/archive/2026/向量检索基准.md
const _enabledKey = 'ZHIXIN_INDEX_BENCH';

int _envInt(String key, int fallback) {
  final raw = Platform.environment[key];
  final parsed = raw == null ? null : int.tryParse(raw);
  return parsed == null || parsed <= 0 ? fallback : parsed;
}

String? _skipReason() {
  if (Platform.environment[_enabledKey] != '1') {
    return '未设置 $_enabledKey=1，跳过索引重建基准';
  }
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  if (path == null || path.trim().isEmpty) {
    return '没有设置 ZVEC_LIBRARY_PATH，跳过索引重建基准';
  }
  return null;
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

/// 生成一段可检索的中文正文；每个片段带一个唯一的词，查询时用来挑候选。
String _chunkText(int source, int chunk) =>
    '第 $source 份材料的第 $chunk 段讲的是矩阵的秩与线性方程组的解，'
    '这一段用来说明索引重建的正文规模。';

/// 固定种子的随机单位向量，两次运行得到同一批数据。
Float32List _vector(math.Random random, int dim) {
  final raw = List<double>.generate(dim, (_) => random.nextDouble() * 2 - 1);
  return normalizeVectorF32(raw);
}

void main() {
  final reason = _skipReason();

  test(
    '索引本地重建的耗时、磁盘占用与进程内存',
    () async {
      final sources = _envInt('ZHIXIN_BENCH_SOURCES', 1500);
      final chunksPerSource = _envInt('ZHIXIN_BENCH_CHUNKS', 3);
      final dim = _envInt('ZHIXIN_BENCH_DIM', 1024);
      final queries = _envInt('ZHIXIN_BENCH_QUERIES', 20);
      final root = Directory.systemTemp.createTempSync('zhixin-bench-');
      addTearDown(() {
        try {
          root.deleteSync(recursive: true);
        } on FileSystemException {
          // 清不掉时留给系统临时目录。
        }
      });
      final random = math.Random(20261214);
      final spec = EmbeddingModelSpec(id: 'bench-embed', dim: dim);
      final rssBefore = ProcessInfo.currentRss;
      final rssPeak = <int>[rssBefore];

      void sampleMemory() {
        rssPeak[0] = math.max(rssPeak[0], ProcessInfo.currentRss);
      }

      final openWatch = Stopwatch()..start();
      final index = ZvecVectorIndex.open(
        rootPath: p.join(root.path, 'documents'),
        spec: spec,
      );
      openWatch.stop();
      addTearDown(index.close);

      // 与刷新流水线同一口径：按 96 个片段切窗口，每个窗口一次批量写入。
      const windowChunks = 96;
      var writeMicros = 0;
      var writeCalls = 0;
      var writtenEntries = 0;
      var window = <VectorSourceWrite>[];
      var windowSize = 0;
      final queryVectors = <Float32List>[];

      void flushWindow() {
        if (window.isEmpty) return;
        final watch = Stopwatch()..start();
        index.writeSources(window);
        watch.stop();
        writeMicros += watch.elapsedMicroseconds;
        writeCalls += 1;
        writtenEntries += windowSize;
        window = <VectorSourceWrite>[];
        windowSize = 0;
        sampleMemory();
      }

      for (var source = 0; source < sources; source++) {
        final locator = SemanticLocator(
          kind: 'material_page',
          sourceKey: 'material_page/bench-$source',
        );
        final chunks = List<String>.generate(
          chunksPerSource,
          (chunk) => _chunkText(source, chunk),
        );
        final hashes = [for (final chunk in chunks) embeddingTextHash(chunk)];
        final vectors = [
          for (var i = 0; i < chunks.length; i++) _vector(random, dim),
        ];
        if (source % 50 == 0) queryVectors.add(vectors.first);
        window.add(
          VectorSourceWrite(
            locator: locator,
            sourceVersion: 'v1',
            previousChunks: 0,
            createdAt: '2026-12-13 10:00:00',
            chunks: chunks,
            hashes: hashes,
            vectors: vectors,
            normalized: true,
          ),
        );
        windowSize += chunks.length;
        if (windowSize >= windowChunks) flushWindow();
      }
      flushWindow();

      final finishWatch = Stopwatch()..start();
      final maintenance = index.finishRefresh(
        builtAt: '2026-12-13 10:05:00',
        sourceCount: sources,
        writtenEntries: writtenEntries,
      );
      finishWatch.stop();
      sampleMemory();

      // 三条查询路径各取中位数；混合一路走与生产一致的原生 RRF。
      final textLatency = <int>[];
      final vectorLatency = <int>[];
      final hybridLatency = <int>[];
      final queriesToRun = math.min(queries, queryVectors.length);
      for (var queryIndex = 0; queryIndex < queriesToRun; queryIndex++) {
        final textWatch = Stopwatch()..start();
        index.searchText('矩阵的秩', k: 40);
        textWatch.stop();
        textLatency.add(textWatch.elapsedMicroseconds);
        final vectorWatch = Stopwatch()..start();
        index.search(queryVectors[queryIndex], k: 40);
        vectorWatch.stop();
        vectorLatency.add(vectorWatch.elapsedMicroseconds);
        final hybridWatch = Stopwatch()..start();
        index.searchHybrid('矩阵的秩', queryVectors[queryIndex], k: 40);
        hybridWatch.stop();
        hybridLatency.add(hybridWatch.elapsedMicroseconds);
        sampleMemory();
      }
      int median(List<int> values) {
        if (values.isEmpty) return 0;
        final sorted = [...values]..sort();
        return sorted[sorted.length ~/ 2];
      }

      final result = <String, Object>{
        'sources': sources,
        'chunks_per_source': chunksPerSource,
        'dim': dim,
        'entries': index.entryCount,
        'open_ms': openWatch.elapsedMilliseconds,
        'write_ms': writeMicros / 1000,
        'write_calls': writeCalls,
        'finish_ms': finishWatch.elapsedMilliseconds,
        'flush_ms': maintenance.flushMs,
        'optimize_ms': maintenance.optimizeMs,
        'optimized': maintenance.optimized,
        'text_query_median_ms': median(textLatency) / 1000,
        'vector_query_median_ms': median(vectorLatency) / 1000,
        'hybrid_query_median_ms': median(hybridLatency) / 1000,
        'index_mb':
            _directoryBytes(Directory(index.collectionPath)) / (1024 * 1024),
        'rss_before_mb': rssBefore / (1024 * 1024),
        'rss_after_mb': ProcessInfo.currentRss / (1024 * 1024),
        'rss_peak_mb': rssPeak[0] / (1024 * 1024),
      };
      // 一行 JSON，方便两次运行之间直接比对。
      // ignore: avoid_print
      print('INDEX_BENCH ${jsonEncode(result)}');
    },
    timeout: const Timeout(Duration(minutes: 10)),
    skip: reason,
  );
}
