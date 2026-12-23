import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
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

Future<ProcessResult> _runScript(
  String dartExe,
  String packageConfig,
  String scriptPath,
  List<String> args, {
  Map<String, String>? environment,
}) => Process.run(
  dartExe,
  ['--packages=$packageConfig', scriptPath, ...args],
  environment: environment,
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);

/// 为临时副本编译内核快照，保留 Platform.script 所在目录以便脚本定位相对路径。
Future<String> _compileKernelInPlace(
  String dartExe,
  String packageConfig,
  String sourcePath,
  String outPath,
) async {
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

List<int> _makeZip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

List<int> _makeTarGz(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.bytes(entry.key, entry.value));
  }
  final tarBytes = TarEncoder().encodeBytes(archive);
  return GZipEncoder().encodeBytes(tarBytes);
}

String _sha256(List<int> bytes) => sha256.convert(bytes).toString();

void main() {
  late String dartExe;
  late String appRoot;
  late String packageConfig;
  late Directory kernelRoot;
  late String syncKernelSource;
  late String fetchKernelSource;

  setUpAll(() async {
    dartExe = _findDartExecutable();
    appRoot = Directory.current.path;
    packageConfig = p.join(appRoot, '.dart_tool', 'package_config.json');
    kernelRoot = await Directory.systemTemp.createTemp('zhixin_asset_sdk_');
    final compiled = await Future.wait([
      _compileKernelInPlace(
        dartExe,
        packageConfig,
        p.join(appRoot, 'tool', 'sync_legal_assets.dart'),
        p.join(kernelRoot.path, 'sync_legal_assets.dill'),
      ),
      _compileKernelInPlace(
        dartExe,
        packageConfig,
        p.join(appRoot, 'tool', 'fetch_zvec.dart'),
        p.join(kernelRoot.path, 'fetch_zvec.dill'),
      ),
    ]);
    syncKernelSource = compiled[0];
    fetchKernelSource = compiled[1];
  });

  tearDownAll(() {
    if (kernelRoot.existsSync()) kernelRoot.deleteSync(recursive: true);
  });

  group('sync_legal_assets.dart · 隔离仓库目录测试', () {
    late Directory repoDir;
    late String stagedScript;
    late File termsSource;
    late File privacySource;
    late File termsAsset;
    late File privacyAsset;

    setUp(() {
      repoDir = Directory.systemTemp.createTempSync('zhixin_legal_sync_');
      final toolDir = Directory(p.join(repoDir.path, 'app', 'tool'))
        ..createSync(recursive: true);
      // 脚本按 Platform.script 向上两级定位仓库根目录，因此把快照放进隔离仓库。
      stagedScript = p.join(toolDir.path, 'sync_legal_assets.dill');
      File(syncKernelSource).copySync(stagedScript);
      termsSource = File(
        p.join(repoDir.path, 'server', 'internal', 'server', 'terms.md'),
      );
      privacySource = File(
        p.join(repoDir.path, 'server', 'internal', 'server', 'privacy.md'),
      );
      termsAsset = File(
        p.join(repoDir.path, 'app', 'assets', 'legal', 'terms.md'),
      );
      privacyAsset = File(
        p.join(repoDir.path, 'app', 'assets', 'legal', 'privacy.md'),
      );
    });

    tearDown(() {
      if (repoDir.existsSync()) repoDir.deleteSync(recursive: true);
    });

    void writeSources({String terms = '条款正文\n', String privacy = '隐私正文\r\n'}) {
      termsSource.parent.createSync(recursive: true);
      termsSource.writeAsBytesSync(utf8.encode(terms));
      privacySource.writeAsBytesSync(utf8.encode(privacy));
    }

    test('缺少服务端源文件时返回退出码 2', () async {
      final result = await _runScript(
        dartExe,
        packageConfig,
        stagedScript,
        const [],
      );
      expect(result.exitCode, 2);
      expect(result.stderr, contains('找不到服务端正文'));
    });

    test('--check 在目标目录缺失时不创建文件并返回退出码 1', () async {
      writeSources();
      final result = await _runScript(dartExe, packageConfig, stagedScript, [
        '--check',
      ]);
      expect(result.exitCode, 1);
      expect(result.stdout, contains('需要同步'));
      expect(result.stderr, contains('有 2 份'));
      expect(termsAsset.parent.existsSync(), isFalse);
    });

    test('生成、重复同步与 --check 一致分支均逐字节保留源文件内容', () async {
      writeSources(terms: '# 用户须知\n内容A', privacy: '# 隐私政策\r\n内容B');

      final sync = await _runScript(
        dartExe,
        packageConfig,
        stagedScript,
        const [],
      );
      expect(sync.exitCode, 0, reason: '${sync.stderr}');
      expect(sync.stdout, contains('已同步'));
      expect(termsAsset.readAsBytesSync(), termsSource.readAsBytesSync());
      expect(privacyAsset.readAsBytesSync(), privacySource.readAsBytesSync());

      final checkOk = await _runScript(dartExe, packageConfig, stagedScript, [
        '--check',
      ]);
      expect(checkOk.exitCode, 0, reason: '${checkOk.stderr}');
      expect(checkOk.stdout, contains('一致'));
    });

    test('单一副本漂移时 --check 报错且不改写文件，再次同步后恢复一致', () async {
      writeSources(terms: '新版条款', privacy: '隐私正文');
      termsAsset.parent.createSync(recursive: true);
      termsAsset.writeAsStringSync('旧版条款');
      privacyAsset.writeAsStringSync('隐私正文');

      final drifted = await _runScript(dartExe, packageConfig, stagedScript, [
        '--check',
      ]);
      expect(drifted.exitCode, 1);
      final driftedOut = '${drifted.stdout}'.replaceAll('\\', '/');
      expect(
        driftedOut,
        contains('需要同步 ${termsAsset.path.replaceAll('\\', '/')}'),
      );
      expect(
        driftedOut,
        contains('一致 ${privacyAsset.path.replaceAll('\\', '/')}'),
      );
      expect(drifted.stderr, contains('有 1 份'));
      expect(termsAsset.readAsStringSync(), '旧版条款');

      final resync = await _runScript(
        dartExe,
        packageConfig,
        stagedScript,
        const [],
      );
      expect(resync.exitCode, 0);
      expect(termsAsset.readAsStringSync(), '新版条款');
    });
  });

  group('fetch_zvec.dart · 清单解析、校验与解压（不访问外网）', () {
    late Directory sandbox;
    late Directory cacheDir;
    late Directory outputDir;
    late String stagedScript;
    late File manifestFile;

    setUp(() {
      sandbox = Directory.systemTemp.createTempSync('zhixin_fetch_zvec_');
      final toolDir = Directory(p.join(sandbox.path, 'tool'))
        ..createSync(recursive: true);
      cacheDir = Directory(p.join(sandbox.path, 'cache'))..createSync();
      outputDir = Directory(p.join(sandbox.path, 'out'));
      stagedScript = p.join(toolDir.path, 'fetch_zvec.dill');
      File(fetchKernelSource).copySync(stagedScript);
      manifestFile = File(p.join(toolDir.path, 'zvec_sdk.json'));
    });

    tearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    void writeManifest(Object json) {
      manifestFile.writeAsStringSync(jsonEncode(json));
    }

    Map<String, String> env() => {'ZVEC_SDK_CACHE': cacheDir.path};

    test('--help 与 -h 打印用法并以 0 退出；未知参数或缺值报错并以 64 退出', () async {
      writeManifest({
        'version': '0.9.0',
        'baseUrl': 'http://127.0.0.1:1',
        'assets': <String, Object?>{},
      });

      final results = await Future.wait([
        _runScript(dartExe, packageConfig, stagedScript, [
          '--help',
        ], environment: env()),
        _runScript(dartExe, packageConfig, stagedScript, [
          '-h',
        ], environment: env()),
        _runScript(dartExe, packageConfig, stagedScript, [
          '--nope',
        ], environment: env()),
        _runScript(dartExe, packageConfig, stagedScript, [
          '--target',
        ], environment: env()),
        _runScript(dartExe, packageConfig, stagedScript, [
          '--output',
        ], environment: env()),
      ]);

      for (final help in results.take(2)) {
        expect(help.exitCode, 0);
        expect(help.stdout, contains('用法：dart run tool/fetch_zvec.dart'));
      }

      final unknown = results[2];
      expect(unknown.exitCode, 64);
      expect(unknown.stderr, contains('未知参数：--nope'));
      expect(unknown.stdout, isEmpty);

      final missingTarget = results[3];
      expect(missingTarget.exitCode, 64);
      expect(missingTarget.stderr, contains('选项 --target 缺少参数值'));
      expect(missingTarget.stdout, isEmpty);

      final missingOutput = results[4];
      expect(missingOutput.exitCode, 64);
      expect(missingOutput.stderr, contains('选项 --output 缺少参数值'));
      expect(missingOutput.stdout, isEmpty);
    });

    test('--list 列出有效平台并跳过非 Map 条目；未知平台返回退出码 64', () async {
      writeManifest({
        'version': '0.9.0',
        'baseUrl': 'http://127.0.0.1:1',
        'assets': {
          'windows-amd64': {'file': 'win.zip', 'sha256': 'abc'},
          'invalid-entry': 'not-a-map',
          'linux-amd64': {'file': 'linux.tar.gz', 'sha256': 'def'},
        },
      });

      final results = await Future.wait([
        _runScript(dartExe, packageConfig, stagedScript, [
          '--list',
        ], environment: env()),
        _runScript(dartExe, packageConfig, stagedScript, [
          '--target',
          'plan9-x86',
        ], environment: env()),
      ]);
      final listed = results[0];
      expect(listed.exitCode, 0);
      expect(listed.stdout, contains('zvec 0.9.0 可下载的平台：'));
      expect(listed.stdout, contains('windows-amd64'));
      expect(listed.stdout, contains('linux-amd64'));
      expect(listed.stdout, isNot(contains('invalid-entry')));

      final badTarget = results[1];
      expect(badTarget.exitCode, 64);
      expect(badTarget.stderr, contains('未知的平台：plan9-x86'));
    });

    test('损坏的清单格式或缺少 assets 字段时失败并给出原因', () async {
      final secondTool = Directory(p.join(sandbox.path, 'tool_no_assets'))
        ..createSync(recursive: true);
      final secondScript = p.join(secondTool.path, 'fetch_zvec.dill');
      File(fetchKernelSource).copySync(secondScript);
      File(p.join(secondTool.path, 'zvec_sdk.json')).writeAsStringSync(
        jsonEncode({'version': '0.9.0', 'baseUrl': 'http://127.0.0.1:1'}),
      );
      writeManifest(['not-an-object']);

      final results = await Future.wait([
        _runScript(dartExe, packageConfig, stagedScript, [
          '--list',
        ], environment: env()),
        _runScript(dartExe, packageConfig, secondScript, [
          '--list',
        ], environment: env()),
      ]);
      expect(results[0].exitCode, isNot(0));
      expect(results[0].stderr, contains('zvec_sdk.json 格式不对'));
      expect(results[1].exitCode, isNot(0));
      expect(results[1].stderr, contains('zvec_sdk.json 缺少 assets'));
    });

    test('预置合法 zip 时解压并返回 Windows C 库路径，标记匹配时跳过解压、不匹配时重建目录', () async {
      final zipBytes = _makeZip({
        'lib/zvec_c_api.dll': utf8.encode('fake-dll'),
      });
      final digest = _sha256(zipBytes);
      File(p.join(cacheDir.path, 'win.zip')).writeAsBytesSync(zipBytes);
      writeManifest({
        'version': '0.9.0',
        'baseUrl': 'http://127.0.0.1:1',
        'assets': {
          'windows-amd64': {'file': 'win.zip', 'sha256': digest},
        },
      });

      final first = await _runScript(dartExe, packageConfig, stagedScript, [
        '--target',
        'windows-amd64',
        '--output',
        outputDir.path,
      ], environment: env());
      expect(first.exitCode, 0, reason: '${first.stderr}');
      final expectedLib = p.join(outputDir.path, 'lib', 'zvec_c_api.dll');
      expect('${first.stdout}'.trim(), expectedLib);
      expect(File(expectedLib).readAsStringSync(), 'fake-dll');

      final marker = File(p.join(outputDir.path, '.extracted'));
      expect(marker.readAsStringSync(), '0.9.0\nwindows-amd64\n$digest\n');

      // 标记一致时跳过解压，提前放进目录的哨兵文件应保留。
      final sentinel = File(p.join(outputDir.path, 'keep.txt'))
        ..writeAsStringSync('keep');
      final second = await _runScript(dartExe, packageConfig, stagedScript, [
        '--target',
        'windows-amd64',
        '--output',
        outputDir.path,
      ], environment: env());
      expect(second.exitCode, 0);
      expect(sentinel.existsSync(), isTrue);

      // 标记过期时应清空旧目录并重新解压，哨兵文件被移除。
      marker.writeAsStringSync('0.8.0\nwindows-amd64\n$digest\n');
      final third = await _runScript(dartExe, packageConfig, stagedScript, [
        '--target',
        'windows-amd64',
        '--output',
        outputDir.path,
      ], environment: env());
      expect(third.exitCode, 0);
      expect(sentinel.existsSync(), isFalse);
      expect(File(expectedLib).existsSync(), isTrue);
    });

    test('预置 tar.gz 时按目标平台解析 linux、osx 与 ios 的 C 库路径', () async {
      final linuxTar = _makeTarGz({
        'lib/libzvec_c_api.so': [1, 2, 3],
      });
      final osxTar = _makeTarGz({
        'lib/libzvec_c_api.dylib': [4, 5, 6],
      });
      final iosTar = _makeTarGz({
        'zvec.xcframework/ios-arm64/zvec.framework/zvec': [7, 8, 9],
      });
      File(p.join(cacheDir.path, 'linux.tar.gz')).writeAsBytesSync(linuxTar);
      File(p.join(cacheDir.path, 'osx.tar.gz')).writeAsBytesSync(osxTar);
      File(p.join(cacheDir.path, 'ios.tar.gz')).writeAsBytesSync(iosTar);
      writeManifest({
        'version': '0.9.0',
        'baseUrl': 'http://127.0.0.1:1',
        'assets': {
          'linux-amd64': {'file': 'linux.tar.gz', 'sha256': _sha256(linuxTar)},
          'osx-amd64': {'file': 'osx.tar.gz', 'sha256': _sha256(osxTar)},
          'ios': {'file': 'ios.tar.gz', 'sha256': _sha256(iosTar)},
        },
      });

      final targets = {
        'linux-amd64': p.join('lib', 'libzvec_c_api.so'),
        'osx-amd64': p.join('lib', 'libzvec_c_api.dylib'),
        'ios': p.join(
          'zvec.xcframework',
          'ios-arm64',
          'zvec.framework',
          'zvec',
        ),
      };
      final entries = targets.entries.toList();
      final results = await Future.wait([
        for (final entry in entries)
          _runScript(dartExe, packageConfig, stagedScript, [
            '--target',
            entry.key,
            '--output',
            p.join(sandbox.path, 'out_${entry.key}'),
          ], environment: env()),
      ]);
      for (var i = 0; i < entries.length; i++) {
        final entry = entries[i];
        final result = results[i];
        final targetOut = p.join(sandbox.path, 'out_${entry.key}');
        expect(result.exitCode, 0, reason: '${entry.key}: ${result.stderr}');
        expect('${result.stdout}'.trim(), p.join(targetOut, entry.value));
      }
    });

    test('压缩包缺少 C 库、路径越界与校验和不匹配时分别报错退出', () async {
      // 准备三个隔离目录并发执行错误分支，避免重复冷启动超出 15 秒上限。
      String stageCase(String name, Map<String, Object?> manifest) {
        final dir = Directory(p.join(sandbox.path, 'err_$name'))
          ..createSync(recursive: true);
        final script = p.join(dir.path, 'fetch_zvec.dill');
        File(fetchKernelSource).copySync(script);
        File(p.join(dir.path, 'zvec_sdk.json'))
            .writeAsStringSync(jsonEncode(manifest));
        return script;
      }

      final emptyZip = _makeZip({'README.txt': utf8.encode('no library')});
      File(p.join(cacheDir.path, 'empty.zip')).writeAsBytesSync(emptyZip);
      final emptyScript = stageCase('empty', {
        'version': '0.9.0',
        'baseUrl': 'http://127.0.0.1:1',
        'assets': {
          'windows-amd64': {'file': 'empty.zip', 'sha256': _sha256(emptyZip)},
        },
      });
      final emptyOut = p.join(sandbox.path, 'out_empty');

      final evilZip = _makeZip({'../escape.txt': utf8.encode('evil')});
      File(p.join(cacheDir.path, 'evil.zip')).writeAsBytesSync(evilZip);
      final evilScript = stageCase('evil', {
        'version': '0.9.0',
        'baseUrl': 'http://127.0.0.1:1',
        'assets': {
          'windows-amd64': {'file': 'evil.zip', 'sha256': _sha256(evilZip)},
        },
      });
      final evilOut = p.join(sandbox.path, 'out_evil');

      // 使用本机回环服务返回损坏内容，避免触发外网下载和重试等待。
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        request.response.statusCode = HttpStatus.ok;
        request.response.add(utf8.encode('tampered-bytes'));
        request.response.close();
      });
      final expectedDigest = _sha256(utf8.encode('expected-bytes'));
      final badShaScript = stageCase('sha', {
        'version': '0.9.0',
        'baseUrl': 'http://127.0.0.1:${server.port}',
        'assets': {
          'windows-amd64': {'file': 'bad.zip', 'sha256': expectedDigest},
        },
      });
      final badShaOut = p.join(sandbox.path, 'out_sha');

      final results = await Future.wait([
        _runScript(dartExe, packageConfig, emptyScript, [
          '--target',
          'windows-amd64',
          '--output',
          emptyOut,
        ], environment: env()),
        _runScript(dartExe, packageConfig, evilScript, [
          '--target',
          'windows-amd64',
          '--output',
          evilOut,
        ], environment: env()),
        _runScript(dartExe, packageConfig, badShaScript, [
          '--target',
          'windows-amd64',
          '--output',
          badShaOut,
        ], environment: env()),
      ]);

      expect(results[0].exitCode, 1);
      expect('${results[0].stdout}'.trim(), isEmpty);
      expect(results[0].stderr, contains('没有找到'));

      expect(results[1].exitCode, isNot(0));
      expect(results[1].stderr, contains('压缩包里的路径越界'));
      expect(File(p.join(sandbox.path, 'escape.txt')).existsSync(), isFalse);

      expect(results[2].exitCode, isNot(0));
      expect(results[2].stderr, contains('SHA-256 不匹配'));
      expect(results[2].stderr, contains('期望 $expectedDigest'));
    });
  });
}
