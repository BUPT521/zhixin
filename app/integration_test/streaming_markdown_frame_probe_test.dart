import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kProfileMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart' show GptMarkdownConfig;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/streaming_markdown.dart';
import 'package:zhixin/ui/shared/streaming_reply.dart';

import 'support/streaming_markdown_probe.dart';

/// ADR-0143 第 14 项：在 PLK110 真机上量流式 Markdown 的突发分片帧耗时。
///
/// 这个入口只接受 Android profile 构建；本仓库当前 Flutter 版本的
/// `flutter test` 固定使用 debug，因此真机采集必须用：
///
/// ```
/// flutter drive --profile \
///   --driver=test_driver/streaming_markdown_frame_probe_driver.dart \
///   --target=integration_test/streaming_markdown_frame_probe_test.dart \
///   -d <PLK110 序列号> \
///   --dart-define=PROBE_SCENARIOS=mixed_burst,mixed_tail \
///   --dart-define=PROBE_REPEAT=5
/// ```
///
/// 不在 Android 或不在 profile 时注册为跳过，不打印也不写任何帧数据。
/// 完整口径、预算与结果回填方式见 `docs/流式分片帧耗时实测方法.md`。
const String _scenariosDefine = String.fromEnvironment(
  'PROBE_SCENARIOS',
  defaultValue: defaultStreamingMarkdownProbeScenarios,
);
const int _repeatDefine = int.fromEnvironment('PROBE_REPEAT', defaultValue: 5);
const int _warmupDefine = int.fromEnvironment('PROBE_WARMUP', defaultValue: 1);
const int _settleMsDefine = int.fromEnvironment(
  'PROBE_SETTLE_MS',
  defaultValue: 800,
);
const int _timingQuietMsDefine = int.fromEnvironment(
  'PROBE_TIMING_QUIET_MS',
  defaultValue: 350,
);
const int _timingTimeoutMsDefine = int.fromEnvironment(
  'PROBE_TIMING_TIMEOUT_MS',
  defaultValue: 5000,
);

void main() {
  final unavailableReason = !Platform.isAndroid
      ? '这是 Android 真机测量入口，需要连接 PLK110；主机上使用 '
            'test/ui/streaming_markdown_frame_probe_test.dart 检查口径与输入。'
      : !kProfileMode
      ? '本入口只在 profile 构建采集数字；当前不是 profile（本仓库的 '
            '`flutter test` 固定为 debug），已跳过且未产生帧数据。请按 '
            'docs/流式分片帧耗时实测方法.md 用 `flutter drive --profile`。'
      : null;
  if (unavailableReason != null) {
    test(
      '流式 Markdown 帧耗时探针（需要 Android profile 真机）',
      () {},
      skip: unavailableReason,
    );
    return;
  }

  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('流式 Markdown 混合长回答突发分片的真机帧耗时', (tester) async {
    final scenarios = parseStreamingMarkdownProbeScenarios(_scenariosDefine);
    final repeat = _requireAtLeast('PROBE_REPEAT', _repeatDefine, 1);
    final warmup = _requireAtLeast('PROBE_WARMUP', _warmupDefine, 0);
    final settle = Duration(
      milliseconds: _requireAtLeast('PROBE_SETTLE_MS', _settleMsDefine, 100),
    );
    final quiet = Duration(
      milliseconds: _requireAtLeast(
        'PROBE_TIMING_QUIET_MS',
        _timingQuietMsDefine,
        50,
      ),
    );
    final timeout = Duration(
      milliseconds: _requireAtLeast(
        'PROBE_TIMING_TIMEOUT_MS',
        _timingTimeoutMsDefine,
        500,
      ),
    );

    final reported = <ui.FrameTiming>[];
    void collectTimings(List<ui.FrameTiming> timings) {
      reported.addAll(timings);
    }

    binding.addTimingsCallback(collectTimings);
    addTearDown(() => binding.removeTimingsCallback(collectTimings));

    var runId = 0;
    Map<String, Object?>? device;
    final scenarioJson = <Map<String, Object?>>[];
    final framesByScenario = <String, List<StreamingMarkdownProbeFrame>>{};

    for (final name in scenarios) {
      final input = buildStreamingMarkdownProbeInput(name);
      for (var warm = 0; warm < warmup; warm++) {
        runId++;
        final result = await _runProbeOnce(
          tester: tester,
          input: input,
          reported: reported,
          runId: runId,
          settle: settle,
          quiet: quiet,
          timeout: timeout,
        );
        device ??= result.device;
      }

      final runs = <Map<String, Object?>>[];
      final pooled = <StreamingMarkdownProbeFrame>[];
      for (var run = 1; run <= repeat; run++) {
        runId++;
        final result = await _runProbeOnce(
          tester: tester,
          input: input,
          reported: reported,
          runId: runId,
          settle: settle,
          quiet: quiet,
          timeout: timeout,
        );
        device ??= result.device;
        pooled.addAll(result.frames);
        runs.add(<String, Object?>{
          'run': run,
          'frame_count': result.frames.length,
          'timing_selection': result.timingSelection,
          'frames': result.frames.map((frame) => frame.toJson()).toList(),
          'summary': summarizeStreamingMarkdownProbeFrames(result.frames),
          'diagnostics': result.diagnostics,
        });
      }
      framesByScenario[name] = pooled;
      scenarioJson.add(<String, Object?>{
        'name': input.name,
        'kind': input.kind,
        'description': input.description,
        'payload': input.toJson(),
        'warmup_runs': warmup,
        'repeat_count': repeat,
        'runs': runs,
        'summary': summarizeStreamingMarkdownProbeFrames(pooled),
        'exceeds_8_33_budget': streamingMarkdownProbeFramesExceedBudget(pooled),
        'exceeds_16_67_budget': streamingMarkdownProbeFramesExceedBudget(
          pooled,
          thresholdUs: streamingMarkdownProbeReferenceBudgetUs,
        ),
      });
    }

    final generatedAt = DateTime.now().toUtc();
    final report = <String, Object?>{
      'schema': streamingMarkdownProbeSchema,
      'probe_version': streamingMarkdownProbeVersion,
      'generated_at_utc': generatedAt.toIso8601String(),
      'build_mode': 'profile',
      'measurement_valid': true,
      'device': device,
      'settings': <String, Object?>{
        'scenarios': scenarios,
        'repeat': repeat,
        'warmup': warmup,
        'settle_ms': settle.inMilliseconds,
        'timing_quiet_ms': quiet.inMilliseconds,
        'timing_timeout_ms': timeout.inMilliseconds,
        'budget_hz': streamingMarkdownProbeBudgetHz,
        'budget_us': streamingMarkdownProbeBudgetUs,
        'reference_budget_hz': streamingMarkdownProbeReferenceBudgetHz,
        'reference_budget_us': streamingMarkdownProbeReferenceBudgetUs,
      },
      'render_path': <String, Object?>{
        'widget': 'StreamingMarkdownBody',
        'host': 'MaterialApp + Scaffold + SingleChildScrollView',
        'style': 'zhixinTheme.textTheme.bodyLarge',
        'html': false,
        'use_dollar_signs_for_latex': true,
        'fade_duration_ms': 220,
        'burst_injection': 'StreamingReplyBuffer.showPartial(fullText) 一次调用',
        'excluded': '聊天页面其余部件、底部三点提示、网络与模型调用',
      },
      'scenarios': scenarioJson,
      'decision': evaluateStreamingMarkdownProbeGate(framesByScenario),
    };

    final saved = await _saveProbeReport(report, generatedAt);
    report['output_files'] = saved.files;
    report['latest_output_files'] = saved.latest;
    // 默认 drive 结束后会卸载测试包，长日志也可能截断。由驱动在主机
    // build/integration_response_data.json 再保留一份完整的逐帧数据。
    binding.reportData = report;
    final pretty = '${const JsonEncoder.withIndent('  ').convert(report)}\n';
    for (final path in <String>[...saved.files, ...saved.latest]) {
      await File(path).writeAsString(pretty, flush: true);
    }
    // 机器读的一行 JSON；应用可写目录里的文件是完整、不截断的落盘副本。
    // ignore: avoid_print
    print('$streamingMarkdownProbeStdoutPrefix ${jsonEncode(report)}');
  }, timeout: const Timeout(Duration(minutes: 15)));
}

int _requireAtLeast(String name, int value, int minimum) {
  if (value < minimum) {
    throw ArgumentError.value(value, name, '必须大于等于 $minimum');
  }
  return value;
}

class _ProbeRunResult {
  const _ProbeRunResult({
    required this.frames,
    required this.diagnostics,
    required this.device,
    required this.timingSelection,
  });

  final List<StreamingMarkdownProbeFrame> frames;
  final Map<String, Object?> diagnostics;
  final Map<String, Object?> device;
  final String timingSelection;
}

Future<_ProbeRunResult> _runProbeOnce({
  required WidgetTester tester,
  required StreamingMarkdownProbeInput input,
  required List<ui.FrameTiming> reported,
  required int runId,
  required Duration settle,
  required Duration quiet,
  required Duration timeout,
}) async {
  final buffer = StreamingReplyBuffer()..begin(null);
  try {
    await tester.pumpWidget(
      _probeApp(buffer, ValueKey<String>('probe-run-$runId')),
    );
    await _drainReportedFrames(reported, quiet, timeout);
    final device = _readDeviceSnapshot(
      tester.element(find.byType(StreamingMarkdownBody)),
    );

    if (input.prefix.isNotEmpty) {
      streamingMarkdownDiagnostics.reset();
      await _deliver(tester, buffer, input.prefix);
      // 等前缀完成渐显、块入场，再把前缀帧全部算完并清掉。
      await Future<void>.delayed(settle);
    }
    await _drainReportedFrames(reported, quiet, timeout);
    reported.clear();
    streamingMarkdownDiagnostics.reset();

    final startWallUs = DateTime.now().microsecondsSinceEpoch;
    // 场景要求的一次到达：只有一个 showPartial 调用，不人为分片。
    await _deliver(tester, buffer, input.fullText);
    await Future<void>.delayed(settle);

    final collected = await _collectWindowFrames(
      reported: reported,
      startWallUs: startWallUs,
      quiet: quiet,
      timeout: timeout,
    );
    final diagnostics = _readDiagnostics();
    if (collected.frames.isEmpty) {
      throw StateError(
        '${input.name} 没有收到 FrameTiming；请确认是 Android 真机 profile 构建并保持亮屏。',
      );
    }
    if ((diagnostics['parses'] as int) <= 0 ||
        (diagnostics['renders'] as int) <= 0) {
      throw StateError('${input.name} 没有触发生产渲染器的解析与渲染。');
    }
    if (input.kind == 'tail_burst' &&
        (diagnostics['segments_reused'] as int) <= 0) {
      throw StateError('${input.name} 的稳定前缀没有被复用，尾部突发口径不成立。');
    }

    final frames = collected.frames
        .map(
          (timing) => StreamingMarkdownProbeFrame(
            buildUs: timing.buildDuration.inMicroseconds,
            rasterUs: timing.rasterDuration.inMicroseconds,
            totalUs: timing.totalSpan.inMicroseconds,
          ),
        )
        .toList(growable: false);
    return _ProbeRunResult(
      frames: frames,
      diagnostics: diagnostics,
      device: device,
      timingSelection: collected.selection,
    );
  } finally {
    // 先卸载监听 buffer 的组件，再释放 buffer，避免下一轮残留状态。
    await tester.pumpWidget(const SizedBox.shrink());
    buffer.dispose();
  }
}

// 默认测试策略在 pump 后会跳过动画帧，一直开 fullyLive 又会让测试框架
// 在动画结束后继续请求空帧。只在生产组件仍请求下一帧时保持实时绘制。
Future<void> _deliver(
  WidgetTester tester,
  StreamingReplyBuffer buffer,
  String text,
) async {
  final binding = IntegrationTestWidgetsFlutterBinding.instance;
  final previous = binding.framePolicy;
  void checkNextFrame(Duration _) {
    if (binding.hasScheduledFrame) {
      binding.addPostFrameCallback(checkNextFrame);
    } else {
      binding.framePolicy = previous;
    }
  }

  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  binding.addPostFrameCallback(checkNextFrame);
  buffer.showPartial(text);
  await tester.pump();
}

Widget _probeApp(StreamingReplyBuffer buffer, Key key) {
  final style = zhixinTheme.textTheme.bodyLarge;
  return MaterialApp(
    key: key,
    debugShowCheckedModeBanner: false,
    theme: zhixinTheme,
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
        child: ValueListenableBuilder<String>(
          valueListenable: buffer.text,
          builder: (context, text, _) => StreamingMarkdownBody(
            text: text,
            useDollarSignsForLatex: true,
            config: GptMarkdownConfig(style: style, html: false),
          ),
        ),
      ),
    ),
  );
}

Map<String, Object?> _readDeviceSnapshot(BuildContext context) {
  final media = MediaQuery.of(context);
  return <String, Object?>{
    'logical_width': media.size.width,
    'logical_height': media.size.height,
    'device_pixel_ratio': media.devicePixelRatio,
    'orientation': media.orientation.name,
    'text_scale_16': media.textScaler.scale(16) / 16,
    'disable_animations': media.disableAnimations,
    'bold_text': media.boldText,
    'accessible_navigation': media.accessibleNavigation,
    'platform': Platform.operatingSystem,
    'platform_version': Platform.operatingSystemVersion,
    'display_refresh_hz': View.of(context).display.refreshRate,
    'target_refresh_hz': streamingMarkdownProbeBudgetHz,
  };
}

Map<String, Object?> _readDiagnostics() {
  final notifications = streamingMarkdownDiagnostics.notificationsBySegment;
  return <String, Object?>{
    'parses': streamingMarkdownDiagnostics.parses,
    'renders': streamingMarkdownDiagnostics.renders,
    'counts_computed': streamingMarkdownDiagnostics.countsComputed,
    'segments_prepared': streamingMarkdownDiagnostics.segmentsPrepared,
    'segments_reused': streamingMarkdownDiagnostics.segmentsReused,
    'frame_notifications': streamingMarkdownDiagnostics.frameNotifications,
    'notified_segments': notifications.length,
    'notifications_by_segment_total': notifications.values.fold<int>(
      0,
      (total, count) => total + count,
    ),
  };
}

/// 等已产生的帧耗时回调全部送达：连续 [quiet] 内没有新增即认为批次结束。
Future<void> _drainReportedFrames(
  List<ui.FrameTiming> reported,
  Duration quiet,
  Duration timeout,
) async {
  final watch = Stopwatch()..start();
  var lastCount = reported.length;
  var lastChangeMs = 0;
  while (watch.elapsed < timeout) {
    await Future<void>.delayed(const Duration(milliseconds: 80));
    if (reported.length != lastCount) {
      lastCount = reported.length;
      lastChangeMs = watch.elapsedMilliseconds;
    }
    if (watch.elapsedMilliseconds - lastChangeMs >= quiet.inMilliseconds) {
      return;
    }
  }
}

/// 从清空点之后收到的回调里取本窗口的帧；墙钟字段可用时再按墙钟窗口筛选。
///
/// 某些平台不给 `rasterFinishWallTime` 或它的纪元与 `DateTime.now()` 不一致，
/// 此时退回到“清空之后到达的回调”顺序，并在结果里记为 `callback_arrival`。
Future<({List<ui.FrameTiming> frames, String selection})> _collectWindowFrames({
  required List<ui.FrameTiming> reported,
  required int startWallUs,
  required Duration quiet,
  required Duration timeout,
}) async {
  final watch = Stopwatch()..start();
  var lastCount = -1;
  var lastChangeMs = 0;
  var selection = 'callback_arrival';
  while (watch.elapsed < timeout) {
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final picked = _selectWindowFrames(reported, startWallUs);
    selection = picked.selection;
    if (picked.frames.length != lastCount) {
      lastCount = picked.frames.length;
      lastChangeMs = watch.elapsedMilliseconds;
    }
    if (picked.frames.isNotEmpty &&
        watch.elapsedMilliseconds - lastChangeMs >= quiet.inMilliseconds) {
      return (frames: picked.frames, selection: selection);
    }
  }
  final picked = _selectWindowFrames(reported, startWallUs);
  return (frames: picked.frames, selection: picked.selection);
}

({List<ui.FrameTiming> frames, String selection}) _selectWindowFrames(
  List<ui.FrameTiming> reported,
  int startWallUs,
) {
  if (reported.isEmpty) {
    return (frames: const <ui.FrameTiming>[], selection: 'callback_arrival');
  }
  final aligned = _wallClockAligned(reported);
  if (!aligned) {
    return (
      frames: List<ui.FrameTiming>.of(reported),
      selection: 'callback_arrival',
    );
  }
  return (
    frames: reported
        .where(
          (timing) =>
              timing.timestampInMicroseconds(
                ui.FramePhase.rasterFinishWallTime,
              ) >=
              startWallUs,
        )
        .toList(),
    selection: 'wall_clock',
  );
}

bool _wallClockAligned(List<ui.FrameTiming> timings) {
  final now = DateTime.now().microsecondsSinceEpoch;
  final tolerance = const Duration(minutes: 5).inMicroseconds;
  for (final timing in timings.reversed.take(3)) {
    final wall = timing.timestampInMicroseconds(
      ui.FramePhase.rasterFinishWallTime,
    );
    if (wall > 0 && (wall - now).abs() < tolerance) return true;
  }
  return false;
}

Future<({List<String> files, List<String> latest})> _saveProbeReport(
  Map<String, Object?> report,
  DateTime generatedAt,
) async {
  final stamp = generatedAt
      .toIso8601String()
      .replaceAll(RegExp(r'[^0-9A-Za-z]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  final directories = <Directory>[];
  try {
    final docs = await getApplicationDocumentsDirectory();
    directories.add(
      Directory(p.join(docs.path, 'streaming_markdown_frame_probe')),
    );
  } catch (_) {
    // 继续尝试外部应用目录。
  }
  try {
    final external = await getExternalStorageDirectory();
    if (external != null) {
      directories.add(
        Directory(p.join(external.path, 'streaming_markdown_frame_probe')),
      );
    }
  } catch (_) {
    // 没有外部应用目录时只保留应用文档目录。
  }
  if (directories.isEmpty) {
    throw StateError('没有可取的应用可写目录来保存流式 Markdown 帧探针结果');
  }
  final files = <String>[];
  final latest = <String>[];
  for (final directory in directories) {
    await directory.create(recursive: true);
    files.add(p.join(directory.path, 'probe-$stamp.json'));
    latest.add(p.join(directory.path, 'latest.json'));
  }
  // 报告里的 output_files 由调用方在拿到路径后补上并重写；这里先校验可编码。
  try {
    jsonEncode(report);
  } catch (error) {
    throw StateError('探针报告不是合法 JSON：$error');
  }
  return (files: files, latest: latest);
}
