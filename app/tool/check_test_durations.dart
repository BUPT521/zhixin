/// 读 `flutter test --reporter json` 的输出，核对单个用例文件与一次 `flutter test`
/// 调用的耗时。
///
/// CONTRIBUTING 第 7 节规定全量测试四分钟以内、单个用例文件不超过 100 秒。CI 在
/// 跑完测试之后用它把这两条规则执行掉：事件里每个用例文件都有“开始装载”与
/// “最后一个用例结束”两个时刻，两者之差就是这份文件的耗时；一次调用的耗时取
/// `flutter test` 命令的墙钟时间，由调用方传进来，CI 分片运行时核对的就是这一片。
/// 超过上限时打印最慢的文件并以非零退出码失败，测试本身的失败信息也从同一份
/// 事件里打印出来。整组被跳过的用例（例如没有 ZVEC_LIBRARY_PATH 时的契约用例与
/// 冒烟用例）同样从这份事件里统计并打印，跳过的个数写进汇总行；跳过只进报告，
/// 不参与通过与否的判断，退出码规则保持不变。
///
/// 用法：
///   dart run tool/check_test_durations.dart <事件文件> [选项]
///
/// 选项：
///   --file-seconds <秒>     单个用例文件的耗时上限；不给时不检查文件耗时
///   --total-seconds <秒>    一次调用的墙钟耗时上限；不给时不检查调用耗时
///   --elapsed-seconds <秒>  这次 flutter test 的墙钟耗时，配合上限使用
///   --slowest <个数>        打印最慢的几份文件，默认 10
///
/// 退出码：0 通过；1 有用例失败或耗时超限；2 参数或事件文件不可用。
library;

import 'dart:convert';
import 'dart:io';

const String _usage = '''
用法：dart run tool/check_test_durations.dart <事件文件> [选项]

选项：
  --file-seconds <秒>     单个用例文件的耗时上限
  --total-seconds <秒>    一次调用的墙钟耗时上限
  --elapsed-seconds <秒>  这次 flutter test 的墙钟耗时
  --slowest <个数>        打印最慢的几份文件，默认 10''';

Future<void> main(List<String> args) async {
  final options = _parseOptions(args);
  if (options == null) {
    exitCode = 2;
    return;
  }
  final eventPath = options.eventPath;
  if (eventPath == null) {
    stderr.writeln(_usage);
    exitCode = 2;
    return;
  }
  final fileSeconds = options.fileSeconds;
  final totalSeconds = options.totalSeconds;
  final elapsedSeconds = options.elapsedSeconds;
  if (totalSeconds != null && elapsedSeconds == null) {
    stderr.writeln('给了 --total-seconds 就要同时给 --elapsed-seconds');
    exitCode = 2;
    return;
  }

  final eventFile = File(eventPath);
  if (!await eventFile.exists()) {
    stderr.writeln('找不到事件文件：$eventPath');
    exitCode = 2;
    return;
  }
  final report = _TestReport.parse(await eventFile.readAsLines());
  if (report.suites.isEmpty) {
    stderr.writeln('事件文件里没有用例文件：$eventPath');
    exitCode = 2;
    return;
  }

  final durations = report.suiteDurations();
  final failures = report.failures;
  final skipped = report.skipped;
  final problems = <String>[];

  if (failures.isNotEmpty) {
    stdout.writeln('失败的用例（${failures.length} 个）：');
    for (final failure in failures) {
      stdout.writeln('  ${failure.name}');
      final detail = failure.detail.trim();
      if (detail.isNotEmpty) {
        stdout.writeln('    ${detail.replaceAll('\n', '\n    ')}');
      }
      if (failure.location.isNotEmpty) {
        stdout.writeln('    位置：${failure.location}');
      }
    }
    problems.add('有 ${failures.length} 个用例没有通过');
  }

  if (skipped.isNotEmpty) {
    stdout.writeln('跳过的用例（${skipped.length} 个）：');
    for (final entry in skipped) {
      stdout.writeln('  ${entry.name}  ${_displayPath(entry.suite)}');
      if (entry.reason.isNotEmpty) {
        stdout.writeln('    原因：${entry.reason}');
      }
    }
  }

  if (fileSeconds != null) {
    final limit = fileSeconds * 1000;
    final over = [
      for (final entry in durations.entries)
        if (entry.value > limit) entry,
    ]..sort((left, right) => right.value.compareTo(left.value));
    if (over.isNotEmpty) {
      for (final entry in over) {
        problems.add(
          '${_displayPath(entry.key)} 用了 ${_seconds(entry.value)} 秒，'
          '超过单个文件上限 $fileSeconds 秒',
        );
      }
    }
  }

  if (totalSeconds != null && elapsedSeconds! > totalSeconds) {
    problems.add('这次 flutter test 用了 $elapsedSeconds 秒，超过上限 $totalSeconds 秒');
  }

  final slowest = durations.entries.toList()
    ..sort((left, right) => right.value.compareTo(left.value));
  final shown = slowest.take(options.slowest).toList();
  stdout.writeln(
    '共 ${report.suites.length} 个用例文件，跳过的用例 ${skipped.length} 个；'
    '最慢的 ${shown.length} 份：',
  );
  for (final entry in shown) {
    stdout.writeln('  ${_seconds(entry.value)} 秒  ${_displayPath(entry.key)}');
  }
  if (fileSeconds != null) {
    stdout.writeln('单个文件上限：$fileSeconds 秒');
  }
  if (totalSeconds != null) {
    stdout.writeln('这次调用耗时：$elapsedSeconds 秒，上限 $totalSeconds 秒');
  }

  if (problems.isNotEmpty) {
    for (final problem in problems) {
      stdout.writeln('没有通过：$problem');
    }
    exitCode = 1;
    return;
  }
  stdout.writeln('时长门禁通过');
}

String _seconds(int milliseconds) => (milliseconds / 1000).toStringAsFixed(1);

String _displayPath(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.indexOf('/test/');
  return index >= 0 ? normalized.substring(index + 1) : normalized;
}

/// 命令行参数：事件文件与三个上限，以及打印几份最慢的文件。
final class _Options {
  const _Options({
    required this.eventPath,
    required this.fileSeconds,
    required this.totalSeconds,
    required this.elapsedSeconds,
    required this.slowest,
  });

  final String? eventPath;
  final int? fileSeconds;
  final int? totalSeconds;
  final int? elapsedSeconds;
  final int slowest;
}

_Options? _parseOptions(List<String> args) {
  String? eventPath;
  int? fileSeconds;
  int? totalSeconds;
  int? elapsedSeconds;
  var slowest = 10;
  for (var index = 0; index < args.length; index++) {
    final arg = args[index];
    if (!arg.startsWith('--')) {
      eventPath = arg;
      continue;
    }
    switch (arg) {
      case '--file-seconds':
      case '--total-seconds':
      case '--elapsed-seconds':
      case '--slowest':
        if (index + 1 >= args.length) {
          stderr.writeln('选项 $arg 缺少参数值');
          return null;
        }
        final raw = args[++index];
        final value = int.tryParse(raw);
        if (value == null) {
          stderr.writeln('选项 $arg 的参数必须是整数：$raw');
          return null;
        }
        switch (arg) {
          case '--file-seconds':
            fileSeconds = value;
          case '--total-seconds':
            totalSeconds = value;
          case '--elapsed-seconds':
            elapsedSeconds = value;
          case '--slowest':
            slowest = value;
        }
      default:
        stderr.writeln('不认识的选项：$arg');
        return null;
    }
  }
  if (slowest < 0) {
    stderr.writeln('--slowest 不能为负数：$slowest');
    return null;
  }
  return _Options(
    eventPath: eventPath,
    fileSeconds: fileSeconds,
    totalSeconds: totalSeconds,
    elapsedSeconds: elapsedSeconds,
    slowest: slowest,
  );
}

/// 一份失败用例：名称与错误说明。
final class _Failure {
  const _Failure({required this.name, this.detail = '', this.location = ''});

  final String name;
  final String detail;
  final String location;
}

/// 一份被跳过的用例：名称、所属用例文件与跳过原因。
final class _Skipped {
  const _Skipped({required this.name, required this.suite, this.reason = ''});

  final String name;
  final String suite;
  final String reason;
}

/// `flutter test --reporter json` 的事件汇总。
///
/// 只读这几类事件：`suite` 给出文件路径，`testStart` 给出每个用例所属文件与开始
/// 时刻，`testDone` 给出结束时刻、结果与是否跳过；`error` 补上失败原因，消息类事件
/// 里 `messageType` 为 `skip` 的补上跳过原因。非 JSON 行（例如 `flutter pub get`
/// 的输出）直接跳过，不参与统计。
final class _TestReport {
  _TestReport();

  final Map<int, String> suites = {};
  final Map<int, int> _suiteStarted = {};
  final Map<int, int> _suiteFinished = {};
  final Map<int, int> _testSuite = {};
  final Map<int, String> _testName = {};
  final Map<int, String> _testError = {};
  final Map<int, String> _testLocation = {};
  final Set<int> _failed = {};
  final Map<int, String> _failedTestName = {};
  final Set<int> _skipped = {};
  final Map<int, String> _skipReason = {};
  bool _done = false;
  bool _success = true;

  static _TestReport parse(List<String> lines) {
    final report = _TestReport();
    for (final line in lines) {
      final trimmed = line.trim();
      if (!trimmed.startsWith('{')) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(trimmed);
      } on FormatException {
        continue;
      }
      if (decoded is! Map<String, Object?>) continue;
      report._apply(decoded);
    }
    return report;
  }

  void _apply(Map<String, Object?> event) {
    switch (event['type']) {
      case 'suite':
        final suite = event['suite'];
        if (suite is Map) {
          final id = (suite['id'] as num?)?.toInt();
          final path = suite['path'];
          if (id != null && path is String) suites[id] = path;
        }
      case 'testStart':
        final test = event['test'];
        final time = (event['time'] as num?)?.toInt();
        if (test is Map && time != null) {
          final id = (test['id'] as num?)?.toInt();
          final suiteId = (test['suiteID'] as num?)?.toInt();
          final name = test['name'];
          if (id != null) {
            if (name is String) _testName[id] = name;
            if (suiteId != null) {
              _testSuite[id] = suiteId;
              final started = _suiteStarted[suiteId];
              if (started == null || time < started) {
                _suiteStarted[suiteId] = time;
              }
            }
            // 声明式跳过（`test(..., skip: '原因')`）的原因写在 metadata 里；
            // 运行期调用 markTestSkipped 的原因走下面的 skip 消息。
            final metadata = test['metadata'];
            if (metadata is Map) {
              final reason = metadata['skipReason'];
              if (metadata['skip'] == true &&
                  reason is String &&
                  reason.isNotEmpty) {
                _skipReason[id] = reason;
              }
            }
          }
        }
      case 'testDone':
        final id = (event['testID'] as num?)?.toInt();
        final time = (event['time'] as num?)?.toInt();
        final suiteId = id == null ? null : _testSuite[id];
        if (suiteId != null && time != null) {
          final finished = _suiteFinished[suiteId];
          if (finished == null || time > finished) {
            _suiteFinished[suiteId] = time;
          }
        }
        if (id != null &&
            (event['result'] == 'failure' || event['result'] == 'error')) {
          _failed.add(id);
          _failedTestName[id] = _testName[id] ?? '用例 $id';
        }
        // `hidden` 为真的 event 是装载用例文件本身的伪用例，不计入跳过。
        if (id != null && event['skipped'] == true && event['hidden'] != true) {
          _skipped.add(id);
        }
      case 'message' || 'print':
        final id = (event['testID'] as num?)?.toInt();
        final type = event['messageType'] ?? event['message-type'];
        final message = event['message'] ?? event['text'];
        if (id != null && message is String && type != 'skip') {
          _recordLocation(id, message);
        }
        if (id != null && type == 'skip' && message is String) {
          final reason = message.startsWith('Skip: ')
              ? message.substring('Skip: '.length)
              : message;
          if (reason.trim().isNotEmpty) {
            _skipReason.putIfAbsent(id, () => reason.trim());
          }
        }
      case 'error':
        final id = (event['testID'] as num?)?.toInt();
        final error = event['error'];
        if (id != null && error is String) {
          final stack = event['stackTrace'];
          if (stack is String) _recordLocation(id, stack);
          _testError[id] = error;
          _failedTestName[id] = _testName[id] ?? '用例 $id';
          _failed.add(id);
        }
      case 'done':
        _done = true;
        _success = event['success'] == true;
    }
  }

  // Flutter 组件测试常把异常栈放在 print 事件，error 只提示查看此前输出。
  // 只提取当前用例文件的行列，不转发调试输出、绝对路径或其他用例的栈。
  void _recordLocation(int id, String message) {
    if (_testLocation.containsKey(id) || !message.contains('_test.dart:')) {
      return;
    }
    final path = suites[_testSuite[id]];
    if (path == null) return;
    final file = _displayPath(path);
    if (!file.startsWith('test/')) return;
    final match = RegExp(RegExp.escape(file) + r':\d+:\d+')
        .firstMatch(message.replaceAll('\\', '/'));
    if (match != null) _testLocation[id] = match[0]!;
  }

  /// 每个用例文件从开始装载到最后一个用例结束的毫秒数。
  Map<String, int> suiteDurations() {
    final durations = <String, int>{};
    for (final entry in suites.entries) {
      final started = _suiteStarted[entry.key];
      final finished = _suiteFinished[entry.key];
      if (started == null || finished == null || finished < started) continue;
      durations[entry.value] = finished - started;
    }
    return durations;
  }

  /// 被跳过的用例，按用例文件与名称排序；原因取声明式跳过的 metadata 或运行期
  /// 的 skip 消息，两者都没有时留空，不猜。
  List<_Skipped> get skipped {
    final entries = [
      for (final id in _skipped)
        _Skipped(
          name: _testName[id] ?? '用例 $id',
          suite: suites[_testSuite[id]] ?? '',
          reason: _skipReason[id] ?? '',
        ),
    ];
    entries.sort((left, right) {
      final bySuite = left.suite.compareTo(right.suite);
      return bySuite != 0 ? bySuite : left.name.compareTo(right.name);
    });
    return entries;
  }

  /// 没有通过的用例；测试进程本身失败但没有具体用例时给一条汇总说明。
  List<_Failure> get failures {
    final failures = [
      for (final id in _failed)
        _Failure(
          name: _failedTestName[id] ?? '用例 $id',
          detail: _testError[id] ?? '',
          location: _testLocation[id] ?? '',
        ),
    ];
    if (failures.isEmpty && _done && !_success) {
      return const [_Failure(name: '测试进程报告失败，没有具体用例信息')];
    }
    return failures;
  }
}
