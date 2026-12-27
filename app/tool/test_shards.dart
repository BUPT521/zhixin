/// 把 `test/` 下的用例文件按大小切成若干片，供 CI 与本地分片运行使用。
///
/// 先分配界面测试，再分配其他测试，每份文件放进当前总字节数最少的一片。
/// 片号从 0 开始。选片只决定这一片跑哪些文件，用例总量不减少。
///
/// 需要在 `app/` 目录下执行。用法：
///   dart run tool/test_shards.dart --shard 0 --total 5
///   dart run tool/test_shards.dart --shard 0 --total 5 --run
///   dart run tool/test_shards.dart --shard 0 --total 5 --run -- --concurrency 2
///
/// 不带 `--run` 时每行打印一个文件，供 CI 交给 `flutter test`；带 `--run` 时
/// 对本片执行 `flutter test`，`--` 之后的参数原样传给 `flutter test`，退出码与
/// `flutter test` 相同。参数错误或找不到用例文件时以 2 退出。
library;

import 'dart:io';

const String _usage = '''
用法：dart run tool/test_shards.dart --shard <片号> [--total <片数>] [--run] [-- <flutter test 参数>]

选项：
  --shard <片号>   这一片的片号，从 0 开始
  --total <片数>   总片数，默认 5
  --run            对本片执行 flutter test；不带时只打印文件列表''';

Future<void> main(List<String> args) async {
  final options = _parseArgs(args);
  if (options == null) {
    stderr.writeln(_usage);
    exitCode = 2;
    return;
  }
  if (!Directory('test').existsSync()) {
    stderr.writeln('请在 app/ 目录下执行：找不到 test/ 目录');
    exitCode = 2;
    return;
  }
  final files = _testFiles();
  if (files.isEmpty) {
    stderr.writeln('test/ 下没有找到 *_test.dart 用例文件');
    exitCode = 2;
    return;
  }
  final shards = shardTestFiles(files, options.total);
  final selected = shards[options.shard];
  if (!options.run) {
    for (final file in selected) {
      stdout.writeln(file);
    }
    return;
  }
  stdout.writeln('这一片 ${selected.length} 个用例文件，共 ${options.total} 片');
  final flutter = Platform.isWindows ? 'flutter.bat' : 'flutter';
  final process = await Process.start(flutter, [
    'test',
    ...options.flutterArgs,
    ...selected,
  ], mode: ProcessStartMode.inheritStdio);
  exitCode = await process.exitCode;
}

/// 按文件大小把 [files] 均衡地分给 [total] 片，返回每片的文件列表。
///
/// 界面测试需要启动应用和等待绘制，耗时通常较长，先单独分配这一组。
/// 两组内都按字节数从大到小分配，大小相同时按路径排序，保证结果可重复。
List<List<String>> shardTestFiles(List<String> files, int total) {
  final entries =
      [
        for (final file in files)
          (
            path: file,
            size: File(file).lengthSync(),
            ui: '/$file'.replaceAll('\\', '/').contains('/test/ui/'),
          ),
      ]..sort((left, right) {
        if (left.ui != right.ui) return left.ui ? -1 : 1;
        final bySize = right.size.compareTo(left.size);
        return bySize != 0 ? bySize : left.path.compareTo(right.path);
      });
  final shards = List.generate(total, (_) => <String>[]);
  final loads = List.filled(total, 0);
  for (final entry in entries) {
    var target = 0;
    for (var index = 1; index < total; index++) {
      if (loads[index] < loads[target]) target = index;
    }
    shards[target].add(entry.path);
    loads[target] += entry.size;
  }
  for (final shard in shards) {
    shard.sort();
  }
  return shards;
}

List<String> _testFiles() {
  final files = <String>[];
  for (final entity in Directory(
    'test',
  ).listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final path = entity.path.replaceAll('\\', '/');
    if (path.endsWith('_test.dart')) files.add(path);
  }
  files.sort();
  return files;
}

final class _Options {
  const _Options({
    required this.shard,
    required this.total,
    required this.run,
    required this.flutterArgs,
  });

  final int shard;
  final int total;
  final bool run;
  final List<String> flutterArgs;
}

_Options? _parseArgs(List<String> args) {
  int? shard;
  var total = 5;
  var run = false;
  final flutterArgs = <String>[];
  for (var index = 0; index < args.length; index++) {
    final arg = args[index];
    if (arg == '--') {
      flutterArgs.addAll(args.sublist(index + 1));
      break;
    }
    int? value() {
      if (index + 1 >= args.length) return null;
      return int.tryParse(args[++index]);
    }

    switch (arg) {
      case '--shard':
        shard = value();
      case '--total':
        total = value() ?? -1;
      case '--run':
        run = true;
      default:
        stderr.writeln('不认识的选项：$arg');
        return null;
    }
  }
  if (shard == null) {
    stderr.writeln('必须用 --shard 指定片号');
    return null;
  }
  if (total < 1) {
    stderr.writeln('总片数必须是正整数');
    return null;
  }
  if (shard < 0 || shard >= total) {
    stderr.writeln('片号 $shard 不在 0 到 ${total - 1} 之间');
    return null;
  }
  if (!run && flutterArgs.isNotEmpty) {
    stderr.writeln('不带 --run 时不能传入 flutter test 参数');
    return null;
  }
  return _Options(
    shard: shard,
    total: total,
    run: run,
    flutterArgs: flutterArgs,
  );
}
