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

/// 索引重建的本机基准：本地写入、收尾与查询的耗时和进程内存占用。
///
/// 全量重建里真正花时间的是这一段（桌面基准里跨线程写入占 47%、收尾整理占
/// 20%）加上网络嵌入；嵌入要真实服务，不能在用例里复现，所以这里只量本地这一段。
/// 同一份脚本在两个提交上各跑一次，就能给出“改之前/改之后”的对比数字；[文档]
/// 第 9 节一直缺的就是这组数字。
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
/// [文档]: ../../docs/向量检索基准.md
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

      final text = ZvecVectorIndex.open(
        rootPath: p.join(root.path, textCollectionDirectoryName),
        spec: textOnlyModelSpec,
      );
      addTearDown(text.close);
      final vector = ZvecVectorIndex.open(
        rootPath: p.join(root.path, vectorCollectionDirectoryName),
        spec: spec,
      );
      addTearDown(vector.close);

      // 与刷新流水线同一口径：按 96 个片段切窗口，每个窗口一次批量写入。
      const windowChunks = 96;
      var textWriteMicros = 0;
      var vectorWriteMicros = 0;
      var writtenText = 0;
      var writtenVector = 0;
      var textWindow = <VectorSourceWrite>[];
      var vectorWindow = <VectorSourceWrite>[];
      var textWindowSize = 0;
      var vectorWindowSize = 0;
      final queryVectors = <Float32List>[];

      Future<void> flushTextWindow() async {
        if (textWindow.isEmpty) return;
        final watch = Stopwatch()..start();
        text.writeSources(textWindow);
        watch.stop();
        textWriteMicros += watch.elapsedMicroseconds;
        writtenText += textWindowSize;
        textWindow = <VectorSourceWrite>[];
        textWindowSize = 0;
        sampleMemory();
      }

      Future<void> flushVectorWindow() async {
        if (vectorWindow.isEmpty) return;
        final watch = Stopwatch()..start();
        vector.writeSources(vectorWindow);
        watch.stop();
        vectorWriteMicros += watch.elapsedMicroseconds;
        writtenVector += vectorWindowSize;
        vectorWindow = <VectorSourceWrite>[];
        vectorWindowSize = 0;
        sampleMemory();
      }

      for (var source = 0; source < sources; source++) {
        final locator = SemanticLocator(
          kind: 'material_page',
          sourceKey: 'material_page:bench-$source:1',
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
        textWindow.add(
          VectorSourceWrite(
            locator: locator,
            sourceVersion: 'v1',
            previousChunks: 0,
            createdAt: '2026-12-13 10:00:00',
            chunks: chunks,
          ),
        );
        textWindowSize += chunks.length;
        vectorWindow.add(
          VectorSourceWrite(
            locator: locator,
            sourceVersion: 'v1',
            previousChunks: 0,
            createdAt: '2026-12-13 10:00:00',
            hashes: hashes,
            vectors: vectors,
            normalized: true,
          ),
        );
        vectorWindowSize += chunks.length;
        if (textWindowSize >= windowChunks) await flushTextWindow();
        if (vectorWindowSize >= windowChunks) await flushVectorWindow();
      }
      await flushTextWindow();
      await flushVectorWindow();

      final finishWatch = Stopwatch()..start();
      text.finishRefresh(
        builtAt: '2026-12-13 10:05:00',
        sourceCount: sources,
        writtenEntries: writtenText,
      );
      vector.finishRefresh(
        builtAt: '2026-12-13 10:05:00',
        sourceCount: sources,
        writtenEntries: writtenVector,
      );
      finishWatch.stop();
      sampleMemory();

      // 查询延迟：文本一路按关键词，向量一路按向量；各取中位数。
      final textLatency = <int>[];
      final vectorLatency = <int>[];
      final queriesToRun = math.min(queries, queryVectors.length);
      for (var index = 0; index < queriesToRun; index++) {
        final watch = Stopwatch()..start();
        text.searchText('矩阵的秩', k: 40);
        watch.stop();
        textLatency.add(watch.elapsedMicroseconds);
        final vectorWatch = Stopwatch()..start();
        vector.search(queryVectors[index], k: 40);
        vectorWatch.stop();
        vectorLatency.add(vectorWatch.elapsedMicroseconds);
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
        'text_entries': writtenText,
        'vector_entries': writtenVector,
        'text_write_ms': textWriteMicros / 1000,
        'vector_write_ms': vectorWriteMicros / 1000,
        'finish_ms': finishWatch.elapsedMilliseconds,
        'text_query_median_ms': median(textLatency) / 1000,
        'vector_query_median_ms': median(vectorLatency) / 1000,
        'text_index_mb':
            _directoryBytes(
              Directory(p.join(root.path, textCollectionDirectoryName)),
            ) /
            (1024 * 1024),
        'vector_index_mb':
            _directoryBytes(
              Directory(p.join(root.path, vectorCollectionDirectoryName)),
            ) /
            (1024 * 1024),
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
