/// 用本机回环 HTTP 服务测量批量嵌入的请求数与耗时，不访问外网。
///
/// 脚本直接调用生产索引刷新使用的 `runEmbeddingBatches` 与
/// `RemoteEmbeddingClient`，只把请求地址指向本机受控延迟的假服务；不读写
/// 数据库，不需要真实凭据。默认使用 16,304 个 320 字符的合成片段，与现有
/// 真实教材实验的片段数和最大片段长度相同，片段正文本身是合成数据。
///
/// 用法：
///   dart run tool/measure_embedding_batches.dart [选项]
///
/// 选项：
///   --chunks <片段数>             成功场景的片段数，默认 16304
///   --chars <单片段字符数>         成功场景每个合成片段的字符数，默认 320
///   --delay-ms <毫秒>             成功场景假服务每个请求的固定等待，默认 10
///   --window-chunks <片段数>       每多少片段调用一次批量执行；0 表示全部一起，
///                                 默认 96，对应 1024 维模型的生产向量窗口上限
///   --failure-chunks <片段数>      拒收与限流场景的片段数，默认 400
///   --failure-delay-ms <毫秒>      失败场景假服务的固定等待，默认 5
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:zhixin/application/embedding_batch.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/domain/rules/embedding.dart';

const _serverDim = 4;
const _serverMaxBatch = 20;
const _spec = EmbeddingModelSpec(
  id: 'local-batch-measure',
  dim: _serverDim,
  provider: 'local-test',
);

enum _Mode { success, rejectBatch, rateLimited }

class _Options {
  const _Options({
    required this.chunks,
    required this.chars,
    required this.delayMs,
    required this.windowChunks,
    required this.failureChunks,
    required this.failureDelayMs,
  });

  final int chunks;
  final int chars;
  final int delayMs;
  final int windowChunks;
  final int failureChunks;
  final int failureDelayMs;
}

int _intOption(List<String> args, String name, int fallback) {
  final index = args.indexOf(name);
  if (index < 0) return fallback;
  if (index + 1 >= args.length) {
    throw FormatException('$name 缺少数值');
  }
  final value = int.tryParse(args[index + 1]);
  if (value == null) throw FormatException('$name 不是整数：${args[index + 1]}');
  return value;
}

_Options _parse(List<String> args) => _Options(
  chunks: _intOption(args, '--chunks', 16304),
  chars: _intOption(args, '--chars', 320),
  delayMs: _intOption(args, '--delay-ms', 10),
  windowChunks: _intOption(args, '--window-chunks', 96),
  failureChunks: _intOption(args, '--failure-chunks', 400),
  failureDelayMs: _intOption(args, '--failure-delay-ms', 5),
);

List<({String hash, String text})> _makeJobs(int count, int chars) => [
  for (var index = 0; index < count; index++)
    (
      hash: 'h$index',
      text: '${index.toString().padLeft(6, '0')}${'x' * (chars - 6)}',
    ),
];

class _RequestRecord {
  const _RequestRecord({
    required this.inputs,
    required this.chars,
    required this.startUs,
    required this.endUs,
    required this.status,
  });

  final int inputs;
  final int chars;
  final int startUs;
  final int endUs;
  final int status;
}

class _FakeEmbeddingServer {
  HttpServer? _server;
  _Mode _mode = _Mode.success;
  Duration _delay = Duration.zero;
  final Stopwatch _clock = Stopwatch();
  final List<_RequestRecord> records = [];
  int _active = 0;
  int maxActive = 0;
  int rejectedOversize = 0;

  String get endpoint => 'http://127.0.0.1:${_server!.port}/v1';

  Future<void> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((request) async {
      await _handle(request);
    });
  }

  Future<void> close() async {
    await _server?.close(force: true);
  }

  void reset({required _Mode mode, required Duration delay}) {
    _mode = mode;
    _delay = delay;
    records.clear();
    _active = 0;
    maxActive = 0;
    rejectedOversize = 0;
    _clock
      ..reset()
      ..start();
  }

  Future<void> _handle(HttpRequest request) async {
    final startUs = _clock.elapsedMicroseconds;
    final body = await utf8.decoder.bind(request).join();
    final decoded = jsonDecode(body) as Map<String, Object?>;
    final inputs = (decoded['input'] as List).cast<String>();
    final chars = inputs.fold<int>(0, (sum, text) => sum + text.length);
    _active++;
    if (_active > maxActive) maxActive = _active;
    var status = 200;
    await Future<void>.delayed(_delay);
    Object? payload;
    if (inputs.length > _serverMaxBatch) {
      status = 400;
      rejectedOversize++;
      payload = {
        'error': {'message': 'batch has more than $_serverMaxBatch inputs'},
      };
    } else if (_mode == _Mode.rateLimited) {
      status = 429;
      payload = {
        'error': {'message': 'rate limited by local measurement server'},
      };
    } else if (_mode == _Mode.rejectBatch && inputs.length > 1) {
      status = 500;
      payload = {
        'error': {'message': 'batch rejected by local measurement server'},
      };
    } else {
      payload = {
        'data': [
          for (var index = 0; index < inputs.length; index++)
            {
              'index': index,
              'embedding': [1.0, 0.0, 0.0, 0.0],
            },
        ],
        'usage': {
          'prompt_tokens': inputs.length,
          'total_tokens': inputs.length,
        },
      };
    }
    // 先记账再回包，保证脚本看到响应返回时不会漏掉最后一条记录。
    final endUs = _clock.elapsedMicroseconds;
    _active--;
    records.add(
      _RequestRecord(
        inputs: inputs.length,
        chars: chars,
        startUs: startUs,
        endUs: endUs,
        status: status,
      ),
    );
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(payload));
    await request.response.close();
  }
}

class _RunResult {
  const _RunResult({
    required this.policy,
    required this.windowChunks,
    required this.chunks,
    required this.totalWallMs,
    required this.firstBatchDoneMs,
    required this.firstWaveDoneMs,
    required this.firstWaveChunks,
    required this.firstWindowDoneMs,
    required this.vectors,
    required this.sourceDown,
    required this.records,
    required this.maxActive,
    required this.rejectedOversize,
  });

  final EmbeddingBatchPolicy policy;
  final int windowChunks;
  final int chunks;
  final double totalWallMs;
  final double? firstBatchDoneMs;
  final double? firstWaveDoneMs;
  final int firstWaveChunks;
  final double? firstWindowDoneMs;
  final int vectors;
  final bool sourceDown;
  final List<_RequestRecord> records;
  final int maxActive;
  final int rejectedOversize;
}

Future<_RunResult> _runPolicy({
  required _FakeEmbeddingServer server,
  required EmbeddingBatchPolicy policy,
  required List<({String hash, String text})> jobs,
  required int windowChunks,
  required _Mode mode,
  required Duration delay,
}) async {
  server.reset(mode: mode, delay: delay);
  final client = RemoteEmbeddingClient(
    spec: _spec,
    credentials: () async => (endpoint: server.endpoint, apiKey: 'local-only'),
  );
  final vectors = <String, List<double>>{};
  var sourceDown = false;
  double? firstWindowDoneMs;
  final watch = Stopwatch()..start();
  try {
    if (windowChunks <= 0) {
      final outcome = await runEmbeddingBatches(
        embedder: client,
        missing: jobs,
        writeCache: false,
        ensureCurrent: () {},
        policy: policy,
      );
      vectors.addAll(outcome.vectors);
      sourceDown = outcome.sourceDown != null;
    } else {
      for (var start = 0; start < jobs.length; start += windowChunks) {
        final end = start + windowChunks < jobs.length
            ? start + windowChunks
            : jobs.length;
        final outcome = await runEmbeddingBatches(
          embedder: client,
          missing: jobs.sublist(start, end),
          writeCache: false,
          ensureCurrent: () {},
          policy: policy,
        );
        vectors.addAll(outcome.vectors);
        sourceDown = sourceDown || outcome.sourceDown != null;
        if (start == 0) {
          firstWindowDoneMs = watch.elapsedMicroseconds / 1000;
        }
        if (outcome.sourceDown != null) break;
      }
    }
    watch.stop();
  } finally {
    client.dispose();
  }

  final records = List<_RequestRecord>.of(server.records);
  final originUs = records.isEmpty
      ? 0
      : records
            .map((record) => record.startUs)
            .reduce((left, right) => left < right ? left : right);
  final successEnds = [
    for (final record in records)
      if (record.status == 200) record.endUs,
  ]..sort();
  final sortedEnds = records.map((record) => record.endUs).toList()..sort();
  final wave = records.length < policy.concurrency
      ? records.length
      : policy.concurrency;
  final byEnd = List<_RequestRecord>.of(records)
    ..sort((left, right) => left.endUs.compareTo(right.endUs));
  return _RunResult(
    policy: policy,
    windowChunks: windowChunks,
    chunks: jobs.length,
    totalWallMs: watch.elapsedMicroseconds / 1000,
    firstBatchDoneMs: successEnds.isEmpty
        ? null
        : (successEnds.first - originUs) / 1000,
    firstWaveDoneMs: sortedEnds.isEmpty || wave == 0
        ? null
        : (sortedEnds[wave - 1] - originUs) / 1000,
    firstWaveChunks: wave == 0
        ? 0
        : byEnd.take(wave).fold(0, (sum, record) => sum + record.inputs),
    firstWindowDoneMs: firstWindowDoneMs,
    vectors: vectors.length,
    sourceDown: sourceDown,
    records: records,
    maxActive: server.maxActive,
    rejectedOversize: server.rejectedOversize,
  );
}

String _policyName(EmbeddingBatchPolicy policy) {
  if (policy.maxItems == 10 &&
      policy.maxChars == 4000 &&
      policy.concurrency == 4 &&
      policy.batchAttempts == 2) {
    return '当前（10 条/4000 字符/4 并发）';
  }
  if (policy.maxItems == 20 &&
      policy.maxChars == 8000 &&
      policy.concurrency == 4 &&
      policy.batchAttempts == 2) {
    return '候选（20 条/8000 字符/4 并发）';
  }
  return '${policy.maxItems} 条/${policy.maxChars} 字符/${policy.concurrency} 并发';
}

const _currentPolicy = EmbeddingBatchPolicy(
  maxItems: 10,
  maxChars: 4000,
  concurrency: 4,
  batchAttempts: 2,
);

String _histogram(_RunResult result) {
  final counts = <int, int>{};
  for (final record in result.records) {
    counts.update(record.inputs, (value) => value + 1, ifAbsent: () => 1);
  }
  final keys = counts.keys.toList()
    ..sort((left, right) => right.compareTo(left));
  return [for (final key in keys) '$key×${counts[key]}'].join('，');
}

String _ms(double? value) => value == null ? '—' : value.toStringAsFixed(1);

void _printSuccessScenario({
  required String title,
  required List<_RunResult> results,
  required int delayMs,
  required int windowChunks,
}) {
  stdout.writeln(
    '### $title（假服务固定延迟 ${delayMs}ms，窗口 ${windowChunks == 0 ? '无' : '$windowChunks 片段'}）',
  );
  stdout.writeln('');
  stdout.writeln(
    '| 策略 | 片段 | 请求 | 批次分布（条×次数） | 最大单批字符 | 最大并发 | 总墙钟 ms | 首批完成 ms | 首波完成 ms | 首波片段 | 首窗完成 ms | 返回向量 | 超限拒收 |',
  );
  stdout.writeln(
    '|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|',
  );
  for (final result in results) {
    final maxChars = result.records.isEmpty
        ? 0
        : result.records
              .map((record) => record.chars)
              .reduce((left, right) => left > right ? left : right);
    stdout.writeln(
      '| ${_policyName(result.policy)} | ${result.chunks} | ${result.records.length} | ${_histogram(result)} | $maxChars | ${result.maxActive} | ${result.totalWallMs.toStringAsFixed(1)} | ${_ms(result.firstBatchDoneMs)} | ${_ms(result.firstWaveDoneMs)} | ${result.firstWaveChunks} | ${_ms(result.firstWindowDoneMs)} | ${result.vectors} | ${result.rejectedOversize} |',
    );
  }
  stdout.writeln('');
}

void _printFailureScenario({
  required List<_RunResult> results,
  required int delayMs,
  required _Mode mode,
}) {
  final label = switch (mode) {
    _Mode.rejectBatch => '批量请求被拒（多条请求返回 500，单条成功）',
    _Mode.rateLimited => '来源限流（全部请求返回 429）',
    _Mode.success => '成功',
  };
  stdout.writeln('### $label（片段 ${results.first.chunks}，固定延迟 ${delayMs}ms）');
  stdout.writeln('');
  stdout.writeln(
    '| 策略 | 请求 | 批量请求 | 单条请求 | 最大并发 | 总墙钟 ms | 返回向量 | 来源错误 | 超限拒收 |',
  );
  stdout.writeln('|---|---:|---:|---:|---:|---:|---:|---|---:|');
  for (final result in results) {
    final batchRequests = result.records
        .where((record) => record.inputs > 1)
        .length;
    final singleRequests = result.records.length - batchRequests;
    stdout.writeln(
      '| ${_policyName(result.policy)} | ${result.records.length} | $batchRequests | $singleRequests | ${result.maxActive} | ${result.totalWallMs.toStringAsFixed(1)} | ${result.vectors} | ${result.sourceDown ? '有' : '无'} | ${result.rejectedOversize} |',
    );
  }
  stdout.writeln('');
}

Future<void> main(List<String> args) async {
  final options = _parse(args);
  final server = _FakeEmbeddingServer();
  await server.start();
  try {
    final jobs = _makeJobs(options.chunks, options.chars);
    // 先跑一轮不计入结果的小样本，预热 JIT、HTTP 连接与异常路径，减少第一组
    // 的冷启动开销被误读成当前批量参数的延迟。
    final warmupJobs = _makeJobs(80, options.chars);
    for (final policy in const [
      _currentPolicy,
      EmbeddingBatchPolicy.production,
    ]) {
      for (final mode in _Mode.values) {
        await _runPolicy(
          server: server,
          policy: policy,
          jobs: mode == _Mode.success ? warmupJobs : warmupJobs.sublist(0, 8),
          windowChunks: 0,
          mode: mode,
          delay: const Duration(milliseconds: 1),
        );
      }
    }
    final success = <_RunResult>[];
    for (final policy in const [
      _currentPolicy,
      EmbeddingBatchPolicy.production,
    ]) {
      success.add(
        await _runPolicy(
          server: server,
          policy: policy,
          jobs: jobs,
          windowChunks: options.windowChunks,
          mode: _Mode.success,
          delay: Duration(milliseconds: options.delayMs),
        ),
      );
    }
    stdout.writeln(
      '合成工作量：${options.chunks} 个片段，每个 ${options.chars} 字符，共 ${options.chunks * options.chars} 字符；',
    );
    stdout.writeln('正文是合成的，只有片段数与最大片段长度参照真实教材实验。');
    stdout.writeln('');
    _printSuccessScenario(
      title: '全部成功',
      results: success,
      delayMs: options.delayMs,
      windowChunks: options.windowChunks,
    );

    final failureJobs = _makeJobs(options.failureChunks, options.chars);
    final rejected = <_RunResult>[];
    final limited = <_RunResult>[];
    for (final policy in const [
      _currentPolicy,
      EmbeddingBatchPolicy.production,
    ]) {
      rejected.add(
        await _runPolicy(
          server: server,
          policy: policy,
          jobs: failureJobs,
          windowChunks: 0,
          mode: _Mode.rejectBatch,
          delay: Duration(milliseconds: options.failureDelayMs),
        ),
      );
      limited.add(
        await _runPolicy(
          server: server,
          policy: policy,
          jobs: failureJobs,
          windowChunks: 0,
          mode: _Mode.rateLimited,
          delay: Duration(milliseconds: options.failureDelayMs),
        ),
      );
    }
    _printFailureScenario(
      results: rejected,
      delayMs: options.failureDelayMs,
      mode: _Mode.rejectBatch,
    );
    _printFailureScenario(
      results: limited,
      delayMs: options.failureDelayMs,
      mode: _Mode.rateLimited,
    );
  } finally {
    await server.close();
  }
}
