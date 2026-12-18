import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:drift/drift.dart' show DatabaseConnectionUser;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/drift/app_database.dart' show AppDatabase;
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/data/vector/vector_index.dart'
    show documentCollectionDirectoryName;
import 'package:zhixin/data/vector/zvec_vector_index.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

import '../support/large_library_bench.dart';
import '../support/service_runtime.dart';

/// S2 第 5 节的合成大库主机基线：空库与含数百道题、数百 MB 讲义附件的库，
/// 在同一进程中量打开、记录页读取、索引刷新、整包导出与恢复预检的耗时、
/// 进程峰值内存与临时磁盘峰值，并输出一行 `LARGE_LIBRARY_BASELINE {...}`。
///
/// 只在显式打开时运行，正常 `flutter test` 与 CI 整组跳过：
///
/// ```
/// ZHIXIN_LARGE_LIB_BENCH=1 flutter test test/evaluation/large_library_bench_test.dart
/// ```
///
/// 默认只跑主机（Windows 桌面 VM）：所有数据、索引、导出包都放在系统临时目录
/// 的独立 case 根目录里，结束后删除，不读取也不写入用户的应用数据目录。模拟器
/// 或真机上的数字属于另一套口径，不在本用例里替代主机数据。
///
/// 可用环境变量（未写出的沿用默认值）：
///
/// - `ZHIXIN_LARGE_LIB_CASES`：`empty`、`large` 或 `all`，默认 `empty,large`。
/// - `ZHIXIN_BENCH_SEED`：正文与附件的随机种子，默认 `20261217`。
/// - `ZHIXIN_BENCH_QUESTIONS`（400）、`ZHIXIN_BENCH_GOALS`（8）、
///   `ZHIXIN_BENCH_CONVERSATIONS`（200）、`ZHIXIN_BENCH_MESSAGES_PER_CONVERSATION`
///   （3）、`ZHIXIN_BENCH_MEMORIES`（200）。
/// - `ZHIXIN_BENCH_MATERIALS`（8）、`ZHIXIN_BENCH_PAGES_PER_MATERIAL`（50）、
///   `ZHIXIN_BENCH_PAGE_CHARS`（12000）、`ZHIXIN_BENCH_ATTACHMENT_MIB`（20，
///   每份材料一份该大小的不可压缩源文件附件）。
/// - `ZHIXIN_BENCH_EMBED`（1，是否加跑假嵌入向量一路）、`ZHIXIN_BENCH_EMBED_DIM`
///   （64）、`ZHIXIN_BENCH_INDEX`（1）、`ZHIXIN_BENCH_INDEX_REOPEN`（1）。
/// - `ZHIXIN_BENCH_RECORDS_LIMIT`（30）、`ZHIXIN_BENCH_RECORDS_WARM_RUNS`（3）、
///   `ZHIXIN_BENCH_OPEN_WARM_RUNS`（3）、`ZHIXIN_BENCH_SAMPLE_MS`（25）。
///
/// 没有设置 `ZVEC_LIBRARY_PATH` 时整组跳过；只想量打开、记录页、导出与预检
/// 时可以设 `ZHIXIN_BENCH_INDEX=0`。
///
/// 默认规模下附件 8 × 20 MiB = 160 MiB，400 页讲义正文合计约 480 万字符；调整
/// 附件总量时注意整包导出仍在 256 MiB 包体、512 MiB 累计解压的预算内。假嵌入
/// 由文本播撒固定向量，只用来覆盖向量写入与查询路径，不代表语义质量；网络
/// 嵌入服务与界面帧耗时不在这一份主机基线里。
///
/// 口径：
///
/// - 耗时用 `Stopwatch`；操作本身包含其内部 isolate 的启动、跨线程往返与落盘。
/// - 内存用 `ProcessInfo.currentRss` 按 `ZHIXIN_BENCH_SAMPLE_MS` 采样取峰值；
///   Windows 上它是 `flutter_tester` 进程的工作集，数据库、zvec 与预检的
///   isolate 都在同一进程内。另在每次操作后记录 `ProcessInfo.maxRss`，即进程
///   生命周期内的峰值工作集（含之前操作的残留峰值）。
/// - 临时磁盘用同一个采样定时器扫描：操作专属临时目录取 `temp_peak_bytes`
///   （导出为系统临时目录里的 `zhixin_export_*` 加导出目标目录；预检为
///   `zhixin_package_check_*` 隔离暂存目录；索引为该模式的索引根目录）；`case_root_peak_bytes`
///   是整个基准 case 根目录（数据集、导出包与索引都放在系统临时目录下），
///   `total_disk_peak_bytes` 再加上不在 case 根目录内的临时目录。
/// - 预检的暂存目录在预检返回时仍存在，测量结束后由用例 dispose；导出与预检
///   另给确定的 `temp_peak_estimate_bytes`（导出 = 包体 + 快照库副本，预检 =
///   暂存库与全部附件解压后的字节数之和，附件按文件路径留在该目录）。
///   索引结果在服务关闭后从磁盘只读打开 collection，另报 `entries`（实际分块
///   条数）与 `stored_sources`，因为刷新结果里的 `chunked` 是来源数。
/// - 冷打开是本进程第一次打开该库路径（空库含首次建表）；热打开是关闭后在同一
///   进程内重新打开。系统文件缓存没有清空，所以“冷”不是磁盘冷缓存。
/// - 一个 case 的所有操作共用一个测试进程，按打开、记录页、索引、导出与预检的
///   顺序执行；机器上并行任务会拉高耗时，所以结果同时打印 git 提交与工作区
///   改动数，比较时须核对是同一构建与同等的空闲条件。
const String _enabledKey = 'ZHIXIN_LARGE_LIB_BENCH';
const String _outputPrefix = 'LARGE_LIBRARY_BASELINE';
const String _exportTempPrefix = 'zhixin_export_';
const String _exportBytesTempPrefix = 'zhixin_export_bytes_';
const String _precheckTempPrefix = 'zhixin_package_check_';
const String _caseRootPrefix = 'zhixin_large_lib_';

/// 所有服务共用的固定时刻，取在种子数据创建之后、回收站保留期之内。
final DateTime _fixedNow = DateTime.utc(2026, 12, 17, 10);

void main() {
  final reason = _skipReason();

  test(
    '合成大库的打开、记录页、索引刷新、整包导出与恢复预检基线',
    () async {
      final config = _BenchConfig.fromEnvironment();
      final startedAt = DateTime.now().toUtc();
      final totalWatch = Stopwatch()..start();
      final rssStart = ProcessInfo.currentRss;
      final preexistingTempNames = _tempDirNames();
      final git = await _gitInfo();
      final cases = <Map<String, Object?>>[];
      final cleanupFailures = <String>[];
      for (final name in config.cases) {
        final result = await _runCase(
          name: name,
          config: config,
          preexistingTempNames: preexistingTempNames,
        );
        cases.add(result);
        if (result['cleanup_ok'] != true) cleanupFailures.add(name);
      }
      final leftovers = (_tempDirNames().where(
        (name) =>
            name.startsWith(_exportTempPrefix) ||
            name.startsWith(_precheckTempPrefix),
      )).toSet().difference(preexistingTempNames).toList()..sort();
      totalWatch.stop();
      final result = <String, Object?>{
        'schema_version': zhixinSchemaVersion,
        'bench': 'large_library',
        'started_at': startedAt.toIso8601String(),
        'finished_at': DateTime.now().toUtc().toIso8601String(),
        'duration_s': _seconds(totalWatch.elapsedMicroseconds),
        'machine': _machineInfo(),
        'git': git,
        'config': config.toJson(),
        'sampling': _samplingDescription(config),
        'process': {
          'rss_start_mib': _mib(rssStart),
          'rss_end_mib': _mib(ProcessInfo.currentRss),
          'max_rss_mib': _mib(ProcessInfo.maxRss),
        },
        'cases': cases,
        'cleanup': {
          'all_cases_cleaned': cleanupFailures.isEmpty,
          'failed_cases': cleanupFailures,
          'temp_leftovers': leftovers,
        },
        'scope': 'Host Windows flutter_tester baseline for S2 section 5: cold/warm DB open, recordsView page, index refresh (text only and deterministic fake embedding), package export to path and path-staged restore precheck. UI frame timings, network request counts, sync and full restore are not covered.',
      };
      // 一行 JSON，方便两次运行之间按字段比对；前缀固定，便于从测试日志中取出。
      // ignore: avoid_print
      print('$_outputPrefix ${jsonEncode(result)}');
      if (cleanupFailures.isNotEmpty) {
        fail('基准临时目录清理失败：$cleanupFailures');
      }
    },
    timeout: const Timeout(Duration(minutes: 40)),
    skip: reason,
  );
}

/// 只在显式开关打开时运行；索引刷新需要 zvec 原生库，缺库时整组跳过并说明。
String? _skipReason() {
  if (Platform.environment[_enabledKey] != '1') {
    return '未设置 $_enabledKey=1，跳过大库基线';
  }
  final indexEnabled = _envFlag('ZHIXIN_BENCH_INDEX', true);
  final zvec = Platform.environment['ZVEC_LIBRARY_PATH'];
  if (indexEnabled && (zvec == null || zvec.trim().isEmpty)) {
    return '没有设置 ZVEC_LIBRARY_PATH，跳过大库基线（索引刷新需要 zvec；'
        '可设置 ZHIXIN_BENCH_INDEX=0 只测库、导出与预检）';
  }
  return null;
}

class _BenchConfig {
  const _BenchConfig({
    required this.cases,
    required this.scale,
    required this.embed,
    required this.embedDim,
    required this.indexEnabled,
    required this.indexReopen,
    required this.recordsLimit,
    required this.recordsWarmRuns,
    required this.openWarmRuns,
    required this.sampleInterval,
  });

  factory _BenchConfig.fromEnvironment() {
    final scale = LargeLibraryScale(
      seed: _envInt('ZHIXIN_BENCH_SEED', 20261217),
      goals: _envInt('ZHIXIN_BENCH_GOALS', 8),
      questions: _envInt('ZHIXIN_BENCH_QUESTIONS', 400),
      conversations: _envInt('ZHIXIN_BENCH_CONVERSATIONS', 200),
      messagesPerConversation: _envInt(
        'ZHIXIN_BENCH_MESSAGES_PER_CONVERSATION',
        3,
      ),
      memories: _envInt('ZHIXIN_BENCH_MEMORIES', 200),
      materials: _envInt('ZHIXIN_BENCH_MATERIALS', 8),
      pagesPerMaterial: _envInt('ZHIXIN_BENCH_PAGES_PER_MATERIAL', 50),
      pageChars: math.max(1, _envInt('ZHIXIN_BENCH_PAGE_CHARS', 12000)),
      attachmentMiB: _envInt('ZHIXIN_BENCH_ATTACHMENT_MIB', 20),
    );
    return _BenchConfig(
      cases: _casesFromEnvironment(),
      scale: scale,
      embed: _envFlag('ZHIXIN_BENCH_EMBED', true),
      embedDim: math.max(1, _envInt('ZHIXIN_BENCH_EMBED_DIM', 64)),
      indexEnabled: _envFlag('ZHIXIN_BENCH_INDEX', true),
      indexReopen: _envFlag('ZHIXIN_BENCH_INDEX_REOPEN', true),
      recordsLimit: math.max(1, _envInt('ZHIXIN_BENCH_RECORDS_LIMIT', 30)),
      recordsWarmRuns: math.max(
        1,
        _envInt('ZHIXIN_BENCH_RECORDS_WARM_RUNS', 3),
      ),
      openWarmRuns: math.max(1, _envInt('ZHIXIN_BENCH_OPEN_WARM_RUNS', 3)),
      sampleInterval: Duration(
        milliseconds: math.max(1, _envInt('ZHIXIN_BENCH_SAMPLE_MS', 25)),
      ),
    );
  }

  final List<String> cases;
  final LargeLibraryScale scale;
  final bool embed;
  final int embedDim;
  final bool indexEnabled;
  final bool indexReopen;
  final int recordsLimit;
  final int recordsWarmRuns;
  final int openWarmRuns;
  final Duration sampleInterval;

  Map<String, Object?> toJson() => {
    'cases': cases,
    'scale': scale.toJson(),
    'fake_embedding_enabled': embed,
    'fake_embedding_dim': embedDim,
    'fake_embedding': embed
        ? 'deterministic local vectors derived from text; no network; not semantic'
        : null,
    'index_enabled': indexEnabled,
    'index_reopen': indexReopen,
    'records_limit': recordsLimit,
    'records_warm_runs': recordsWarmRuns,
    'open_warm_runs': openWarmRuns,
    'sample_ms': sampleInterval.inMilliseconds,
    'fixed_clock_utc': _fixedNow.toIso8601String(),
    'app_version': 'large-library-bench',
  };
}

int _envInt(String key, int fallback) {
  final raw = Platform.environment[key];
  final parsed = raw == null ? null : int.tryParse(raw.trim());
  return parsed == null || parsed < 0 ? fallback : parsed;
}

bool _envFlag(String key, bool fallback) {
  final raw = Platform.environment[key]?.trim().toLowerCase();
  if (raw == null || raw.isEmpty) return fallback;
  return switch (raw) {
    '1' || 'true' || 'yes' || 'on' => true,
    '0' || 'false' || 'no' || 'off' => false,
    _ => fallback,
  };
}

List<String> _casesFromEnvironment() {
  final raw = Platform.environment['ZHIXIN_LARGE_LIB_CASES']?.trim();
  if (raw == null || raw.isEmpty) return const ['empty', 'large'];
  final result = <String>[];
  for (final part in raw.split(',')) {
    final name = part.trim().toLowerCase();
    switch (name) {
      case 'all':
        for (final item in const ['empty', 'large']) {
          if (!result.contains(item)) result.add(item);
        }
      case 'empty' || 'large':
        if (!result.contains(name)) result.add(name);
      case '':
        continue;
      default:
        throw FormatException('未知的 ZHIXIN_LARGE_LIB_CASES 项：$name');
    }
  }
  if (result.isEmpty) {
    throw const FormatException('ZHIXIN_LARGE_LIB_CASES 不能为空');
  }
  return result;
}

Map<String, Object?> _samplingDescription(_BenchConfig config) => {
  'rss':
      'ProcessInfo.currentRss sampled every ${config.sampleInterval.inMilliseconds} ms during each operation; on Windows this is the flutter_tester process working set, and database, zvec and package isolates all run in that process.',
  'process_peak': 'max_rss_after_mib is ProcessInfo.maxRss right after the operation (process-lifetime peak working set on Windows); rss_peak_mib is the sampled peak during that operation.',
  'shared_process': 'All operations of a case share one flutter_tester process and run in the order printed (open, records, index, export/precheck). Use rss_before_mib and rss_delta_mib together with rss_peak_mib.',
  'temp_disk': 'temp_peak_bytes is the sampled peak of the operation temp targets: export = system-temp zhixin_export_* dirs plus the export target dir; restore_precheck = system-temp zhixin_package_check_* dirs; index = that mode index root. temp_peak_estimate_bytes is the deterministic payload size: export = package_bytes + database_bytes (the snapshot DB copy is still present when the package is full), restore_precheck = database bytes + all staged attachment bytes (the workdir is disposed after measurement). case_root_peak_bytes is the whole benchmark case root under system temp (dataset, packages, indexes); total_disk_peak_bytes adds external temp dirs outside the case root.',
  'cold_warm': 'cold = first open/refresh of this path in this process; warm = close and reopen, or refresh again on the same open store. The OS file cache is not flushed, so cold is not a disk-cold measurement.',
  'fake_embedding': 'The embedding path uses deterministic local vectors derived from text so the zvec vector write path is exercised without network calls; it does not measure real embedding latency or semantic quality.',
  'index_counts': 'For the text-only path the service reports embedded = text_written; compare content_read, chunked, text_written and cleared. For the embedding path embedded counts vector writes. content_read is the number of source bodies read for version checks, so a second refresh with unchanged sources should report 0.',
};

/// 测试进程里不再调用模型的占位实现，记录页读取不会走到它。
class _UnusedAi implements BuddyAi {
  @override
  Future<Result<LlmConfig?>> config() async => const Success(null);

  @override
  Future<BuddyReply> ask({
    required BuddyContext context,
    required List<ChatMessage> history,
    required String text,
    String? inputMessageId,
    List<LlmImage> images = const [],
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
    LlmConfigSnapshot? configSnapshot,
  }) => throw UnsupportedError('记录页读取不调用模型');
}

/// 假嵌入：按文本长度与字符码算一个固定向量，只覆盖向量写入与查询路径。
///
/// 不使用随机数也不需要查表，相同文本在两次运行中得到同一个向量；文本特征
/// 只用来让不同片段的向量有区别。真实嵌入服务的延迟、网络与语义质量不在本
/// 基线内。
class _FakeEmbeddingClient extends EmbeddingClient {
  _FakeEmbeddingClient(this.spec);

  @override
  final EmbeddingModelSpec spec;

  @override
  bool get usesNetwork => false;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async => _vectorFor(text);

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async => [for (final text in texts) _vectorFor(text)];

  List<double> _vectorFor(String text) {
    var state = (2166136261 ^ text.length) & 0xFFFFFFFF;
    for (var index = 0; index < text.length; index++) {
      state ^= text.codeUnitAt(index);
      state = (state * 16777619) & 0xFFFFFFFF;
    }
    final values = List<double>.filled(spec.dim, 0);
    for (var index = 0; index < spec.dim; index++) {
      state ^= (state << 13) & 0xFFFFFFFF;
      state ^= state >> 17;
      state ^= (state << 5) & 0xFFFFFFFF;
      values[index] = (state / 0xFFFFFFFF) * 2 - 1;
    }
    return normalizeVector(values);
  }

  @override
  void dispose() {}
}

/// 包一层数据库，统计记录页一次读取发出的生成查询与原始查询条数。
class _CountingDatabase implements RawDatabase {
  _CountingDatabase(this._inner);

  final RawDatabase _inner;
  int selectGeneratedCalls = 0;
  int rawQueryCalls = 0;

  void resetCounts() {
    selectGeneratedCalls = 0;
    rawQueryCalls = 0;
  }

  @override
  DatabaseConnectionUser? get driftConnection => _inner.driftConnection;

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) =>
      _inner.execute(sql, arguments);

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) {
    rawQueryCalls++;
    return _inner.rawQuery(sql, arguments);
  }

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) {
    selectGeneratedCalls++;
    return _inner.selectGenerated(query);
  }

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _inner.writeGenerated(query);

  @override
  Future<T> transaction<T>(Future<T> Function(RawExecutor txn) action) =>
      _inner.transaction(action);

  @override
  Future<T> withoutForeignKeys<T>(Future<T> Function() action) =>
      _inner.withoutForeignKeys(action);

  @override
  Future<void> close() => _inner.close();
}

/// 一次操作的内存与临时磁盘采样器。
class _OpMonitor {
  _OpMonitor({required this.interval, this.disk});

  final Duration interval;
  final _DiskSampler? disk;
  Timer? _timer;
  int _rssPeak = 0;

  int get rssPeak => _rssPeak;

  void start() {
    _rssPeak = 0;
    _sample();
    _timer = Timer.periodic(interval, (_) => _sample());
  }

  void _sample() {
    final rss = ProcessInfo.currentRss;
    if (rss > _rssPeak) _rssPeak = rss;
    disk?.sample();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _sample();
  }
}

/// 采样一个 case 根目录与若干系统临时目录的占用；不读取文件内容，只 stat。
class _DiskSampler {
  _DiskSampler({
    required this.rootPath,
    this.tempPrefixes = const [],
    this.tempDirs = const [],
    required this.ignoreTempNames,
  });

  final String rootPath;
  final List<String> tempPrefixes;
  final List<String> tempDirs;

  /// 用例开始前系统临时目录里已有的同名目录，避免把并行测试的目录算进来。
  final Set<String> ignoreTempNames;

  int _tempPeak = 0;
  int _rootPeak = 0;
  int _totalPeak = 0;

  void sample() {
    final rootBytes = _dirBytes(Directory(rootPath));
    var tempBytes = 0;
    var externalTempBytes = 0;
    for (final dir in tempDirs) {
      final bytes = _dirBytes(Directory(dir));
      tempBytes += bytes;
      if (!_isWithinRoot(dir)) externalTempBytes += bytes;
    }
    if (tempPrefixes.isNotEmpty) {
      final tempRoot = Directory.systemTemp;
      if (tempRoot.existsSync()) {
        List<FileSystemEntity> entries;
        try {
          entries = tempRoot.listSync(followLinks: false);
        } on FileSystemException {
          entries = const [];
        }
        for (final entity in entries) {
          if (entity is! Directory) continue;
          final name = p.basename(entity.path);
          if (ignoreTempNames.contains(name)) continue;
          if (!tempPrefixes.any(name.startsWith)) continue;
          if (_isWithinRoot(entity.path)) continue;
          final bytes = _dirBytes(entity);
          tempBytes += bytes;
          externalTempBytes += bytes;
        }
      }
    }
    final totalBytes = rootBytes + externalTempBytes;
    if (tempBytes > _tempPeak) _tempPeak = tempBytes;
    if (rootBytes > _rootPeak) _rootPeak = rootBytes;
    if (totalBytes > _totalPeak) _totalPeak = totalBytes;
  }

  bool _isWithinRoot(String path) =>
      p.equals(path, rootPath) || p.isWithin(rootPath, path);

  Map<String, Object?> snapshot() => {
    'temp_peak_bytes': _tempPeak,
    'temp_peak_mib': _mib(_tempPeak),
    'case_root_peak_bytes': _rootPeak,
    'case_root_peak_mib': _mib(_rootPeak),
    'total_disk_peak_bytes': _totalPeak,
    'total_disk_peak_mib': _mib(_totalPeak),
  };
}

/// 运行一次操作并记录耗时、采样内存与操作专属临时磁盘峰值。
Future<({T value, Map<String, Object?> metrics})> _measure<T>(
  Duration interval,
  Future<T> Function() body, {
  _DiskSampler? disk,
}) async {
  final rssBefore = ProcessInfo.currentRss;
  final monitor = _OpMonitor(interval: interval, disk: disk)..start();
  final stopwatch = Stopwatch()..start();
  final T value;
  try {
    value = await body();
  } catch (_) {
    stopwatch.stop();
    monitor.stop();
    rethrow;
  }
  stopwatch.stop();
  monitor.stop();
  final rssAfter = ProcessInfo.currentRss;
  final peak = math.max(math.max(monitor.rssPeak, rssAfter), rssBefore);
  return (
    value: value,
    metrics: <String, Object?>{
      'ms': _ms(stopwatch.elapsedMicroseconds),
      'rss_before_mib': _mib(rssBefore),
      'rss_peak_mib': _mib(peak),
      'rss_delta_mib': _mib(peak - rssBefore),
      'rss_after_mib': _mib(rssAfter),
      'max_rss_after_mib': _mib(ProcessInfo.maxRss),
      if (disk != null) ...disk.snapshot(),
    },
  );
}

/// 多次运行的汇总：取中位数那次的其他指标，并保留每次的耗时。
Map<String, Object?> _summarizeRuns(List<Map<String, Object?>> runs) {
  if (runs.isEmpty) return const {};
  final sorted = [
    ...runs,
  ]..sort((left, right) => (left['ms']! as num).compareTo(right['ms']! as num));
  final median = sorted[sorted.length ~/ 2];
  final values = [for (final run in runs) (run['ms']! as num).toDouble()];
  final sortedValues = [...values]..sort();
  return {
    ...median,
    'ms': sortedValues[sortedValues.length ~/ 2],
    'ms_runs': values,
    'runs': runs.length,
  };
}

/// 一个 case 的完整测量。任何一步抛错都会先关库、删临时根目录再向上抛。
Future<Map<String, Object?>> _runCase({
  required String name,
  required _BenchConfig config,
  required Set<String> preexistingTempNames,
}) async {
  final caseWatch = Stopwatch()..start();
  final caseRoot = await Directory.systemTemp.createTemp(
    '$_caseRootPrefix${name}_',
  );
  final caseRootPath = caseRoot.path;
  final filesDir = p.join(caseRootPath, 'space');
  final dbPath = p.join(filesDir, 'zhixin.db');
  final assetsDir = Directory(p.join(filesDir, 'assets'));
  final imagesDir = Directory(p.join(filesDir, 'question_images'));
  RawDatabase? openedDb;
  _CountingDatabase? counting;
  var cleanupOk = false;
  late Map<String, Object?> result;
  try {
    await assetsDir.create(recursive: true);
    await imagesDir.create(recursive: true);
    final rssBeforeCase = ProcessInfo.currentRss;

    // 大库的数据生成放在独立 isolate 里；空库不写入任何业务行。
    Map<String, Object?> dataset;
    if (name == 'large') {
      final seedWatch = Stopwatch()..start();
      final summary = await Isolate.run(
        () => seedLargeLibrary(
          filesDir: filesDir,
          dbPath: dbPath,
          scale: config.scale,
          seededAt: _fixedNow,
        ),
      );
      seedWatch.stop();
      dataset = {
        ...summary,
        'seed_wall_ms': _ms(seedWatch.elapsedMicroseconds),
      };
    } else {
      dataset = emptyLargeLibrarySummary(config.scale.seed);
    }
    final rssAfterSeed = ProcessInfo.currentRss;
    final dbFile = File(dbPath);
    final dbFileBytes = await dbFile.exists() ? await dbFile.length() : 0;
    var dbSideBytes = 0;
    for (final suffix in zhixinDbSideFiles) {
      final side = File('$dbPath$suffix');
      if (await side.exists()) dbSideBytes += await side.length();
    }
    dataset = {
      ...dataset,
      'db_file_bytes': dbFileBytes,
      'db_file_mib': _mib(dbFileBytes),
      'db_side_bytes': dbSideBytes,
      'assets_dir_bytes': _dirBytes(assetsDir),
      'assets_dir_mib': _mib(_dirBytes(assetsDir)),
      'question_images_bytes': _dirBytes(imagesDir),
      'space_disk_bytes': _dirBytes(Directory(filesDir)),
      'case_root_bytes_before_ops': _dirBytes(caseRoot),
    };

    // 1. 冷打开与热打开。冷打开是第一次建库/打开该库路径；热打开关闭后重开，
    //    最后一次热打开保持打开，供后面的记录页、索引与导出使用。
    final coldOpen = await _measure(
      config.sampleInterval,
      () => openZhixinDatabase(path: dbPath, clock: () => _fixedNow),
    );
    await _closeQuietly(coldOpen.value);
    final warmRuns = <Map<String, Object?>>[];
    for (var run = 0; run < config.openWarmRuns; run++) {
      final warm = await _measure(
        config.sampleInterval,
        () => openZhixinDatabase(path: dbPath, clock: () => _fixedNow),
      );
      warmRuns.add(warm.metrics);
      if (run == config.openWarmRuns - 1) {
        openedDb = warm.value;
      } else {
        await warm.value.close();
      }
    }
    if (openedDb == null) {
      throw StateError('热打开没有留下可用的数据库连接');
    }
    final counted = _CountingDatabase(openedDb);
    counting = counted;
    openedDb = null;

    // 2. 记录页：先读一页（冷），再连续读同一页若干次取中位数；同时统计每次
    //    发出的生成查询与原始查询条数。
    Map<String, Object?>? records;
    if (config.recordsLimit > 0) {
      final runtime = testRuntime(filesDir: () => filesDir, dataEpoch: () => 0);
      final tasks = TaskRepository(counted, clock: () => _fixedNow);
      final tags = KnowledgeTagRepository(counted, clock: () => _fixedNow);
      final questions = QuestionRepository(
        counted,
        tags: tags,
        clock: () => _fixedNow,
      );
      final attempts = AttemptRepository(counted, clock: () => _fixedNow);
      final conversations = ConversationRepository(
        counted,
        clock: () => _fixedNow,
      );
      final memories = MemoryRepository(counted, clock: () => _fixedNow);
      final receipts = ActionReceiptRepository(counted, clock: () => _fixedNow);
      final learning = LearningService(
        questions: questions,
        attempts: attempts,
        conversations: conversations,
        tags: tags,
        memories: memories,
        receipts: receipts,
        tasks: tasks,
        ai: _UnusedAi(),
        context: ContextService(
          tasks: tasks,
          attempts: attempts,
          memories: memories,
          conversations: conversations,
          materials: MaterialRepository(counted, clock: () => _fixedNow),
          runtime: runtime,
        ),
        runtime: runtime,
        transactions: WriteTransactions(counted, clock: () => _fixedNow),
      );

      var selects = 0;
      var rawQueries = 0;
      var questionCount = 0;
      var recordCount = 0;
      var goalCount = 0;
      var tagCount = 0;
      var openDraftCount = 0;
      var lastAttemptCount = 0;

      Future<RecordsView> readPage() async {
        counted.resetCounts();
        final view = await learning.recordsView(limit: config.recordsLimit);
        selects = counted.selectGeneratedCalls;
        rawQueries = counted.rawQueryCalls;
        questionCount = view.questions.length;
        recordCount = view.records.length;
        goalCount = view.goals.length;
        tagCount = view.tags.length;
        openDraftCount = view.questions
            .where((q) => q.openDraft != null)
            .length;
        lastAttemptCount = view.questions
            .where((q) => q.lastAttempt != null)
            .length;
        return view;
      }

      final coldPage = await _measure(config.sampleInterval, readPage);
      final coldRows = {
        'sql_selects': selects,
        'sql_raw_queries': rawQueries,
        'questions': questionCount,
        'records': recordCount,
        'goals': goalCount,
        'tags': tagCount,
        'open_drafts': openDraftCount,
        'last_attempts': lastAttemptCount,
      };
      final warmPages = <Map<String, Object?>>[];
      for (var run = 0; run < config.recordsWarmRuns; run++) {
        final warm = await _measure(config.sampleInterval, readPage);
        warmPages.add({
          ...warm.metrics,
          'sql_selects': selects,
          'sql_raw_queries': rawQueries,
        });
      }
      records = {
        'limit': config.recordsLimit,
        'cold': {...coldRows, ...coldPage.metrics},
        'warm': _summarizeRuns(warmPages),
      };
    }

    // 3. 索引刷新：文本一路与（可选）假嵌入一路各建一个独立索引目录，量冷刷新、
    //    同存储热刷新与关闭后重开再刷新。索引目录位于 case 根目录下。
    Map<String, Object?>? index;
    if (config.indexEnabled) {
      index = {
        'text': await _runIndexMode(
          indexName: 'vector_index_text',
          withEmbedding: false,
          config: config,
          filesDir: filesDir,
          caseRootPath: caseRootPath,
          database: counted,
          preexistingTempNames: preexistingTempNames,
        ),
      };
      if (config.embed) {
        index['embed'] = await _runIndexMode(
          indexName: 'vector_index_embed',
          withEmbedding: true,
          config: config,
          filesDir: filesDir,
          caseRootPath: caseRootPath,
          database: counted,
          preexistingTempNames: preexistingTempNames,
        );
      }
    }

    // 4. 整包导出与恢复预检。导出走生产路径 exportPackageTo（文件流）；预检走
    //    inspectPackageFile，只在隔离暂存目录交接库与附件的路径，不在调用方
    //    持有包体或附件字节。
    final exportInspect = <String, Object?>{};
    {
      final outDir = Directory(p.join(caseRootPath, 'export'))
        ..createSync(recursive: true);
      final target = File(p.join(outDir.path, 'zhixin_large_library.zip'));
      final service = DataPackageService(
        filesDir: filesDir,
        dbPath: dbPath,
        appVersion: 'large-library-bench',
        schemaVersion: zhixinSchemaVersion,
        clock: () => _fixedNow,
      );
      final exportOp = await _measure(
        config.sampleInterval,
        () => service.exportPackageTo(target.path),
        disk: _DiskSampler(
          rootPath: caseRootPath,
          tempPrefixes: const [_exportTempPrefix, _exportBytesTempPrefix],
          tempDirs: [outDir.path],
          ignoreTempNames: preexistingTempNames,
        ),
      );
      final packageBytes = await target.length();
      final exportMetrics = <String, Object?>{
        ...exportOp.metrics,
        'package_bytes': packageBytes,
        'package_mib': _mib(packageBytes),
      };
      exportInspect['export'] = exportMetrics;

      final inspectOp = await _measure(
        config.sampleInterval,
        () => service.inspectPackageFile(target.path),
        disk: _DiskSampler(
          rootPath: caseRootPath,
          tempPrefixes: const [_precheckTempPrefix],
          ignoreTempNames: preexistingTempNames,
        ),
      );
      final inspection = inspectOp.value;
      final databaseBytes = inspection.databaseByteLength;
      final stagedAssetBytes = inspection.assets.values.fold<int>(
        0,
        (sum, asset) => sum + asset.bytes,
      );
      final stagedBytes = databaseBytes + stagedAssetBytes;
      // 导出把快照库副本留在临时目录里，直到改名发布后才删除；改名那一刻
      // 完整包体与快照库同时存在，因此这两个量之和就是导出临时磁盘的确定峰值。
      // 预检的 zhixin_package_check_ 同时保留暂存库与全部已校验附件；该目录
      // 在测量结束后才 dispose，采样峰值与这里的确定值可以互相核对。
      exportMetrics['snapshot_db_bytes'] = databaseBytes;
      exportMetrics['temp_peak_estimate_bytes'] = packageBytes + databaseBytes;
      exportMetrics['temp_peak_estimate_mib'] = _mib(
        packageBytes + databaseBytes,
      );
      exportInspect['restore_precheck'] = {
        ...inspectOp.metrics,
        'package_bytes': packageBytes,
        'schema_version': inspection.schemaVersion,
        'app_version': inspection.appVersion,
        'exported_at': inspection.exportedAt,
        'assets_count': inspection.assets.length,
        'row_count': inspection.rowCount,
        'database_bytes': databaseBytes,
        'staged_asset_bytes': stagedAssetBytes,
        'temp_peak_estimate_bytes': stagedBytes,
        'temp_peak_estimate_mib': _mib(stagedBytes),
        'expected_rows': inspection.expectedRows,
      };
      await inspection.dispose();
    }

    caseWatch.stop();
    result = {
      'case': name,
      'dataset': dataset,
      'rss_before_case_mib': _mib(rssBeforeCase),
      'rss_after_seed_mib': _mib(rssAfterSeed),
      'open': {'cold': coldOpen.metrics, 'warm': _summarizeRuns(warmRuns)},
      'export_inspect': exportInspect,
      'case_wall_ms': _ms(caseWatch.elapsedMicroseconds),
    };
    if (records != null) result['records'] = records;
    if (index != null) result['index'] = index;
  } finally {
    await _closeQuietly(counting);
    await _closeQuietly(openedDb);
    cleanupOk = await _deleteDirectoryWithRetry(caseRoot);
  }
  result['cleanup_ok'] = cleanupOk;
  return result;
}

/// 跑一种索引模式的冷刷新、热刷新与重开刷新；服务在返回前确保关闭。
Future<Map<String, Object?>> _runIndexMode({
  required String indexName,
  required bool withEmbedding,
  required _BenchConfig config,
  required String filesDir,
  required String caseRootPath,
  required _CountingDatabase database,
  required Set<String> preexistingTempNames,
}) async {
  final indexRoot = p.join(filesDir, indexName);
  SearchIndexService buildService() => SearchIndexService(
    repository: EvidenceRepository(database),
    initialClient: withEmbedding
        ? _FakeEmbeddingClient(
            EmbeddingModelSpec(
              id: 'bench-fake-embedding',
              dim: config.embedDim,
              provider: 'local',
            ),
          )
        : null,
    indexPath: indexRoot,
    clock: () => _fixedNow,
  );

  _DiskSampler disk() => _DiskSampler(
    rootPath: caseRootPath,
    tempDirs: [indexRoot],
    ignoreTempNames: preexistingTempNames,
  );

  var service = buildService();
  late Map<String, Object?> result;
  Map<String, Object?>? reopenOp;
  try {
    final coldOp = await _measure(
      config.sampleInterval,
      () => service.refresh(),
      disk: disk(),
    );
    final warmOp = await _measure(
      config.sampleInterval,
      () => service.refresh(),
      disk: disk(),
    );
    if (config.indexReopen) {
      await service.close();
      final reopenedService = buildService();
      service = reopenedService;
      final reopen = await _measure(
        config.sampleInterval,
        () => reopenedService.refresh(),
        disk: disk(),
      );
      reopenOp = {...reopen.metrics, ..._refreshCounts(reopen.value)};
    }
    result = {
      'index_dir': indexName,
      'embedding': withEmbedding,
      'embedding_dim': withEmbedding ? config.embedDim : 0,
      'cold_refresh': {...coldOp.metrics, ..._refreshCounts(coldOp.value)},
      'warm_refresh': {...warmOp.metrics, ..._refreshCounts(warmOp.value)},
    };
    if (reopenOp != null) result['reopen_refresh'] = reopenOp;
  } finally {
    await service.close();
  }
  final finalBytes = _dirBytes(Directory(indexRoot));
  // 服务关闭后直接读一次磁盘上的 collection 条目数：IndexRefreshResult 的
  // chunked 是“分块过的来源数”，条目数才是实际写入的分块/向量条数；文本一路
  // 没有嵌入客户端，stats() 不返回条目数，所以这里从同一目录只读打开取数。
  var entries = -1;
  var storedSources = -1;
  try {
    final spec = withEmbedding
        ? EmbeddingModelSpec(
            id: 'bench-fake-embedding',
            dim: config.embedDim,
            provider: 'local',
          )
        : textOnlyModelSpec;
    final reader = ZvecVectorIndex.open(
      rootPath: p.join(indexRoot, documentCollectionDirectoryName),
      spec: spec,
    );
    try {
      entries = reader.entryCount;
      storedSources = reader.sourceCount;
    } finally {
      reader.close();
    }
  } on Object {
    // 只读核对失败不影响本次耗时与内存结果，条目数留 -1 表示未取到。
  }
  return {
    ...result,
    'index_final_bytes': finalBytes,
    'index_final_mib': _mib(finalBytes),
    'entries': entries,
    'stored_sources': storedSources,
  };
}

Map<String, Object?> _refreshCounts(IndexRefreshResult result) => {
  'scanned': result.scanned,
  'content_read': result.contentRead,
  'chunked': result.chunked,
  'cleared': result.cleared,
  'text_written': result.textWritten,
  'embedded': result.embedded,
  'skipped': result.skipped,
  'late_skipped': result.lateSkipped,
  'failed': result.failed,
  'removed': result.removed,
  'total': result.total,
  'cached': result.cached,
  'failure': result.failure.name,
  if (result.sourceProblem != null) 'source_problem': result.sourceProblem,
  'embed_ms': result.embedMs,
  'write_ms': result.writeMs,
  'cleanup_ms': result.cleanupMs,
  'flush_ms': result.flushMs,
  'optimize_ms': result.optimizeMs,
  'optimized': result.optimized,
};

Future<Map<String, Object?>> _gitInfo() async {
  try {
    final commit = await Process.run('git', [
      'rev-parse',
      'HEAD',
    ], workingDirectory: Directory.current.path);
    if (commit.exitCode != 0) {
      return {'commit': null, 'dirty': null, 'dirty_entries': null};
    }
    final status = await Process.run('git', [
      'status',
      '--porcelain',
    ], workingDirectory: Directory.current.path);
    final entries = (status.stdout as String)
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .length;
    return {
      'commit': (commit.stdout as String).trim(),
      'dirty': status.exitCode == 0 ? entries > 0 : null,
      'dirty_entries': status.exitCode == 0 ? entries : null,
    };
  } on Object {
    return {'commit': null, 'dirty': null, 'dirty_entries': null};
  }
}

Map<String, Object?> _machineInfo() => {
  'os': Platform.operatingSystem,
  'os_version': Platform.operatingSystemVersion,
  'processors': Platform.numberOfProcessors,
  'dart_version': Platform.version.split(' ').first,
  'zvec_configured': (Platform.environment['ZVEC_LIBRARY_PATH'] ?? '')
      .trim()
      .isNotEmpty,
};

/// 系统临时目录里当前的一级目录名；用于排除用例开始前的目录并核对清理。
Set<String> _tempDirNames() {
  final root = Directory.systemTemp;
  if (!root.existsSync()) return {};
  try {
    return {
      for (final entity in root.listSync(followLinks: false))
        if (entity is Directory) p.basename(entity.path),
    };
  } on FileSystemException {
    return {};
  }
}

Future<bool> _deleteDirectoryWithRetry(Directory dir) async {
  const delays = [100, 200, 400, 800, 1200, 1600];
  for (var attempt = 0; attempt <= delays.length; attempt++) {
    try {
      if (!await dir.exists()) return true;
      await dir.delete(recursive: true);
      if (!await dir.exists()) return true;
    } on FileSystemException {
      // Windows 上索引句柄释放可能比关闭调用晚一步，退避后重试。
    }
    if (attempt == delays.length) return !await dir.exists();
    await Future<void>.delayed(Duration(milliseconds: delays[attempt]));
  }
  return !await dir.exists();
}

Future<void> _closeQuietly(RawDatabase? db) async {
  if (db == null) return;
  try {
    await db.close();
  } on Object {
    // 关闭失败时仍继续清理临时目录；真正的测量错误会在调用点抛出。
  }
}

int _dirBytes(Directory dir) {
  if (!dir.existsSync()) return 0;
  var bytes = 0;
  try {
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          bytes += entity.lengthSync();
        } on FileSystemException {
          // 正在写的临时文件可能读不到长度，跳过这一项。
        }
      }
    }
  } on FileSystemException {
    // 采样时目录可能刚被清理，忽略这一轮。
  }
  return bytes;
}

double _ms(int micros) => (micros / 100).round() / 10;

double _seconds(int micros) => (micros / 10000).round() / 100;

double _mib(int bytes) => (bytes / (1024 * 1024) * 10).round() / 10;
