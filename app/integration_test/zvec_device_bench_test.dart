import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:zhixin/data/vector/zvec_bridge.dart';

/// 真机上的 zvec 基准：二十万条 1024 维的写入、查询、过滤查询与进程内存。
///
/// 这一份对应 [向量检索基准] 里 2026-11-17 在 PLK110 上用 0.8.0 测的那组数字，
/// 换成 0.9.0 与应用的集合选项（内存映射、256 MiB 写入缓冲、2 GiB 引擎内存上限）
/// 之后重测一遍；同时回答 ZV-18 的两个问题：内积度量相对余弦能不能省下时间，
/// 查询线程从 1 提到 2 或 4 能不能缩短平扫延迟。
///
/// 运行方式（在 `app/` 下，接一台 arm64 真机）：
///
/// ```
/// flutter test integration_test/zvec_device_bench_test.dart -d <设备> \
///   --dart-define=BENCH_METRICS=cosine,ip
/// ```
///
/// 可用的 `--dart-define`：`BENCH_METRICS`（逗号分隔，`cosine`/`ip`，默认
/// `cosine`）、`BENCH_THREADS`（查询线程，默认 1）、`BENCH_N`（条数，默认
/// 200000）、`BENCH_DIM`（维度，默认 1024）、`BENCH_QUERIES`（每类查询次数，
/// 默认 20）、`BENCH_TOPK`（默认 40）。每次运行输出一行
/// `ZVEC_DEVICE_BENCH {...}`，同一台设备连续跑两次取较小值。
///
/// [向量检索基准]: ../../docs/archive/2026/向量检索基准.md
const _metrics = String.fromEnvironment(
  'BENCH_METRICS',
  defaultValue: 'cosine',
);
const _threads = int.fromEnvironment('BENCH_THREADS', defaultValue: 1);
const _sources = int.fromEnvironment('BENCH_N', defaultValue: 200000);
const _dim = int.fromEnvironment('BENCH_DIM', defaultValue: 1024);
const _queries = int.fromEnvironment('BENCH_QUERIES', defaultValue: 20);
const _topk = int.fromEnvironment('BENCH_TOPK', defaultValue: 40);
const _mmap = bool.fromEnvironment('BENCH_MMAP', defaultValue: true);

/// 每个来源的片段数，与桌面重建基准保持同一口径。
const _chunksPerSource = 3;

/// 一条过滤表达式里放多少个来源键，与生产 `_filterKeysPerChunk` 一致。
const _filterKeysPerChunk = 128;

String _metricLabel(String name) => switch (name) {
  'ip' || 'inner_product' => 'ip',
  'cosine' => 'cosine',
  _ => throw ArgumentError('未知的度量：$name'),
};

int _metricValue(String name) => switch (_metricLabel(name)) {
  'ip' => ZvecBridgeMetric.innerProduct,
  _ => ZvecBridgeMetric.cosine,
};

/// 进程当前常驻内存，单位字节；读不到时返回 0。
int _statusBytes(String field) {
  try {
    for (final line in File('/proc/self/status').readAsLinesSync()) {
      if (!line.startsWith('$field:')) continue;
      final kb = int.tryParse(
        line.substring(field.length + 1).trim().split(' ').first,
      );
      return kb == null ? 0 : kb * 1024;
    }
  } on FileSystemException {
    // 非 Linux 平台没有这份文件。
  }
  return 0;
}

/// 固定种子的单位向量：同一份数据在两次运行（换度量）之间完全一致。
///
/// 用 32 位线性同余生成器而不是 [math.Random]，只求跨进程可复现，不需要统计
/// 质量；`Vector` 分布里的近邻本来就取决于真实嵌入，这里只量扫描耗时。
Float32List _vector(int seed, int dim) {
  var state = seed * 2654435761 + 1;
  final raw = Float32List(dim);
  var norm = 0.0;
  for (var i = 0; i < dim; i++) {
    state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
    final value = (state / 0xFFFFFFFF) * 2 - 1;
    raw[i] = value;
    norm += value * value;
  }
  final inverse = norm <= 0 ? 0.0 : 1.0 / math.sqrt(norm);
  for (var i = 0; i < dim; i++) {
    raw[i] = raw[i] * inverse;
  }
  return raw;
}

int _directoryBytes(Directory dir) {
  if (!dir.existsSync()) return 0;
  var bytes = 0;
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

int _p95(List<int> values) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  return sorted[(sorted.length * 0.95).floor().clamp(0, sorted.length - 1)];
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('二十万条索引的真机写入、查询与内存', (tester) async {
    final root = await getApplicationDocumentsDirectory();
    final benchRoot = Directory(p.join(root.path, 'zvec_device_bench'));
    if (benchRoot.existsSync()) benchRoot.deleteSync(recursive: true);
    benchRoot.createSync(recursive: true);
    addTearDown(() {
      try {
        benchRoot.deleteSync(recursive: true);
      } on FileSystemException {
        // 清不掉时留在应用私有目录里，下次运行开头再删。
      }
    });

    ZvecBridge.initialize(
      memoryLimitBytes: 2 * 1024 * 1024 * 1024,
      queryThreads: _threads,
      optimizeThreads: 1,
    );

    final rssBefore = _statusBytes('VmRSS');
    final results = <Map<String, Object?>>[];

    for (final metricName in _metrics.split(',')) {
      final metric = _metricLabel(metricName.trim());
      final collectionPath = p.join(benchRoot.path, 'vector-$metric');
      final collection = ZvecBridge.createCollection(
        collectionPath,
        fields: [
          ZvecFieldSpec(
            name: 'embedding',
            type: ZvecBridgeFieldType.vector,
            dimension: _dim,
            indexKind: ZvecBridgeIndexKind.flat,
            metric: _metricValue(metric),
          ),
          const ZvecFieldSpec(
            name: 'source_key',
            type: ZvecBridgeFieldType.string,
            indexKind: ZvecBridgeIndexKind.invert,
          ),
          const ZvecFieldSpec(
            name: 'kind',
            type: ZvecBridgeFieldType.string,
            indexKind: ZvecBridgeIndexKind.invert,
          ),
          const ZvecFieldSpec(
            name: 'text_hash',
            type: ZvecBridgeFieldType.string,
          ),
          const ZvecFieldSpec(
            name: 'source_version',
            type: ZvecBridgeFieldType.string,
          ),
          const ZvecFieldSpec(name: 'chunk', type: ZvecBridgeFieldType.int64),
          const ZvecFieldSpec(
            name: 'chunk_count',
            type: ZvecBridgeFieldType.int64,
          ),
          const ZvecFieldSpec(
            name: 'created_at',
            type: ZvecBridgeFieldType.string,
          ),
        ],
        options: ZvecCollectionOptions(
          enableMmap: _mmap,
          maxBufferSize: 256 * 1024 * 1024,
        ),
      );

      final writeWatch = Stopwatch()..start();
      var upsertFailures = 0;
      var written = 0;
      const windowDocs = 128;
      var batch = <ZvecDocument>[];
      Future<void> flushBatch() async {
        if (batch.isEmpty) return;
        upsertFailures += collection.upsert(batch);
        written += batch.length;
        batch = <ZvecDocument>[];
      }

      for (var source = 0; source < _sources; source++) {
        final sourceKey = 'material_page/bench-$source-1';
        for (var chunk = 0; chunk < _chunksPerSource; chunk++) {
          batch.add(
            ZvecDocument(
              pk: '$sourceKey#$chunk',
              fields: [
                ZvecFieldValue.vector(
                  'embedding',
                  _vector(source * _chunksPerSource + chunk, _dim),
                ),
                ZvecFieldValue.string('source_key', sourceKey),
                ZvecFieldValue.string('kind', 'material_page'),
                ZvecFieldValue.string('text_hash', 'hash-$source-$chunk'),
                ZvecFieldValue.string('source_version', 'v1'),
                ZvecFieldValue.int64('chunk', chunk),
                ZvecFieldValue.int64('chunk_count', _chunksPerSource),
                ZvecFieldValue.string('created_at', '2026-12-14 10:00:00'),
              ],
            ),
          );
        }
        if (batch.length >= windowDocs) await flushBatch();
      }
      await flushBatch();
      writeWatch.stop();
      final writeMs = writeWatch.elapsedMilliseconds;

      final flushWatch = Stopwatch()..start();
      collection.flush();
      flushWatch.stop();
      final optimizeWatch = Stopwatch()..start();
      collection.optimize();
      optimizeWatch.stop();

      final diskBytes = _directoryBytes(Directory(collectionPath));
      final rssAfterWrite = _statusBytes('VmRSS');
      final hwmAfterWrite = _statusBytes('VmHWM');

      // 查询向量从同一份种子取，换度量之后仍是同一批查询。
      final queryVectors = [
        for (var i = 0; i < _queries; i++) _vector(900000 + i, _dim),
      ];
      final filterKeys = [
        for (var i = 0; i < _filterKeysPerChunk; i++)
          "'material_page/bench-${i * 137 % _sources}-1'",
      ].join(', ');
      final filters = <String, String>{
        'none': '',
        'chunk=1': "chunk = 1",
        'keys128': "source_key in ($filterKeys)",
      };

      final latencies = <String, List<int>>{};
      var signature = '';
      for (final entry in filters.entries) {
        final samples = <int>[];
        // 先热身两次，把冷启动的文件页读进 mmap。
        for (var warm = 0; warm < 2; warm++) {
          collection.searchVector(
            field: 'embedding',
            vector: queryVectors[0],
            topk: _topk,
            filter: entry.value.isEmpty ? null : entry.value,
            outputFields: const ['source_key', 'chunk'],
          );
        }
        for (final vector in queryVectors) {
          final watch = Stopwatch()..start();
          final hits = collection.searchVector(
            field: 'embedding',
            vector: vector,
            topk: _topk,
            filter: entry.value.isEmpty ? null : entry.value,
            outputFields: const ['source_key', 'chunk'],
          );
          watch.stop();
          samples.add(watch.elapsedMicroseconds);
          if (signature.isEmpty && hits.isNotEmpty) {
            // 内积与余弦的单位向量排序应当一致，取命中键作对照。
            signature = hits
                .map(
                  (hit) => '${hit.fields['source_key']}#${hit.fields['chunk']}',
                )
                .join(',');
          }
        }
        latencies[entry.key] = samples;
      }

      results.add({
        'metric': metric,
        'sources': _sources,
        'chunks_per_source': _chunksPerSource,
        'dim': _dim,
        'topk': _topk,
        'docs': written,
        'upsert_failures': upsertFailures,
        'write_ms': writeMs,
        'flush_ms': flushWatch.elapsedMilliseconds,
        'optimize_ms': optimizeWatch.elapsedMilliseconds,
        'disk_mb': diskBytes / (1024 * 1024),
        'query_none_p50_ms': _median(latencies['none'] ?? const []) / 1000,
        'query_none_p95_ms': _p95(latencies['none'] ?? const []) / 1000,
        'query_chunk1_p50_ms': _median(latencies['chunk=1'] ?? const []) / 1000,
        'query_chunk1_p95_ms': _p95(latencies['chunk=1'] ?? const []) / 1000,
        'query_keys128_p50_ms':
            _median(latencies['keys128'] ?? const []) / 1000,
        'query_keys128_p95_ms': _p95(latencies['keys128'] ?? const []) / 1000,
        'rss_after_write_mb': rssAfterWrite / (1024 * 1024),
        'hwm_after_write_mb': hwmAfterWrite / (1024 * 1024),
        'hwm_end_mb': _statusBytes('VmHWM') / (1024 * 1024),
        'top10_signature': signature,
      });

      collection.close();
      benchRoot.listSync().forEach((entity) {
        if (entity.path == collectionPath) entity.deleteSync(recursive: true);
      });
    }

    // ignore: avoid_print
    print(
      'ZVEC_DEVICE_BENCH ${jsonEncode({'threads': _threads, 'mmap': _mmap, 'queries': _queries, 'rss_before_mb': rssBefore / (1024 * 1024), 'runs': results})}',
    );
  }, timeout: const Timeout(Duration(minutes: 30)));
}
