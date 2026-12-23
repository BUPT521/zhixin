import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'package:zhixin/domain/rules/schema_version.dart';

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
    for (final ext in ['db', 'zhixin.zip']) {
      final name = 'zhixin_$zhixinSchemaVersion.$ext';
      File(p.join(samplesDirectory, name)).copySync(p.join(target.path, name));
    }
  }

  test('sampleId 对同一输入稳定且不同业务名产出不同主键', () {
    expect(sampleId('tag/main'), sampleId('tag/main'));
    expect(sampleId('tag/main'), isNot(sampleId('tag/other')));
  });

  test('checkSchemaSamples 报告缺失样本与被篡改的文件或包内内容', () async {
    final dbCaseDir = Directory(p.join(tempDir.path, 'db_case'));
    final zipCaseDir = Directory(p.join(tempDir.path, 'zip_case'));
    copyCommittedSamples(dbCaseDir);
    copyCommittedSamples(zipCaseDir);
    const name = 'zhixin_$zhixinSchemaVersion';
    File(p.join(dbCaseDir.path, '$name.zhixin.zip')).deleteSync();
    final db = sqlite.sqlite3.open(p.join(dbCaseDir.path, '$name.db'));
    db.execute(
      "UPDATE app_meta SET value = 'tampered' WHERE key = 'schema_version'",
    );
    db.close();

    final zip = p.join(zipCaseDir.path, '$name.zhixin.zip');
    File(zip).writeAsBytesSync(
      _rewriteZip(zip, (entries) {
        entries['manifest.json'] = [...entries['manifest.json']!, 0x20];
        final innerDb = File(p.join(tempDir.path, 'inner.db'))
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
    cliDir.createSync();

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
        '缺少数据包 test/data/samples/$name.zhixin.zip',
        '样本库 $name.db 与脚本生成结果不一致，请用 dart run tool/build_schema_samples.dart 重新生成',
      ]),
    );
    expect(
      results[1] as List<String>,
      containsAll([
        '数据包 $name.zhixin.zip 的条目 manifest.json 与脚本生成结果不一致',
        '数据包 $name.zhixin.zip 里的样本库与脚本生成结果不一致',
      ]),
    );

    final ok = results[2] as ProcessResult;
    expect(ok.exitCode, 0, reason: '${ok.stderr}');
    expect('${ok.stdout}'.trim(), '样本与脚本一致。');

    final failed = results[3] as ProcessResult;
    expect(failed.exitCode, 1);
    expect(failed.stderr, contains('缺少样本库 test/data/samples/$name.db'));
  });
}
