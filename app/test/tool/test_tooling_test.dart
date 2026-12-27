import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../tool/test_shards.dart';

/// 定位当前 Flutter SDK 自带的 dart 可执行文件，避开 Windows 上 dart.bat 的启动开销。
String _findDartExecutable() {
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    final candidate = File(
      p.join(
        dir.path,
        'cache',
        'dart-sdk',
        'bin',
        Platform.isWindows ? 'dart.exe' : 'dart',
      ),
    );
    if (candidate.existsSync()) return candidate.path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return Platform.isWindows ? 'dart.bat' : 'dart';
}

Future<ProcessResult> _runTool(
  String dartExe,
  String packageConfig,
  String scriptPath,
  List<String> args, {
  String? workingDirectory,
}) => Process.run(
  dartExe,
  ['--packages=$packageConfig', scriptPath, ...args],
  workingDirectory: workingDirectory,
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);

/// 为轻量工具脚本编译一次性内核快照，避免多条命令行用例重复触发 JIT 启动解析。
Future<String> _compileKernel(
  String dartExe,
  String packageConfig,
  String sourcePath,
  Directory tempDir,
  String name,
) async {
  final outPath = p.join(tempDir.path, '$name.dill');
  final result = await Process.run(
    dartExe,
    [
      'compile',
      'kernel',
      '--packages=$packageConfig',
      '-o',
      outPath,
      sourcePath,
    ],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (result.exitCode != 0) {
    throw StateError('编译 $sourcePath 失败：\n${result.stdout}\n${result.stderr}');
  }
  return outPath;
}

void main() {
  late String dartExe;
  late String appRoot;
  late String packageConfig;
  late Directory kernelDir;
  late String shardsScript;
  late String durationsScript;

  setUpAll(() async {
    dartExe = _findDartExecutable();
    appRoot = Directory.current.path;
    packageConfig = p.join(appRoot, '.dart_tool', 'package_config.json');
    kernelDir = await Directory.systemTemp.createTemp('zhixin_test_tooling_');
    final compiled = await Future.wait([
      _compileKernel(
        dartExe,
        packageConfig,
        p.join(appRoot, 'tool', 'test_shards.dart'),
        kernelDir,
        'test_shards',
      ),
      _compileKernel(
        dartExe,
        packageConfig,
        p.join(appRoot, 'tool', 'check_test_durations.dart'),
        kernelDir,
        'check_test_durations',
      ),
    ]);
    shardsScript = compiled[0];
    durationsScript = compiled[1];
  });

  tearDownAll(() {
    if (kernelDir.existsSync()) kernelDir.deleteSync(recursive: true);
  });

  group('test_shards.dart · shardTestFiles 纯逻辑', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('zhixin_shards_unit_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    String createSizedFile(String name, int bytes) {
      final file = File(p.join(tempDir.path, name));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(List<int>.filled(bytes, 0x61));
      return file.path;
    }

    test('空文件列表返回指定数量的空分片', () {
      expect(shardTestFiles(const [], 3), [<String>[], <String>[], <String>[]]);
    });

    test('按字节数降序贪心分配到当前最轻的分片且片内按路径排序', () {
      final f100 = createSizedFile('a_100_test.dart', 100);
      final f60 = createSizedFile('b_60_test.dart', 60);
      final f50 = createSizedFile('c_50_test.dart', 50);
      final f40 = createSizedFile('d_40_test.dart', 40);
      final f10 = createSizedFile('e_10_test.dart', 10);

      // 分配顺序：100→片0(100)，60→片1(60)，50→片1(110)，40→片0(140)，10→片1(120)。
      final shards = shardTestFiles([f10, f40, f50, f60, f100], 2);
      expect(shards, [
        [f100, f40]..sort(),
        [f60, f50, f10]..sort(),
      ]);
    });

    test('先分配界面测试，避免两组界面操作集中在同一片', () {
      final data = createSizedFile('data_test.dart', 100);
      final first = createSizedFile(p.join('test', 'ui', 'a_test.dart'), 60);
      final second = createSizedFile(p.join('test', 'ui', 'b_test.dart'), 40);
      final other = createSizedFile('other_test.dart', 20);
      final files = [data, first, other, second];

      final shards = shardTestFiles(files, 2);
      expect(shards, [
        [first, other]..sort(),
        [second, data]..sort(),
      ]);
      expect(shardTestFiles(files.reversed.toList(), 2), shards);
    });

    test('字节数相同时按路径升序稳定分配，分片结果可重复', () {
      final z = createSizedFile('z_test.dart', 32);
      final a = createSizedFile('a_test.dart', 32);
      final m = createSizedFile('m_test.dart', 32);

      final first = shardTestFiles([z, a, m], 2);
      final second = shardTestFiles([m, z, a], 2);
      // 排序后 a→片0，m→片1，z→片0；片内再按路径排序。
      expect(first, [
        [a, z],
        [m],
      ]);
      expect(second, first);
    });

    test('总片数为 1 时全部落入第 0 片；总片数大于文件数时多余分片为空', () {
      final a = createSizedFile('a_test.dart', 10);
      final b = createSizedFile('b_test.dart', 20);

      expect(shardTestFiles([b, a], 1), [
        [a, b],
      ]);
      expect(shardTestFiles([a, b], 4), [
        [b],
        [a],
        <String>[],
        <String>[],
      ]);
    });
  });

  group('test_shards.dart · 命令行参数与目录校验', () {
    late Directory workDir;

    setUp(() {
      workDir = Directory.systemTemp.createTempSync('zhixin_shards_cli_');
    });

    tearDown(() {
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    });

    void writeTestFile(String relativePath, int bytes) {
      final file = File(p.join(workDir.path, relativePath));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(List<int>.filled(bytes, 0x20));
    }

    test('缺少 --shard 或参数非法时返回退出码 2 并说明原因', () async {
      final cases = [
        (args: <String>[], expected: '必须用 --shard 指定片号'),
        (args: ['--shard'], expected: '必须用 --shard 指定片号'),
        (args: ['--shard', '0', '--total', '0'], expected: '总片数必须是正整数'),
        (args: ['--shard', '0', '--total', 'bad'], expected: '总片数必须是正整数'),
        (args: ['--shard', '-1', '--total', '2'], expected: '不在 0 到 1 之间'),
        (args: ['--shard', '5'], expected: '不在 0 到 4 之间'),
        (args: ['--shard', '0', '--unknown'], expected: '不认识的选项：--unknown'),
        (
          args: ['--shard', '0', '--', '--concurrency', '2'],
          expected: '不带 --run 时不能传入 flutter test 参数',
        ),
      ];
      for (final c in cases) {
        final result = await _runTool(
          dartExe,
          packageConfig,
          shardsScript,
          c.args,
          workingDirectory: workDir.path,
        );
        expect(result.exitCode, 2, reason: 'args=${c.args}');
        expect(result.stderr, contains(c.expected), reason: 'args=${c.args}');
      }
    });

    test('缺少 test 目录或没有 *_test.dart 文件时返回退出码 2', () async {
      final missingDir = await _runTool(dartExe, packageConfig, shardsScript, [
        '--shard',
        '0',
      ], workingDirectory: workDir.path);
      expect(missingDir.exitCode, 2);
      expect(missingDir.stderr, contains('找不到 test/ 目录'));

      writeTestFile('test/helper.dart', 20);
      final noTests = await _runTool(dartExe, packageConfig, shardsScript, [
        '--shard',
        '0',
      ], workingDirectory: workDir.path);
      expect(noTests.exitCode, 2);
      expect(noTests.stderr, contains('没有找到 *_test.dart 用例文件'));
    });

    test('不带 --run 时打印本片规范化路径且并集覆盖全部用例文件、忽略非测试文件', () async {
      writeTestFile('test/a_test.dart', 120);
      writeTestFile('test/nested/b_test.dart', 80);
      writeTestFile('test/nested/c_test.dart', 70);
      writeTestFile('test/nested/support.dart', 500);

      final collected = <String>[];
      for (var shard = 0; shard < 2; shard++) {
        final result = await _runTool(dartExe, packageConfig, shardsScript, [
          '--shard',
          '$shard',
          '--total',
          '2',
        ], workingDirectory: workDir.path);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final lines = const LineSplitter()
            .convert('${result.stdout}')
            .where((line) => line.isNotEmpty)
            .toList();
        collected.addAll(lines);
      }

      expect(collected, hasLength(3));
      expect(collected.toSet(), {
        'test/a_test.dart',
        'test/nested/b_test.dart',
        'test/nested/c_test.dart',
      });
    });
  });

  group('check_test_durations.dart · 命令行与事件解析', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('zhixin_durations_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    File writeEvents(String name, List<Object> lines) {
      final file = File(p.join(tempDir.path, name));
      file.writeAsStringSync(
        lines
            .map((item) => item is String ? item : jsonEncode(item))
            .join('\n'),
      );
      return file;
    }

    test('参数缺失、选项配对错误、文件不存在或无有效用例时返回退出码 2', () async {
      final noArgs = await _runTool(
        dartExe,
        packageConfig,
        durationsScript,
        const [],
      );
      expect(noArgs.exitCode, 2);
      expect(noArgs.stderr, contains('用法：'));

      final missingElapsed = await _runTool(
        dartExe,
        packageConfig,
        durationsScript,
        ['dummy.jsonl', '--total-seconds', '60'],
      );
      expect(missingElapsed.exitCode, 2);
      expect(
        missingElapsed.stderr,
        contains('给了 --total-seconds 就要同时给 --elapsed-seconds'),
      );

      final missingFile = await _runTool(
        dartExe,
        packageConfig,
        durationsScript,
        [p.join(tempDir.path, 'missing.jsonl')],
      );
      expect(missingFile.exitCode, 2);
      expect(missingFile.stderr, contains('找不到事件文件'));

      final emptySuites = writeEvents('empty.jsonl', [
        'flutter pub get',
        '{broken json',
        '[]',
        {'type': 'done', 'success': true},
      ]);
      final noSuites = await _runTool(dartExe, packageConfig, durationsScript, [
        emptySuites.path,
      ]);
      expect(noSuites.exitCode, 2);
      expect(noSuites.stderr, contains('事件文件里没有用例文件'));
    });

    test('忽略非 JSON 与损坏行，规范化路径并按 --slowest 输出通过结果；上限边界值允许通过', () async {
      final events = writeEvents('pass.jsonl', [
        'Resolving dependencies...',
        '{not-json',
        {
          'type': 'suite',
          'suite': {'id': 1, 'path': r'D:\repo\app\test\alpha_test.dart'},
        },
        {
          'type': 'suite',
          'suite': {'id': 2, 'path': '/home/ci/app/test/beta_test.dart'},
        },
        {
          'type': 'testStart',
          'time': 100,
          'test': {'id': 10, 'suiteID': 1, 'name': 'alpha'},
        },
        {
          'type': 'testDone',
          'time': 2100,
          'testID': 10,
          'result': 'success',
          'skipped': false,
          'hidden': false,
        },
        {
          'type': 'testStart',
          'time': 200,
          'test': {'id': 20, 'suiteID': 2, 'name': 'beta'},
        },
        {
          'type': 'testDone',
          'time': 5200,
          'testID': 20,
          'result': 'success',
          'skipped': false,
          'hidden': false,
        },
        {'type': 'done', 'success': true},
      ]);

      final result = await _runTool(dartExe, packageConfig, durationsScript, [
        events.path,
        '--file-seconds',
        '5',
        '--total-seconds',
        '10',
        '--elapsed-seconds',
        '10',
        '--slowest',
        '1',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final out = '${result.stdout}';
      expect(out, contains('共 2 个用例文件，跳过的用例 0 个；最慢的 1 份：'));
      expect(out, contains('5.0 秒  test/beta_test.dart'));
      expect(out, isNot(contains('test/alpha_test.dart')));
      expect(out, contains('单个文件上限：5 秒'));
      expect(out, contains('这次调用耗时：10 秒，上限 10 秒'));
      expect(out, contains('时长门禁通过'));
    });

    test('单文件耗时或总耗时超过上限时返回退出码 1 并按降序列出超时文件', () async {
      final events = writeEvents('slow.jsonl', [
        {
          'type': 'suite',
          'suite': {'id': 1, 'path': '/repo/app/test/slow_a_test.dart'},
        },
        {
          'type': 'suite',
          'suite': {'id': 2, 'path': '/repo/app/test/slow_b_test.dart'},
        },
        {
          'type': 'testStart',
          'time': 0,
          'test': {'id': 1, 'suiteID': 1, 'name': 'a'},
        },
        {
          'type': 'testDone',
          'time': 3500,
          'testID': 1,
          'result': 'success',
          'skipped': false,
          'hidden': false,
        },
        {
          'type': 'testStart',
          'time': 0,
          'test': {'id': 2, 'suiteID': 2, 'name': 'b'},
        },
        {
          'type': 'testDone',
          'time': 6200,
          'testID': 2,
          'result': 'success',
          'skipped': false,
          'hidden': false,
        },
        {'type': 'done', 'success': true},
      ]);

      final result = await _runTool(dartExe, packageConfig, durationsScript, [
        events.path,
        '--file-seconds',
        '3',
        '--total-seconds',
        '5',
        '--elapsed-seconds',
        '8',
      ]);
      expect(result.exitCode, 1);
      final out = '${result.stdout}';
      final indexB = out.indexOf(
        '没有通过：test/slow_b_test.dart 用了 6.2 秒，超过单个文件上限 3 秒',
      );
      final indexA = out.indexOf(
        '没有通过：test/slow_a_test.dart 用了 3.5 秒，超过单个文件上限 3 秒',
      );
      expect(indexB, greaterThanOrEqualTo(0));
      expect(indexA, greaterThan(indexB));
      expect(out, contains('没有通过：这次 flutter test 用了 8 秒，超过上限 5 秒'));
    });

    test('记录失败用例、无名称回退与错误详情，进程失败无具体用例时输出汇总说明', () async {
      final failedEvents = writeEvents('fail.jsonl', [
        {
          'type': 'suite',
          'suite': {'id': 1, 'path': '/repo/app/test/fail_test.dart'},
        },
        {
          'type': 'testStart',
          'time': 0,
          'test': {'id': 1, 'suiteID': 1, 'name': '断言失败的用例'},
        },
        {
          'type': 'print',
          'testID': 1,
          'message':
              '不要转发的调试信息\n'
              '#1 helper (file:///repo/app/test/other_test.dart:42:2)\n'
              '#2 main (file:///repo/app/test/fail_test.dart:123:45)',
        },
        {
          'type': 'error',
          'testID': 1,
          'error': '第一行\n第二行',
          'stackTrace': '#3 main (file:///repo/app/test/fail_test.dart:222:1)',
        },
        {
          'type': 'testDone',
          'time': 500,
          'testID': 1,
          'result': 'failure',
          'skipped': false,
          'hidden': false,
        },
        {
          'type': 'testDone',
          'time': 600,
          'testID': 99,
          'result': 'error',
          'skipped': false,
          'hidden': false,
        },
        {'type': 'done', 'success': false},
      ]);

      final failed = await _runTool(dartExe, packageConfig, durationsScript, [
        failedEvents.path,
      ]);
      expect(failed.exitCode, 1);
      final failOut = '${failed.stdout}';
      expect(failOut, contains('失败的用例（2 个）：'));
      expect(failOut, contains('  断言失败的用例\n    第一行\n    第二行'));
      expect(failOut, contains('位置：test/fail_test.dart:123:45'));
      expect(failOut, isNot(contains('不要转发的调试信息')));
      expect(failOut, isNot(contains('other_test.dart')));
      expect(failOut, isNot(contains('/repo/app')));
      expect(failOut, isNot(contains('222:1')));
      expect(failOut, contains('  用例 99'));
      expect(failOut, contains('没有通过：有 2 个用例没有通过'));

      final processFailEvents = writeEvents('process_fail.jsonl', [
        {
          'type': 'suite',
          'suite': {'id': 1, 'path': '/repo/app/test/ok_test.dart'},
        },
        {
          'type': 'testStart',
          'time': 0,
          'test': {'id': 1, 'suiteID': 1, 'name': 'ok'},
        },
        {
          'type': 'testDone',
          'time': 100,
          'testID': 1,
          'result': 'success',
          'skipped': false,
          'hidden': false,
        },
        {'type': 'done', 'success': false},
      ]);
      final processFail = await _runTool(
        dartExe,
        packageConfig,
        durationsScript,
        [processFailEvents.path],
      );
      expect(processFail.exitCode, 1);
      expect(processFail.stdout, contains('测试进程报告失败，没有具体用例信息'));
    });

    test('统计声明式与运行期跳过并排除 hidden 伪用例，跳过不影响退出码 0', () async {
      final events = writeEvents('skip.jsonl', [
        {
          'type': 'suite',
          'suite': {'id': 1, 'path': '/repo/app/test/z_suite_test.dart'},
        },
        {
          'type': 'suite',
          'suite': {'id': 2, 'path': '/repo/app/test/a_suite_test.dart'},
        },
        // hidden 装载伪用例不计入跳过。
        {
          'type': 'testStart',
          'time': 0,
          'test': {'id': 1, 'suiteID': 1, 'name': 'loading'},
        },
        {
          'type': 'testDone',
          'time': 50,
          'testID': 1,
          'result': 'success',
          'skipped': true,
          'hidden': true,
        },
        // 声明式跳过（metadata.skipReason）。
        {
          'type': 'testStart',
          'time': 100,
          'test': {
            'id': 2,
            'suiteID': 1,
            'name': '声明式跳过',
            'metadata': {'skip': true, 'skipReason': '需要原生库'},
          },
        },
        {
          'type': 'testDone',
          'time': 120,
          'testID': 2,
          'result': 'success',
          'skipped': true,
          'hidden': false,
        },
        // 运行期 message 事件跳过（剥离 'Skip: ' 前缀）。
        {
          'type': 'testStart',
          'time': 200,
          'test': {'id': 3, 'suiteID': 2, 'name': '运行期跳过'},
        },
        {
          'type': 'message',
          'testID': 3,
          'messageType': 'skip',
          'message': 'Skip: 缺少环境变量',
        },
        {
          'type': 'testDone',
          'time': 220,
          'testID': 3,
          'result': 'success',
          'skipped': true,
          'hidden': false,
        },
        // 旧版 print 事件跳过（message-type / text）。
        {
          'type': 'testStart',
          'time': 300,
          'test': {'id': 4, 'suiteID': 2, 'name': '旧版事件跳过'},
        },
        {'type': 'print', 'testID': 4, 'message-type': 'skip', 'text': '平台不支持'},
        {
          'type': 'testDone',
          'time': 320,
          'testID': 4,
          'result': 'success',
          'skipped': true,
          'hidden': false,
        },
        {'type': 'done', 'success': true},
      ]);

      final result = await _runTool(dartExe, packageConfig, durationsScript, [
        events.path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final out = '${result.stdout}';
      expect(out, contains('跳过的用例（3 个）：'));
      expect(out, contains('共 2 个用例文件，跳过的用例 3 个'));
      final idxRuntime = out.indexOf('运行期跳过  test/a_suite_test.dart');
      final idxLegacy = out.indexOf('旧版事件跳过  test/a_suite_test.dart');
      final idxDeclared = out.indexOf('声明式跳过  test/z_suite_test.dart');
      expect(idxLegacy, greaterThanOrEqualTo(0));
      expect(idxRuntime, greaterThan(idxLegacy));
      expect(idxDeclared, greaterThan(idxRuntime));
      expect(out, contains('原因：缺少环境变量'));
      expect(out, contains('原因：平台不支持'));
      expect(out, contains('原因：需要原生库'));
      expect(out, isNot(contains('loading')));
    });

    test('未知选项立即以退出码 2 退出，不输出通过也不被用例失败覆写', () async {
      List<Map<String, Object?>> events({required bool success}) => [
        {
          'type': 'suite',
          'suite': {'id': 1, 'path': '/repo/app/test/one_test.dart'},
        },
        {
          'type': 'testStart',
          'time': 0,
          'test': {'id': 1, 'suiteID': 1, 'name': 'one'},
        },
        {
          'type': 'testDone',
          'time': 100,
          'testID': 1,
          'result': success ? 'success' : 'failure',
          'skipped': false,
          'hidden': false,
        },
        {'type': 'done', 'success': success},
      ];
      final passing = writeEvents(
        'unknown_opt_pass.jsonl',
        events(success: true),
      );
      final failing = writeEvents(
        'unknown_opt_fail.jsonl',
        events(success: false),
      );

      final results = await Future.wait([
        for (final eventsFile in [passing, failing])
          _runTool(dartExe, packageConfig, durationsScript, [
            eventsFile.path,
            '--unknown-flag',
          ]),
      ]);
      for (final result in results) {
        expect(result.exitCode, 2);
        expect(result.stderr, contains('不认识的选项：--unknown-flag'));
        expect(result.stdout, isNot(contains('时长门禁通过')));
        expect(result.stdout, isNot(contains('没有通过：')));
      }
    });

    test('数值选项缺值、非整数或 --slowest 为负数时以退出码 2 失败', () async {
      final events = writeEvents('invalid_options.jsonl', [
        {
          'type': 'suite',
          'suite': {'id': 1, 'path': '/repo/app/test/one_test.dart'},
        },
        {
          'type': 'testStart',
          'time': 0,
          'test': {'id': 1, 'suiteID': 1, 'name': 'one'},
        },
        {
          'type': 'testDone',
          'time': 100,
          'testID': 1,
          'result': 'success',
          'skipped': false,
          'hidden': false,
        },
        {'type': 'done', 'success': true},
      ]);
      final cases = [
        (args: ['--file-seconds'], message: '选项 --file-seconds 缺少参数值'),
        (args: ['--slowest', 'abc'], message: '选项 --slowest 的参数必须是整数：abc'),
        (args: ['--slowest', '-1'], message: '--slowest 不能为负数：-1'),
      ];
      final results = await Future.wait([
        for (final testCase in cases)
          _runTool(dartExe, packageConfig, durationsScript, [
            events.path,
            ...testCase.args,
          ]),
      ]);
      for (var index = 0; index < cases.length; index++) {
        final testCase = cases[index];
        final result = results[index];
        expect(result.exitCode, 2, reason: 'args=${testCase.args}');
        expect(result.stderr, contains(testCase.message));
        expect(result.stdout, isNot(contains('时长门禁通过')));
      }
    });
  });
}
