import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../tool/build_schema_samples.dart';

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

List<int> _rewriteZip(
  String sourcePath,
  void Function(Map<String, List<int>> entries) mutate,
) {
  final archive = ZipDecoder().decodeBytes(File(sourcePath).readAsBytesSync());
  final entries = <String, List<int>>{
    for (final file in archive.files)
      if (!file.isDirectory) file.name: file.readBytes()!,
  };
  mutate(entries);
  final out = Archive();
  for (final entry in entries.entries) {
    out.addFile(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(out);
}

void main() {
  late String dartExe;
  late String appRoot;
  late String packageConfig;
  late String schemaScript;
  late Directory tempDir;

  setUpAll(() {
    dartExe = _findDartExecutable();
    appRoot = Directory.current.path;
    packageConfig = p.join(appRoot, '.dart_tool', 'package_config.json');
    // build_schema_samples.dart 依赖 sqlite3 原生资产，直接按源码运行以保留 hook 解析。
    schemaScript = p.join(appRoot, 'tool', 'build_schema_samples.dart');
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('zhixin_schema_cli_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  void copyCommittedSamples(Directory target) {
    target.createSync(recursive: true);
    for (final version in sampleSchemaVersions) {
      for (final ext in ['db', 'zhixin.zip']) {
        File(p.join(samplesDirectory, 'zhixin_$version.$ext'))
            .copySync(p.join(target.path, 'zhixin_$version.$ext'));
      }
    }
  }

  test('sampleId 对同一输入稳定且不同版本或业务名产出不同主键', () {
    expect(sampleId(35, 'goal/main'), sampleId(35, 'goal/main'));
    expect(sampleId(35, 'goal/main'), isNot(sampleId(42, 'goal/main')));
    expect(sampleId(43, 'goal/main'), isNot(sampleId(43, 'goal/other')));
  });

  test('checkSchemaSamples 报告缺失样本库、缺失数据包与被篡改的文件或包内内容', () async {
    final dbCaseDir = Directory(p.join(tempDir.path, 'db_case'));
    final zipCaseDir = Directory(p.join(tempDir.path, 'zip_case'));
    copyCommittedSamples(dbCaseDir);
    copyCommittedSamples(zipCaseDir);

    // 场景 A：35 缺失 db，42 缺失 zip，43 的 db 内容被改写。
    File(p.join(dbCaseDir.path, 'zhixin_35.db')).deleteSync();
    File(p.join(dbCaseDir.path, 'zhixin_42.zhixin.zip')).deleteSync();
    final db43 = sqlite.sqlite3.open(p.join(dbCaseDir.path, 'zhixin_43.db'));
    db43.execute(
      "UPDATE app_meta SET value = 'tampered' WHERE key = 'schema_version'",
    );
    db43.close();

    // 场景 B：35 多出压缩条目，42 清单字节变化，43 包内样本库内容被改写。
    final zip35 = p.join(zipCaseDir.path, 'zhixin_35.zhixin.zip');
    final zip42 = p.join(zipCaseDir.path, 'zhixin_42.zhixin.zip');
    final zip43 = p.join(zipCaseDir.path, 'zhixin_43.zhixin.zip');
    File(zip35).writeAsBytesSync(
      _rewriteZip(zip35, (entries) {
        entries['extra.txt'] = utf8.encode('unexpected');
      }),
    );
    File(zip42).writeAsBytesSync(
      _rewriteZip(zip42, (entries) {
        entries['manifest.json'] = [...entries['manifest.json']!, 0x20];
      }),
    );
    File(zip43).writeAsBytesSync(
      _rewriteZip(zip43, (entries) {
        final innerDb = File(p.join(tempDir.path, 'inner_43.db'))
          ..writeAsBytesSync(entries['zhixin.db']!);
        final db = sqlite.sqlite3.open(innerDb.path);
        db.execute(
          "UPDATE app_meta SET value = 'changed' WHERE key = 'schema_version'",
        );
        db.close();
        entries['zhixin.db'] = innerDb.readAsBytesSync();
        innerDb.deleteSync();
      }),
    );

    final cliDir = Directory(p.join(tempDir.path, 'cli_case'));
    final stagedSamples = Directory(
      p.join(cliDir.path, 'test', 'data', 'samples'),
    )..createSync(recursive: true);
    for (final sql in ['schema_35.sql', 'schema_42.sql']) {
      File(p.join(samplesDirectory, sql))
          .copySync(p.join(stagedSamples.path, sql));
    }

    // 并发执行两组逻辑校验与两组 CLI 子进程，避免重复冷启动超出 15 秒上限。
    final results = await Future.wait([
      checkSchemaSamples(directory: dbCaseDir.path),
      checkSchemaSamples(directory: zipCaseDir.path),
      Process.run(
        dartExe,
        ['--packages=$packageConfig', schemaScript, '--check'],
        workingDirectory: appRoot,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ),
      Process.run(
        dartExe,
        ['--packages=$packageConfig', schemaScript, '--check'],
        workingDirectory: cliDir.path,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ),
    ]);

    expect(
      results[0] as List<String>,
      containsAll([
        '缺少样本库 test/data/samples/zhixin_35.db',
        '缺少数据包 test/data/samples/zhixin_42.zhixin.zip',
        '样本库 zhixin_43.db 与脚本生成结果不一致，请用 dart run tool/build_schema_samples.dart 重新生成',
      ]),
    );
    expect(
      results[1] as List<String>,
      containsAll([
        '数据包 zhixin_35.zhixin.zip 的条目与脚本生成结果不一致',
        '数据包 zhixin_42.zhixin.zip 的条目 manifest.json 与脚本生成结果不一致',
        '数据包 zhixin_43.zhixin.zip 里的样本库与脚本生成结果不一致',
      ]),
    );

    final ok = results[2] as ProcessResult;
    expect(ok.exitCode, 0, reason: '${ok.stderr}');
    expect('${ok.stdout}'.trim(), '样本与脚本一致。');

    final failed = results[3] as ProcessResult;
    expect(failed.exitCode, 1);
    expect(failed.stderr, contains('缺少样本库 test/data/samples/zhixin_35.db'));
    expect(failed.stderr, contains('缺少样本库 test/data/samples/zhixin_42.db'));
    expect(failed.stderr, contains('缺少样本库 test/data/samples/zhixin_43.db'));
  });
}
