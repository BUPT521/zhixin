import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart' show GptMarkdownConfig;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/streaming_markdown.dart';
import 'package:zhixin/ui/shared/streaming_reply.dart';

import '../../integration_test/support/streaming_markdown_probe.dart';

void main() {
  group('流式分片探针的输入与口径（主机检查，不是真机帧数据）', () {
    test('默认选择混合整段与尾部突发，拒绝未知或重复场景', () {
      expect(
        parseStreamingMarkdownProbeScenarios(
          defaultStreamingMarkdownProbeScenarios,
        ),
        <String>['mixed_burst', 'mixed_tail'],
      );
      expect(streamingMarkdownProbeGateScenarios, <String>[
        'mixed_burst',
        'mixed_tail',
      ]);
      expect(
        parseStreamingMarkdownProbeScenarios('mixed_burst, table_burst'),
        <String>['mixed_burst', 'table_burst'],
      );
      expect(
        () => parseStreamingMarkdownProbeScenarios(''),
        throwsArgumentError,
      );
      expect(
        () => parseStreamingMarkdownProbeScenarios('mixed_burst,unknown'),
        throwsArgumentError,
      );
      expect(
        () => parseStreamingMarkdownProbeScenarios('mixed_burst,mixed_burst'),
        throwsArgumentError,
      );
    });

    test('混合输入覆盖长段中文、宽表格与块级、行内公式，且两种到达方式正文相同', () {
      final cold = buildStreamingMarkdownProbeInput('mixed_burst');
      final tail = buildStreamingMarkdownProbeInput('mixed_tail');
      expect(cold.kind, 'cold_burst');
      expect(tail.kind, 'tail_burst');
      expect(cold.prefix, isEmpty);
      expect(tail.prefix, isNotEmpty);
      expect(cold.fullText, tail.fullText);
      expect(cold.burst, cold.fullText);
      expect(tail.fullText, '${tail.prefix}${tail.burst}');
      expect(tail.burst.trimLeft(), startsWith('### 常用公式与使用条件'));

      for (final input in <StreamingMarkdownProbeInput>[cold, tail]) {
        final burst = analyzeStreamingMarkdownProbeText(input.burst);
        expect(burst['chars_utf16'] as int, greaterThan(3000));
        expect(burst['chinese_chars'] as int, greaterThan(1000));
        expect(burst['table_columns'] as int, greaterThanOrEqualTo(8));
        expect(burst['table_rows'] as int, greaterThanOrEqualTo(10));
        expect(burst['block_formulas'] as int, greaterThanOrEqualTo(3));
        expect(burst['inline_formulas'] as int, greaterThanOrEqualTo(5));
        expect(input.burst, contains(r'$$'));
        expect(input.burst, contains(r'\frac'));
        expect(input.burst, contains(r'\sum'));
        expect(input.burst, contains(r'P(A \mid B)'));
        expect(input.burst, contains('| 环节 |'));
        final encoded = jsonEncode(input.toJson());
        expect(encoded, contains('"fingerprint_fnv1a32"'));
      }

      final full = analyzeStreamingMarkdownProbeText(cold.fullText);
      expect(
        full['fingerprint_fnv1a32'],
        analyzeStreamingMarkdownProbeText(tail.fullText)['fingerprint_fnv1a32'],
      );
      expect(full['table_columns'], 8);
      expect(full['table_rows'], 13);
    });

    test('单独的正文、表格、公式场景用于归因，并各自覆盖对应结构', () {
      final chinese = buildStreamingMarkdownProbeInput('chinese_burst');
      final table = buildStreamingMarkdownProbeInput('table_burst');
      final formula = buildStreamingMarkdownProbeInput('formula_burst');
      final chineseStats = analyzeStreamingMarkdownProbeText(chinese.burst);
      final tableStats = analyzeStreamingMarkdownProbeText(table.burst);
      final formulaStats = analyzeStreamingMarkdownProbeText(formula.burst);

      expect(chineseStats['chinese_chars'] as int, greaterThan(2000));
      expect(chineseStats['table_columns'], 0);
      expect(chineseStats['block_formulas'], 0);
      expect(chineseStats['inline_formulas'], 0);

      expect(tableStats['table_columns'], 8);
      expect(tableStats['table_rows'], 13);
      expect(tableStats['block_formulas'], 0);
      expect(tableStats['inline_formulas'], greaterThan(0));

      expect(formulaStats['block_formulas'], 4);
      expect(formulaStats['inline_formulas'], greaterThanOrEqualTo(3));
      expect(formulaStats['table_columns'], 0);
      expect(
        () => buildStreamingMarkdownProbeInput('unknown'),
        throwsArgumentError,
      );
    });

    test('分位数采用最近秩法，超预算计数使用严格大于并同时给出两档阈值', () {
      final frames = <StreamingMarkdownProbeFrame>[
        const StreamingMarkdownProbeFrame(
          buildUs: 1000,
          rasterUs: 500,
          totalUs: 2000,
        ),
        const StreamingMarkdownProbeFrame(
          buildUs: 2000,
          rasterUs: 8330,
          totalUs: 9000,
        ),
        const StreamingMarkdownProbeFrame(
          buildUs: 8330,
          rasterUs: 8330,
          totalUs: 8330,
        ),
        const StreamingMarkdownProbeFrame(
          buildUs: 3000,
          rasterUs: 4000,
          totalUs: 16670,
        ),
        const StreamingMarkdownProbeFrame(
          buildUs: 9000,
          rasterUs: 16670,
          totalUs: 16671,
        ),
      ];
      final summary = summarizeStreamingMarkdownProbeFrames(frames);
      expect(summary['frame_count'], 5);
      final build = summary['build']! as Map<String, Object?>;
      expect(build['count'], 5);
      expect(build['min_us'], 1000);
      expect(build['mean_us'], 4666.0);
      expect(build['p50_us'], 3000);
      expect(build['p90_us'], 9000);
      expect(build['p95_us'], 9000);
      expect(build['p99_us'], 9000);
      expect(build['max_us'], 9000);
      expect(build['over_8_33'], 1);
      expect(build['over_16_67'], 0);

      final raster = summary['raster']! as Map<String, Object?>;
      expect(raster['p50_us'], 8330);
      expect(raster['p90_us'], 16670);
      expect(raster['over_8_33'], 1);
      expect(raster['over_16_67'], 0);

      final total = summary['total']! as Map<String, Object?>;
      expect(total['p50_us'], 9000);
      expect(total['over_8_33'], 3);
      expect(total['over_16_67'], 1);

      final over = summary['over_budget_frames']! as Map<String, Object?>;
      final at120 = over['8_33']! as Map<String, Object?>;
      expect(at120['threshold_us'], 8330);
      expect(at120['build'], 1);
      expect(at120['raster'], 1);
      expect(at120['total'], 3);
      expect(at120['any_metric'], 3);
      final at60 = over['16_67']! as Map<String, Object?>;
      expect(at60['threshold_us'], 16670);
      expect(at60['build'], 0);
      expect(at60['raster'], 0);
      expect(at60['total'], 1);
      expect(at60['any_metric'], 1);

      expect(
        streamingMarkdownProbeFramesExceedBudget(
          const <StreamingMarkdownProbeFrame>[
            StreamingMarkdownProbeFrame(
              buildUs: 8330,
              rasterUs: 8330,
              totalUs: 8330,
            ),
          ],
        ),
        isFalse,
      );
      expect(
        streamingMarkdownProbeFramesExceedBudget(
          const <StreamingMarkdownProbeFrame>[
            StreamingMarkdownProbeFrame(
              buildUs: 8331,
              rasterUs: 100,
              totalUs: 200,
            ),
          ],
        ),
        isTrue,
      );
      expect(
        () => summarizeStreamingMarkdownProbeFrames(
          const <StreamingMarkdownProbeFrame>[],
        ),
        throwsArgumentError,
      );
    });

    test('判定闸门只取混合整段与尾部突发，单独场景只用于归因', () {
      const under = <StreamingMarkdownProbeFrame>[
        StreamingMarkdownProbeFrame(
          buildUs: 1000,
          rasterUs: 1000,
          totalUs: 3000,
        ),
      ];
      const over = <StreamingMarkdownProbeFrame>[
        StreamingMarkdownProbeFrame(
          buildUs: 8331,
          rasterUs: 1000,
          totalUs: 9000,
        ),
      ];
      final onlyMixedUnder = evaluateStreamingMarkdownProbeGate(
        <String, List<StreamingMarkdownProbeFrame>>{
          'mixed_burst': under,
          'mixed_tail': under,
          'table_burst': over,
        },
      );
      expect(onlyMixedUnder['gate_scenarios_complete'], isTrue);
      expect(onlyMixedUnder['evaluated_scenarios'], <String>[
        'mixed_burst',
        'mixed_tail',
      ]);
      expect(onlyMixedUnder['any_frame_exceeds_8_33'], isFalse);
      expect(onlyMixedUnder['any_frame_exceeds_16_67'], isFalse);
      expect(
        onlyMixedUnder['hint'],
        'within_8_33_budget_record_evidence_and_close_optimization_branch',
      );

      final tailOver = evaluateStreamingMarkdownProbeGate(
        <String, List<StreamingMarkdownProbeFrame>>{
          'mixed_burst': under,
          'mixed_tail': over,
        },
      );
      expect(tailOver['any_frame_exceeds_8_33'], isTrue);
      expect(tailOver['any_frame_exceeds_16_67'], isFalse);
      expect(
        tailOver['hint'],
        'exceeds_8_33_budget_consider_per_frame_budget_or_chunked_parse',
      );

      final incomplete = evaluateStreamingMarkdownProbeGate(
        <String, List<StreamingMarkdownProbeFrame>>{'table_burst': over},
      );
      expect(incomplete['gate_scenarios_complete'], isFalse);
      expect(incomplete['evaluated_scenarios'], isEmpty);
      expect(incomplete['any_frame_exceeds_8_33'], isNull);
      expect(incomplete['hint'], 'not_evaluated_no_mixed_scenario');
    });
  });

  group('主机冒烟：生产 StreamingMarkdownBody 可接收探针输入', () {
    testWidgets('混合整段一次到达触发解析、渲染且不抛异常', (tester) async {
      final input = buildStreamingMarkdownProbeInput('mixed_burst');
      final buffer = StreamingReplyBuffer()..begin(null);
      addTearDown(buffer.dispose);
      await tester.pumpWidget(
        _probeApp(buffer, const ValueKey<String>('cold')),
      );
      streamingMarkdownDiagnostics.reset();

      buffer.showPartial(input.fullText);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      expect(find.byType(StreamingMarkdownBody), findsOneWidget);
      expect(streamingMarkdownDiagnostics.parses, greaterThan(0));
      expect(streamingMarkdownDiagnostics.renders, greaterThan(0));
      expect(streamingMarkdownDiagnostics.countsComputed, greaterThan(0));
      expect(find.textContaining('条件概率', findRichText: true), findsWidgets);
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(milliseconds: 900));
      expect(tester.takeException(), isNull);
    });

    testWidgets('尾部突发复用已落定的前缀段并继续解析新段', (tester) async {
      final input = buildStreamingMarkdownProbeInput('mixed_tail');
      final buffer = StreamingReplyBuffer()..begin(null);
      addTearDown(buffer.dispose);
      await tester.pumpWidget(
        _probeApp(buffer, const ValueKey<String>('tail')),
      );

      buffer.showPartial(input.prefix);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      streamingMarkdownDiagnostics.reset();

      buffer.showPartial(input.fullText);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      expect(streamingMarkdownDiagnostics.segmentsReused, greaterThan(0));
      expect(streamingMarkdownDiagnostics.parses, greaterThan(0));
      expect(streamingMarkdownDiagnostics.renders, greaterThan(0));
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(milliseconds: 900));
      expect(tester.takeException(), isNull);
    });
  });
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
