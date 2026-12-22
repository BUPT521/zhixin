import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:zhixin/ui/features/question_crop_page.dart';

import 'support/rss_sampler.dart';

/// PLK110 上原生图片压缩与旧纯 Dart 实现的耗时、进程内存对照。
///
/// 每次启动只测一档，避免前一次压缩留下的原生堆或 Dart 堆污染下一种实现；
/// `IMAGE_BENCH_CASE=source` 测相机原图 4032×3024 → 2048×1536（q90），
/// `IMAGE_BENCH_CASE=crop` 测框选后 2048×1536 → 1600×1200（q88）。
/// `IMAGE_BENCH_MODE=native` 走生产 [shrinkCaptureImage]；`dart` 复现 ADR-0113
/// 之前的 `Isolate.run` + `decodeImage` + `copyResize` + `encodeJpg`。
///
/// ```
/// flutter test integration_test/image_compress_device_bench_test.dart -d <序列号> \
///   --dart-define=IMAGE_BENCH_CASE=source --dart-define=IMAGE_BENCH_MODE=native \
///   --dart-define=IMAGE_BENCH_RUNS=5
/// ```
///
/// 同一档的 native 与 dart 各测一轮，取中位数。输入是固定种子合成的高质量 JPEG，
/// 首次运行在独立 isolate 内生成并保存到应用文档目录，不把图片或真实照片放进仓库。
/// 计时覆盖一次异步调用的往返；内存用 `/proc/self/status` 的 VmRSS 每 10 毫秒
/// 采样一次，报告相对本轮调用前的变化，也保留绝对峰值。
const _mode = String.fromEnvironment(
  'IMAGE_BENCH_MODE',
  defaultValue: 'native',
);
const _case = String.fromEnvironment(
  'IMAGE_BENCH_CASE',
  defaultValue: 'source',
);
const _runs = int.fromEnvironment('IMAGE_BENCH_RUNS', defaultValue: 5);
const _warmup = int.fromEnvironment('IMAGE_BENCH_WARMUP', defaultValue: 1);
const _fixtureName = 'photo_4032x3024.jpg';
const _cropFixtureName = 'crop_2048x1536.jpg';
const _sourceWidth = 4032;
const _sourceHeight = 3024;
const _cropWidth = 2048;
const _cropHeight = 1536;

Uint8List _generatePhoto() {
  final bytes = Uint8List(_sourceWidth * _sourceHeight * 3);
  var offset = 0;
  for (var y = 0; y < _sourceHeight; y++) {
    final yf = y / (_sourceHeight - 1);
    final band = (y ~/ 96) & 1;
    for (var x = 0; x < _sourceWidth; x++) {
      final xf = x / (_sourceWidth - 1);
      final checker = ((x >> 4) + (y >> 4)) & 1;
      final grain = (((x * 31 + y * 17 + (x * y * 3)) & 63) - 32) ~/ 2;
      final r = (42 + 178 * xf + 32 * band).round() + grain;
      final g = (56 + 144 * yf + 34 * checker).round() + grain;
      final b =
          (72 + 128 * (1 - xf) + 30 * (((x ^ y) & 15) / 15)).round() + grain;
      bytes[offset++] = r.clamp(0, 255);
      bytes[offset++] = g.clamp(0, 255);
      bytes[offset++] = b.clamp(0, 255);
    }
  }
  final image = img.Image.fromBytes(
    width: _sourceWidth,
    height: _sourceHeight,
    bytes: bytes.buffer,
    numChannels: 3,
  );
  return img.encodeJpg(image, quality: 95);
}

Uint8List _generateCrop(Uint8List source) {
  final decoded = img.decodeImage(source);
  if (decoded == null) throw StateError('合成原图无法解码');
  final cropped = img.copyResize(
    decoded,
    width: _cropWidth,
    height: _cropHeight,
    interpolation: img.Interpolation.average,
  );
  return img.encodeJpg(cropped, quality: 95);
}

Future<File> _ensureFixture(
  Directory root,
  String name,
  Uint8List bytes,
) async {
  final file = File(p.join(root.path, name));
  if (!file.existsSync()) {
    await file.writeAsBytes(bytes, flush: true);
  }
  return file;
}

/// 测试 APK 安装后可以清掉应用数据；真机测量时由宿主机先把合成图放进应用文档目录，
/// 让被测进程从干净内存开始。等不到时退回进程内生成，结果仍可复现，但峰值会包含
/// 生成阶段的堆，不能拿来做两种实现的差值对照。
Future<bool> _waitForInjectedFixture(String path) async {
  final file = File(path);
  for (var i = 0; i < 50; i++) {
    if (file.existsSync() && file.lengthSync() > 0) return true;
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return false;
}

/// ADR-0113 之前的实现，逐行与旧 production 代码一致。
Uint8List _shrinkLegacy(
  Uint8List source, {
  required int maxSide,
  required int quality,
}) {
  final decoded = img.decodeImage(source);
  if (decoded == null) throw const FormatException('图片无法解码');
  var shrunk = decoded;
  final longest = shrunk.width > shrunk.height ? shrunk.width : shrunk.height;
  if (longest > maxSide) {
    shrunk = shrunk.width >= shrunk.height
        ? img.copyResize(shrunk, width: maxSide)
        : img.copyResize(shrunk, height: maxSide);
  }
  return img.encodeJpg(shrunk, quality: quality);
}

int _median(List<int> values) {
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2];
}

int _microsToTenthsMs(int micros) => (micros / 100).round();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('PLK110 图片压缩的耗时与进程内存对照', (tester) async {
    if (_mode != 'native' && _mode != 'dart') {
      fail('IMAGE_BENCH_MODE 只能是 native 或 dart，收到 $_mode');
    }
    if (_case != 'source' && _case != 'crop') {
      fail('IMAGE_BENCH_CASE 只能是 source 或 crop，收到 $_case');
    }
    if (_runs < 1) fail('IMAGE_BENCH_RUNS 必须大于零');
    final documents = await getApplicationDocumentsDirectory();
    final root = Directory(
      p.join(documents.path, 'image_compress_device_bench'),
    );
    root.createSync(recursive: true);

    final sourceFile = File(p.join(root.path, _fixtureName));
    if (!sourceFile.existsSync()) {
      if (await _waitForInjectedFixture(sourceFile.path)) {
        // ignore: avoid_print
        print('IMAGE_BENCH_FIXTURE_INJECTED ${sourceFile.path}');
      } else {
        final generatedWatch = Stopwatch()..start();
        final bytes = await Isolate.run(_generatePhoto);
        await _ensureFixture(root, _fixtureName, bytes);
        // ignore: avoid_print
        print(
          'IMAGE_BENCH_FIXTURE ${jsonEncode(<String, Object?>{'name': _fixtureName, 'bytes': bytes.length, 'generation_ms': generatedWatch.elapsedMilliseconds})}',
        );
      }
    }

    final cropFile = File(p.join(root.path, _cropFixtureName));
    if (!cropFile.existsSync()) {
      if (await _waitForInjectedFixture(cropFile.path)) {
        // ignore: avoid_print
        print('IMAGE_BENCH_FIXTURE_INJECTED ${cropFile.path}');
      } else {
        final source = sourceFile.readAsBytesSync();
        final bytes = await Isolate.run(() => _generateCrop(source));
        await _ensureFixture(root, _cropFixtureName, bytes);
        // ignore: avoid_print
        print(
          'IMAGE_BENCH_FIXTURE ${jsonEncode(<String, Object?>{'name': _cropFixtureName, 'bytes': bytes.length})}',
        );
      }
    }

    final isSource = _case == 'source';
    final input = (isSource ? sourceFile : cropFile).readAsBytesSync();
    final maxSide = isSource ? 2048 : 1600;
    final quality = isSource ? 90 : 88;
    final expectedWidth = isSource ? 2048 : 1600;
    final expectedHeight = isSource ? 1536 : 1200;
    final platformName = FlutterImageCompressPlatform.instance.runtimeType
        .toString();
    if (_mode == 'native' && platformName.contains('Unsupported')) {
      fail('当前进程没有注册原生压缩实现：$platformName');
    }

    Future<Uint8List> compress() => _mode == 'native'
        ? shrinkCaptureImage(input, maxSide: maxSide, quality: quality)
        : Isolate.run(
            () => _shrinkLegacy(input, maxSide: maxSide, quality: quality),
          );

    for (var i = 0; i < _warmup; i++) {
      await compress();
    }

    final elapsedMicros = <int>[];
    final rssBefore = <int>[];
    final rssPeak = <int>[];
    final rssAfter = <int>[];
    final outputBytes = <int>[];
    late Uint8List lastOutput;
    for (var i = 0; i < _runs; i++) {
      final sampler = RssSampler()..start();
      final watch = Stopwatch()..start();
      lastOutput = await compress();
      watch.stop();
      sampler.stop();
      elapsedMicros.add(watch.elapsedMicroseconds);
      rssBefore.add(sampler.startRss);
      rssPeak.add(sampler.peak);
      rssAfter.add(readRssBytes());
      outputBytes.add(lastOutput.length);
    }
    final decoded = img.decodeJpg(lastOutput);
    expect(decoded?.width, expectedWidth);
    expect(decoded?.height, expectedHeight);
    final peakDelta = [
      for (var i = 0; i < rssPeak.length; i++) rssPeak[i] - rssBefore[i],
    ];
    final result = <String, Object?>{
      'case': _case,
      'mode': _mode,
      'platform': platformName,
      'input': isSource ? _fixtureName : _cropFixtureName,
      'input_bytes': input.length,
      'max_side': maxSide,
      'quality': quality,
      'warmup': _warmup,
      'runs': _runs,
      'output_width': decoded?.width ?? 0,
      'output_height': decoded?.height ?? 0,
      'output_bytes': outputBytes.last,
      'elapsed_ms': [
        for (final micros in elapsedMicros) _microsToTenthsMs(micros) / 10,
      ],
      'elapsed_median_ms': _microsToTenthsMs(_median(elapsedMicros)) / 10,
      'rss_before_mb': [for (final value in rssBefore) value / (1024 * 1024)],
      'rss_peak_mb': [for (final value in rssPeak) value / (1024 * 1024)],
      'rss_after_mb': [for (final value in rssAfter) value / (1024 * 1024)],
      'rss_peak_delta_mb': [
        for (final value in peakDelta) value / (1024 * 1024),
      ],
      'rss_peak_delta_median_mb': _median(peakDelta) / (1024 * 1024),
    };
    IntegrationTestWidgetsFlutterBinding.instance.reportData = {
      'image_bench': result,
    };
    // ignore: avoid_print
    print('IMAGE_DEVICE_BENCH ${jsonEncode(result)}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
