// 下载并解压 zvec 的原生 SDK（版本与 SHA-256 见 zvec_sdk.json）。
//
// 知新自己在 native/zvec_bridge 里写 C++ 桥接层，运行时要的是 zvec 的 C 库
// （Windows 是 zvec_c_api.dll，Android 是 libzvec_c_api.so），这个脚本负责把它
// 取到本机：CI 的测试任务、Android 打包与 Windows 本机测试都通过它拿库，
// 版本与校验和只有 zvec_sdk.json 一处。
//
// 用法（在 app/ 下执行）：
//   dart run tool/fetch_zvec.dart                     # 当前平台的 SDK 解压到缓存目录
//   dart run tool/fetch_zvec.dart --target android-arm64 --output build/zvec-sdk
//   dart run tool/fetch_zvec.dart --list              # 列出可下载的平台
//
// 脚本只下载与解压，不设置环境变量；需要 ZVEC_LIBRARY_PATH 的地方（本机测试、
// CI）用打印出来的 C 库路径。解压后找不到 C 库时以非零退出码失败，stdout 不再
// 打印路径：调用方把不存在的路径写进环境变量之后，测试会整组跳过而门禁仍通过。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final options = _Options.parse(args);
  if (options == null) {
    exitCode = 64;
    return;
  }
  final manifest = _Manifest.load();
  if (options.list) {
    stdout.writeln('zvec ${manifest.version} 可下载的平台：');
    for (final target in manifest.assets.keys) {
      stdout.writeln('  $target');
    }
    return;
  }

  final target = options.target ?? _hostTarget();
  final asset = manifest.assets[target];
  if (asset == null) {
    stderr.writeln('未知的平台：$target（可用 --list 查看）');
    exitCode = 64;
    return;
  }

  final cacheRoot =
      Platform.environment['ZVEC_SDK_CACHE'] ?? _defaultCacheRoot();
  final output =
      options.output ?? p.join(cacheRoot, '$target-${manifest.version}');
  final archiveFile = p.join(cacheRoot, asset.file);

  Directory(cacheRoot).createSync(recursive: true);
  await _download(manifest, asset, archiveFile);
  _verify(archiveFile, asset.sha256);
  // 已经按同一版本、同一平台与同一份校验和完整解压过时跳过解压：CI 每跑一次
  // 都解压几百兆文件，而这份目录在两次任务之间通常还在缓存里。标记写在解压
  // 完成之后，上次中途退出时没有标记，下次仍会重来。
  final stamp = '${manifest.version}\n$target\n${asset.sha256}\n';
  final marker = File(p.join(output, _markerName));
  final upToDate = marker.existsSync() && marker.readAsStringSync() == stamp;
  if (!upToDate) {
    final directory = Directory(output);
    if (directory.existsSync()) {
      // 换版本或上次解压不完整：整份重来，不把旧版本的文件留在同一目录里。
      directory.deleteSync(recursive: true);
    }
    _extract(archiveFile, output);
    marker.writeAsStringSync(stamp);
  }

  final library = _libraryPath(output, target);
  if (!library.existsSync()) {
    // 布局变了或解压不完整时不要静默给出错误路径：调用方拿到不存在的路径后会
    // 把整个原生用例组跳过，CI 仍然全绿，所以这里写清原因并以非零退出码失败。
    stderr.writeln(
      '错误：解压后的目录里没有找到 ${library.path}，'
      '请核对 ${manifest.version} 发布包的目录结构',
    );
    exitCode = 1;
    return;
  }
  stdout.writeln(library.path);
  stderr.writeln('zvec ${manifest.version} 已解压到：$output');
}

class _Options {
  _Options();

  static _Options? parse(List<String> args) {
    final options = _Options();
    for (var i = 0; i < args.length; i++) {
      String? value(String option) {
        if (i + 1 >= args.length) {
          stderr.writeln('选项 $option 缺少参数值');
          return null;
        }
        return args[++i];
      }

      switch (args[i]) {
        case '--target':
          final target = value('--target');
          if (target == null) return null;
          options.target = target;
        case '--output':
          final output = value('--output');
          if (output == null) return null;
          options.output = output;
        case '--list':
          options.list = true;
        case '--help' || '-h':
          stdout.writeln(
            '用法：dart run tool/fetch_zvec.dart [--target <平台>] '
            '[--output <目录>] [--list]',
          );
          exit(0);
        default:
          stderr.writeln('未知参数：${args[i]}');
          return null;
      }
    }
    return options;
  }

  String? target;
  String? output;
  bool list = false;
}

class _Asset {
  const _Asset({required this.file, required this.sha256});

  factory _Asset.fromJson(Map<String, Object?> json) =>
      _Asset(file: json['file']! as String, sha256: json['sha256']! as String);

  final String file;
  final String sha256;

  String url(String baseUrl, String version) => '$baseUrl/v$version/$file';
}

class _Manifest {
  _Manifest({
    required this.version,
    required this.baseUrl,
    required this.assets,
  });

  factory _Manifest.load() {
    final file = File(p.join(_scriptDirectory(), 'zvec_sdk.json'));
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, Object?>) {
      throw StateError('zvec_sdk.json 格式不对');
    }
    final assets = <String, _Asset>{};
    final rawAssets = decoded['assets'];
    if (rawAssets is! Map<String, Object?>) {
      throw StateError('zvec_sdk.json 缺少 assets');
    }
    for (final entry in rawAssets.entries) {
      final value = entry.value;
      if (value is! Map<String, Object?>) continue;
      assets[entry.key] = _Asset.fromJson(value);
    }
    return _Manifest(
      version: decoded['version']! as String,
      baseUrl: decoded['baseUrl']! as String,
      assets: assets,
    );
  }

  final String version;
  final String baseUrl;
  final Map<String, _Asset> assets;
}

String _scriptDirectory() {
  final script = Platform.script;
  if (script.scheme == 'file') return File(script.toFilePath()).parent.path;
  return Directory.current.path;
}

String _hostTarget() {
  final architecture = _hostArchitecture();
  if (Platform.isWindows) return 'windows-$architecture';
  if (Platform.isLinux) return 'linux-$architecture';
  if (Platform.isMacOS) return 'osx-$architecture';
  if (Platform.isIOS) return 'ios';
  if (Platform.isAndroid) return 'android-arm64';
  throw UnsupportedError('不支持在 ${Platform.operatingSystem} 上运行本脚本');
}

String _hostArchitecture() {
  if (Platform.isWindows) {
    final arch = Platform.environment['PROCESSOR_ARCHITECTURE'] ?? '';
    return arch.toLowerCase().contains('arm64') ? 'arm64' : 'amd64';
  }
  final result = Process.runSync('uname', ['-m']);
  if (result.exitCode == 0) {
    final machine = '${result.stdout}'.trim().toLowerCase();
    if (machine.contains('arm64') || machine.contains('aarch64')) {
      return 'arm64';
    }
  }
  return 'amd64';
}

String _defaultCacheRoot() {
  final home =
      Platform.environment[Platform.isWindows ? 'LOCALAPPDATA' : 'HOME'];
  if (home == null || home.isEmpty) {
    return p.join(Directory.systemTemp.path, 'zvec-sdk');
  }
  return Platform.isWindows
      ? p.join(home, 'zvec-sdk')
      : p.join(home, '.cache', 'zvec-sdk');
}

Future<void> _download(
  _Manifest manifest,
  _Asset asset,
  String archiveFile,
) async {
  final existing = File(archiveFile);
  if (existing.existsSync()) {
    final current = sha256.convert(existing.readAsBytesSync()).toString();
    if (current == asset.sha256) return;
  }
  final url = asset.url(manifest.baseUrl, manifest.version);
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 30)
    ..idleTimeout = const Duration(seconds: 60);
  try {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final request = await client.getUrl(Uri.parse(url));
        request.followRedirects = true;
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) {
          throw HttpException(
            'HTTP ${response.statusCode}',
            uri: Uri.parse(url),
          );
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          bytes.add(chunk);
        }
        existing.writeAsBytesSync(bytes.takeBytes());
        stderr.writeln('已下载 $url');
        return;
      } on Object catch (error) {
        if (attempt == 2) rethrow;
        stderr.writeln('下载失败（第 ${attempt + 1} 次）：$error；稍后重试');
        await Future<void>.delayed(Duration(seconds: 2 * (attempt + 1)));
      }
    }
  } finally {
    client.close(force: true);
  }
}

void _verify(String archiveFile, String expected) {
  final actual = sha256.convert(File(archiveFile).readAsBytesSync()).toString();
  if (actual != expected) {
    throw StateError('$archiveFile 的 SHA-256 不匹配：期望 $expected，实际 $actual');
  }
}

void _extract(String archiveFile, String output) {
  final bytes = File(archiveFile).readAsBytesSync();
  final Archive archive;
  if (archiveFile.endsWith('.zip')) {
    archive = ZipDecoder().decodeBytes(bytes);
  } else {
    archive = TarDecoder().decodeBytes(GZipDecoder().decodeBytes(bytes));
  }
  Directory(output).createSync(recursive: true);
  for (final entry in archive.files) {
    if (!entry.isFile) continue;
    final path = p.normalize(p.join(output, entry.name));
    final target = Directory(output).absolute.path;
    if (!p.isWithin(target, path) && p.normalize(path) != target) {
      throw StateError('压缩包里的路径越界：${entry.name}');
    }
    File(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(entry.content);
  }
}

/// 解压完成标记：内容是这个目录对应的版本、平台与校验和。
const String _markerName = '.extracted';

/// 目标平台对应的 C 库；判断依据是下载的 SDK 而不是运行脚本的机器。
File _libraryPath(String output, String target) {
  if (target.startsWith('windows')) {
    return File(p.join(output, 'lib', 'zvec_c_api.dll'));
  }
  if (target.startsWith('osx')) {
    return File(p.join(output, 'lib', 'libzvec_c_api.dylib'));
  }
  if (target == 'ios') {
    // iOS 的 SDK 是 XCFramework；这里给出 framework 二进制的位置，供打包脚本取用。
    return File(
      p.join(output, 'zvec.xcframework', 'ios-arm64', 'zvec.framework', 'zvec'),
    );
  }
  return File(p.join(output, 'lib', 'libzvec_c_api.so'));
}
