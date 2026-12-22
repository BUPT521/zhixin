import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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

Future<ProcessResult> _runKernel(
  String dartExe,
  String packageConfig,
  String kernelPath,
  List<String> args,
) => Process.run(
  dartExe,
  ['--packages=$packageConfig', kernelPath, ...args],
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);

void main() {
  late String dartExe;
  late String packageConfig;
  late Directory kernelDir;
  late String measureKernel;

  setUpAll(() async {
    dartExe = _findDartExecutable();
    final appRoot = Directory.current.path;
    packageConfig = p.join(appRoot, '.dart_tool', 'package_config.json');
    kernelDir = await Directory.systemTemp.createTemp('zhixin_measure_tool_');
    measureKernel = await _compileKernel(
      dartExe,
      packageConfig,
      p.join(appRoot, 'tool', 'measure_embedding_batches.dart'),
      kernelDir,
      'measure_embedding_batches',
    );
  });

  tearDownAll(() {
    if (kernelDir.existsSync()) kernelDir.deleteSync(recursive: true);
  });

  group('measure_embedding_batches.dart · 参数校验与本机回环测量', () {
    test('整数参数缺少数值或不是整数时在启动服务前报错退出', () async {
      final flags = [
        '--chunks',
        '--chars',
        '--delay-ms',
        '--window-chunks',
        '--failure-chunks',
        '--failure-delay-ms',
      ];
      // 并发执行相互独立的错误参数检查，缩短单文件耗时。
      final missingResults = await Future.wait([
        for (final flag in flags)
          _runKernel(dartExe, packageConfig, measureKernel, [flag]),
      ]);
      final badResults = await Future.wait([
        for (final flag in flags)
          _runKernel(dartExe, packageConfig, measureKernel, [
            flag,
            'not-an-int',
          ]),
      ]);
      for (var i = 0; i < flags.length; i++) {
        final flag = flags[i];
        expect(missingResults[i].exitCode, isNot(0), reason: 'flag=$flag');
        expect(
          missingResults[i].stderr,
          contains('$flag 缺少数值'),
          reason: 'flag=$flag',
        );
        expect(badResults[i].exitCode, isNot(0), reason: 'flag=$flag');
        expect(
          badResults[i].stderr,
          contains('$flag 不是整数：not-an-int'),
          reason: 'flag=$flag',
        );
      }
    });

    test('小样本本机回环执行输出三种场景表头、批次分布、向量数与限流标记', () async {
      final results = await Future.wait([
        _runKernel(dartExe, packageConfig, measureKernel, [
          '--chunks',
          '25',
          '--chars',
          '16',
          '--delay-ms',
          '0',
          '--window-chunks',
          '12',
          '--failure-chunks',
          '5',
          '--failure-delay-ms',
          '0',
        ]),
        _runKernel(dartExe, packageConfig, measureKernel, [
          '--chunks',
          '25',
          '--chars',
          '16',
          '--delay-ms',
          '0',
          '--window-chunks',
          '0',
          '--failure-chunks',
          '2',
          '--failure-delay-ms',
          '0',
        ]),
      ]);

      final windowed = results[0];
      expect(windowed.exitCode, 0, reason: '${windowed.stderr}');
      final out = '${windowed.stdout}';
      expect(out, contains('合成工作量：25 个片段，每个 16 字符，共 400 字符；'));
      expect(out, contains('### 全部成功（假服务固定延迟 0ms，窗口 12 片段）'));
      expect(out, contains('当前（10 条/4000 字符/4 并发） | 25 | 5 | 10×2，2×2，1×1 |'));
      expect(out, contains('候选（20 条/8000 字符/4 并发） | 25 | 3 | 12×2，1×1 |'));
      expect(out, contains('### 批量请求被拒（多条请求返回 500，单条成功）（片段 5，固定延迟 0ms）'));
      expect(out, contains('| 5 | 无 | 0 |'));
      expect(out, contains('### 来源限流（全部请求返回 429）（片段 5，固定延迟 0ms）'));
      expect(out, contains('| 0 | 有 | 0 |'));

      final unwindowed = results[1];
      expect(unwindowed.exitCode, 0, reason: '${unwindowed.stderr}');
      final unwindowedOut = '${unwindowed.stdout}';
      expect(unwindowedOut, contains('窗口 无）'));
      expect(
        unwindowedOut,
        contains('候选（20 条/8000 字符/4 并发） | 25 | 2 | 20×1，5×1 |'),
      );
    });
  });
}
