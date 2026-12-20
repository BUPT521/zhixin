import 'dart:convert';

/// 流式分片帧耗时探针的协议常量与纯 Dart 逻辑。
///
/// 真机入口在 `integration_test/streaming_markdown_frame_probe_test.dart`，
/// 主机回归在 `test/ui/streaming_markdown_frame_probe_test.dart`。本文件只放
/// 可复现的输入构造、帧统计与预算判定，方便在没有设备时用普通 `flutter test`
/// 验证口径；这里不读取时钟，也不产生任何真机数字。

const String streamingMarkdownProbeSchema =
    'zhixin.streaming_markdown_frame_probe/v1';

/// 真机测试独占一行打印的 JSON 前缀；`flutter drive` 输出与 logcat 都据此提取。
const String streamingMarkdownProbeStdoutPrefix =
    'STREAMING_MARKDOWN_FRAME_PROBE';

/// 输入构造与字段口径变化时递增；同版本、同提交生成同一份文本。
const int streamingMarkdownProbePayloadVersion = 1;

/// 真机探针与报告口径版本。
const int streamingMarkdownProbeVersion = 2;

/// PLK110 的 120Hz 预算与用作参考的 60Hz 预算，阈值统一以微秒比较。
const int streamingMarkdownProbeBudgetHz = 120;
const int streamingMarkdownProbeBudgetUs = 8330;
const int streamingMarkdownProbeReferenceBudgetHz = 60;
const int streamingMarkdownProbeReferenceBudgetUs = 16670;

const String defaultStreamingMarkdownProbeScenarios = 'mixed_burst,mixed_tail';

const List<String> streamingMarkdownProbeScenarioNames = <String>[
  'mixed_burst',
  'mixed_tail',
  'chinese_burst',
  'table_burst',
  'formula_burst',
];

/// ADR-0143 第 14 项的判定输入：同一份混合长回答的整段突发与尾部突发。
const List<String> streamingMarkdownProbeGateScenarios = <String>[
  'mixed_burst',
  'mixed_tail',
];

List<String> parseStreamingMarkdownProbeScenarios(String raw) {
  final names = raw
      .split(',')
      .map((name) => name.trim())
      .where((name) => name.isNotEmpty)
      .toList();
  if (names.isEmpty) {
    throw ArgumentError.value(raw, 'PROBE_SCENARIOS', '至少指定一个场景');
  }
  final seen = <String>{};
  for (final name in names) {
    if (!streamingMarkdownProbeScenarioNames.contains(name)) {
      throw ArgumentError.value(
        name,
        'PROBE_SCENARIOS',
        '未知场景；可用值为 ${streamingMarkdownProbeScenarioNames.join(', ')}',
      );
    }
    if (!seen.add(name)) {
      throw ArgumentError.value(name, 'PROBE_SCENARIOS', '场景不能重复');
    }
  }
  return List<String>.unmodifiable(names);
}

/// 一次注入使用的场景：先有 [prefix] 再有 [burst]，两者拼接即 [fullText]。
///
/// `mixed_burst` 的 [prefix] 为空，[burst] 是整份混合长回答；`mixed_tail`
/// 先渲染 [prefix] 并等它落定，再把 [burst] 作为一次尾部突发注入。两种到达
/// 方式的 [fullText] 完全相同，便于在同一输入上比较。
class StreamingMarkdownProbeInput {
  const StreamingMarkdownProbeInput({
    required this.name,
    required this.kind,
    required this.description,
    required this.prefix,
    required this.burst,
  });

  final String name;
  final String kind;
  final String description;
  final String prefix;
  final String burst;

  String get fullText => '$prefix$burst';

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'kind': kind,
    'description': description,
    'payload_version': streamingMarkdownProbePayloadVersion,
    'prefix': analyzeStreamingMarkdownProbeText(prefix),
    'burst': analyzeStreamingMarkdownProbeText(burst),
    'full_text': analyzeStreamingMarkdownProbeText(fullText),
  };
}

Map<String, Object?> analyzeStreamingMarkdownProbeText(String text) {
  final blocks = RegExp(r'\$\$[\s\S]*?\$\$').allMatches(text).toList();
  final withoutBlocks = text.replaceAll(RegExp(r'\$\$[\s\S]*?\$\$'), '');
  final table = _tableShape(text);
  return <String, Object?>{
    'chars_utf16': text.length,
    'utf8_bytes': utf8.encode(text).length,
    'chinese_chars': RegExp(r'[\u4e00-\u9fff]').allMatches(text).length,
    'table_columns': table.columns,
    'table_rows': table.rows,
    'block_formulas': blocks.length,
    'inline_formulas': _countInlineDollarMath(withoutBlocks),
    'fingerprint_fnv1a32': _fnv1a32(text),
  };
}

({int columns, int rows}) _tableShape(String text) {
  var columns = 0;
  var rows = 0;
  final lines = text.split('\n');
  var index = 0;
  while (index < lines.length) {
    if (!lines[index].trimLeft().startsWith('|')) {
      index++;
      continue;
    }
    final block = <String>[];
    while (index < lines.length && lines[index].trimLeft().startsWith('|')) {
      block.add(lines[index]);
      index++;
    }
    columns = columns < _tableColumnCount(block.first)
        ? _tableColumnCount(block.first)
        : columns;
    final hasSeparator =
        block.length >= 2 &&
        RegExp(r'^\|[\s|:\-]*\|$').hasMatch(block[1].trim());
    rows += block.length - (hasSeparator ? 1 : 0);
  }
  return (columns: columns, rows: rows);
}

int _tableColumnCount(String line) => line
    .trim()
    .split('|')
    .map((cell) => cell.trim())
    .where((cell) => cell.isNotEmpty)
    .length;

/// 数出行内 `$...$`，忽略转义；块级 `$$...$$` 已在调用前移除。
int _countInlineDollarMath(String text) {
  var count = 0;
  var index = 0;
  while (index < text.length) {
    final unit = text.codeUnitAt(index);
    if (unit == 0x5C) {
      index += 2;
      continue;
    }
    if (unit != 0x24) {
      index++;
      continue;
    }
    if (index + 1 < text.length && text.codeUnitAt(index + 1) == 0x24) {
      index += 2;
      continue;
    }
    final lineEnd = text.indexOf('\n', index + 1);
    final limit = lineEnd == -1 ? text.length : lineEnd;
    var cursor = index + 1;
    var close = -1;
    while (cursor < limit) {
      if (text.codeUnitAt(cursor) == 0x5C) {
        cursor += 2;
        continue;
      }
      if (text.codeUnitAt(cursor) == 0x24) {
        close = cursor;
        break;
      }
      cursor++;
    }
    if (close != -1) {
      count++;
      index = close + 1;
    } else {
      index++;
    }
  }
  return count;
}

String _fnv1a32(String text) {
  var hash = 0x811C9DC5;
  for (final unit in text.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

StreamingMarkdownProbeInput buildStreamingMarkdownProbeInput(String name) {
  switch (name) {
    case 'mixed_burst':
      final answer = _mixedAnswer();
      return StreamingMarkdownProbeInput(
        name: name,
        kind: 'cold_burst',
        description: '同一份混合长回答从空正文一次到达：长段中文、宽表格、块级 \$\$ 公式与行内 LaTeX 一次更新完成。',
        prefix: '',
        burst: '${answer.head}\n\n${answer.body}',
      );
    case 'mixed_tail':
      final answer = _mixedAnswer();
      return StreamingMarkdownProbeInput(
        name: name,
        kind: 'tail_burst',
        description: '先渲染并等混合长回答的前半部分落定，再把含长段中文、宽表格与公式的后半部分作为一次尾部突发注入。',
        prefix: answer.head,
        burst: '\n\n${answer.body}',
      );
    case 'chinese_burst':
      return StreamingMarkdownProbeInput(
        name: name,
        kind: 'component_burst',
        description: '只有长段中文的一次突发，用来判断正文排版是否单独造成超预算帧。',
        prefix: '',
        burst: _proseBlock(
          start: 0,
          count: 16,
        ).replaceAll(RegExp(r'\$[^$\n]+\$'), '对应的概率'),
      );
    case 'table_burst':
      return StreamingMarkdownProbeInput(
        name: name,
        kind: 'component_burst',
        description: '只有宽表格的一次突发，用来判断表格排版是否单独造成超预算帧。',
        prefix: '',
        burst: _wideTable(),
      );
    case 'formula_burst':
      return StreamingMarkdownProbeInput(
        name: name,
        kind: 'component_burst',
        description: '只有块级与行内 LaTeX 的一次突发，用来判断公式排版是否单独造成超预算帧。',
        prefix: '',
        burst: '### 常用公式与使用条件\n\n${_formulaSection()}',
      );
    default:
      throw ArgumentError.value(
        name,
        'name',
        '未知场景；可用值为 ${streamingMarkdownProbeScenarioNames.join(', ')}',
      );
  }
}

/// 一份混合长回答的前半与后半；`mixed_burst` 与 `mixed_tail` 共用它。
({String head, String body}) _mixedAnswer() {
  final head = '## 条件概率与贝叶斯公式\n\n${_proseBlock(start: 0, count: 6)}';
  final body =
      '### 常用公式与使用条件\n\n${_formulaSection()}\n\n'
      '### 混合练习的检查表\n\n${_wideTable()}\n\n'
      '### 回到练习\n\n${_proseBlock(start: 6, count: 10)}';
  return (head: head, body: body);
}

String _proseBlock({required int start, required int count}) {
  final paragraphs = <String>[];
  for (var offset = 0; offset < count; offset++) {
    final index = start + offset;
    final paragraph = _prose[index % _prose.length];
    paragraphs.add(
      index < _prose.length ? paragraph : '完成一轮回顾后再看一个例子。$paragraph',
    );
  }
  return paragraphs.join('\n\n');
}

String _formulaSection() {
  const blocks = <String>[
    r'$$P(A \mid B) = \frac{P(A \cap B)}{P(B)}, \quad P(B) > 0$$',
    r'$$P(A) = \sum_{i=1}^{n} P(A \mid B_i) P(B_i)$$',
    r'$$P(B_i \mid A) = \frac{P(A \mid B_i) P(B_i)}{\sum_{j=1}^{n} P(A \mid B_j) P(B_j)}$$',
    r'$$\int_{0}^{1} x^{2}\,dx = \frac{1}{3}$$',
  ];
  const summary =
      r'当 $P(B)>0$ 时，条件概率的分母取 $P(B)$；全概率公式要求 $B_1,\dots,B_n$ 构成划分，后验概率的分母用 $P(A)$。';
  return '${blocks.join('\n\n')}\n\n$summary';
}

String _wideTable() {
  const header = <String>[
    '环节',
    '已知条件',
    '求解目标',
    '核心公式',
    '常见误区',
    '检查要点',
    '练习数量',
    '建议用时',
  ];
  const rows = <List<String>>[
    <String>[
      '识别条件',
      '事件 A、B 与样本空间',
      '条件概率',
      r'$P(A \mid B)$',
      '把两个事件对调',
      r'先写分母 $P(B)>0$',
      '2 道',
      '8 分钟',
    ],
    <String>[
      '求交事件',
      r'已知 $P(A \mid B)$ 与 $P(B)$',
      '联合概率',
      r'$P(A \cap B)=P(A \mid B)P(B)$',
      '把条件概率当成联合概率',
      '用乘法公式核对',
      '3 道',
      '10 分钟',
    ],
    <String>[
      '划分样本',
      r'$B_1,\dots,B_n$ 两两互斥',
      '全概率',
      r'$P(A)=\sum_{i=1}^{n}P(A \mid B_i)P(B_i)$',
      '遗漏某个划分',
      '核对划分概率之和为 1',
      '3 道',
      '12 分钟',
    ],
    <String>[
      '反推原因',
      '已知结果 A 已发生',
      '后验概率',
      r'$P(B_i \mid A)=\frac{P(A \mid B_i)P(B_i)}{P(A)}$',
      '把后验当成先验',
      '分母使用全概率',
      '3 道',
      '12 分钟',
    ],
    <String>[
      '判断独立',
      r'$P(A \cap B)=P(A)P(B)$',
      '是否独立',
      r'$P(A \mid B)=P(A)$',
      '把互斥当成独立',
      '按定义逐项验证',
      '2 道',
      '7 分钟',
    ],
    <String>[
      '检查互斥',
      'A 与 B 没有公共结果',
      '是否互斥',
      r'$P(A \cap B)=0$',
      '混用互斥与独立',
      '画集合图核对',
      '2 道',
      '6 分钟',
    ],
    <String>[
      '事件运算',
      '需要补集或并集',
      '概率化简',
      r'$P(A^c)=1-P(A)$',
      '忽略交集部分',
      '用德摩根律复核',
      '2 道',
      '8 分钟',
    ],
    <String>[
      '列表整理',
      '已知条件超过三项',
      '条件概率链',
      r'$P(A \cap B \mid C)$',
      '条件写错层级',
      '固定条件事件',
      '2 道',
      '10 分钟',
    ],
    <String>[
      '检查数值',
      '概率以分数给出',
      '最终数值',
      r'$0 \le P(A) \le 1$',
      '四舍五入过早',
      '保留分数到最后',
      '2 道',
      '5 分钟',
    ],
    <String>[
      '解释结果',
      '已经算出后验概率',
      '用一句话说明',
      r'$P(B_i \mid A)$ 的含义',
      '只报数字不解释',
      '回到原题事件名称',
      '2 道',
      '6 分钟',
    ],
    <String>[
      '综合练习',
      '四道混合题',
      '完整解答',
      '先分解再合并',
      '跳步导致符号错',
      '每步写出条件',
      '4 道',
      '20 分钟',
    ],
    <String>[
      '复盘错题',
      '标注错误原因',
      '避免同类错误',
      '记录易错条件',
      '只抄答案',
      '隔天再做一次',
      '3 道',
      '12 分钟',
    ],
  ];
  String row(List<String> cells) => '| ${cells.join(' | ')} |';
  return <String>[
    row(header),
    '| ${List<String>.filled(header.length, '---').join(' | ')} |',
    ...rows.map(row),
  ].join('\n');
}

const List<String> _prose = <String>[
  r'在概率论中，条件概率讨论的是已知一个事件发生后，另一个事件发生的可能性。设 A 与 B 是样本空间中的两个事件，并且 $P(B)>0$，那么在 B 发生的条件下 A 发生的条件概率记作 $P(A \mid B)$，它等于 A 与 B 同时发生的概率除以 B 发生的概率。理解这个定义的关键在于分清条件事件与目标事件：条件事件改变了我们观察的样本空间，目标事件仍然是需要度量的结果，所以分母取条件事件的概率，而不是两个事件概率的简单相除。',
  r'乘法公式来自条件概率定义的移项：当 $P(B)>0$ 时，$P(A \cap B)=P(A \mid B)P(B)$。这个式子的用途是把两个事件同时发生的概率拆成先发生一个事件、再在它的条件下发生另一个事件的两段。计算多个事件连续发生时，可以沿着发生顺序逐层写出条件概率；分子与分母中的事件必须使用同一层条件，否则得到的结果不具备概率意义。',
  r'如果一组事件 $B_1,B_2,\dots,B_n$ 两两互斥，并且它们的并集是整个样本空间，那么这组事件构成一个划分。对任意事件 A，全概率公式写作 $P(A)=\sum_{i=1}^{n}P(A \mid B_i)P(B_i)$。它的含义是先按划分把 A 拆成互不相交的若干部分，再分别计算每一部分的概率并相加。使用前应当检查两件事：这些事件是否两两互斥，它们合起来是否覆盖了所有可能的结果。',
  r'贝叶斯公式把条件的方向反过来。已经知道结果 A 发生，想要比较各个原因 $B_i$ 的可能性时，需要计算后验概率 $P(B_i \mid A)=\frac{P(A \mid B_i)P(B_i)}{P(A)}$，其中分母通常用全概率公式展开。先验概率反映在观察 A 之前对各个原因的判断，似然 $P(A \mid B_i)$ 反映每个原因产生结果 A 的能力，后验概率则把两者结合起来。只交换竖线两侧的字母会得到完全不同的量，所以读题时先写清楚哪个事件是条件。',
  r'解一道条件概率题可以从四步展开：先列出样本空间和主要事件，再辨认已知条件，然后把所求事件写成公式能够表示的形式，最后代入数据并检查概率是否落在零与一之间。如果题目给出的是文字信息，不妨先画出一张表，把事件、已知量、未知量和适用的公式分列出来。这样的整理能够减少漏用条件的情况，也方便在最后核对每个数字来自哪里。',
  r'常见的错误有三种。第一种是把 $P(A \mid B)$ 与 $P(B \mid A)$ 当成同一个量，它们的分母不同，含义也不同。第二种是看到两个事件没有交集就断言它们独立；互斥说明它们不能同时发生，独立说明一个事件的发生不改变另一个事件的概率，两者需要分别用定义检查。第三种是在计算中忽略某个条件事件概率为零的情况，面对这类边界时应当先确认公式的使用条件。',
  r'独立事件满足 $P(A \cap B)=P(A)P(B)$，在这个条件下 $P(A \mid B)=P(A)$ 与 $P(B \mid A)=P(B)$ 同时成立。需要区分独立与条件独立：在给定第三个事件 C 之后，A 与 B 可能表现出不同于原来的关系。做题时不能凭直觉认为两个事件互不影响，应当把题目给出的概率代入定义；如果没有足够的数据，就保留符号表达式，说明还需要哪些条件才能得到数值。',
  r'学习这部分内容时，计算练习和解释练习应当同时进行。算完一道题之后，可以合上笔记，用自己的话说明每个概率对应的事件，并检查分母是不是条件事件的概率。对于容易混淆的公式，可以各抄一遍带条件的版本，再在旁边写出一个具体的小例子。公式表适合放在手边查阅，真正帮助记忆的是能够独立完成一次完整的推导，并把结果带回原题核对。',
];

/// 一帧的原始耗时，单位均为微秒，来自 `FrameTiming` 的同名字段。
class StreamingMarkdownProbeFrame {
  const StreamingMarkdownProbeFrame({
    required this.buildUs,
    required this.rasterUs,
    required this.totalUs,
  });

  final int buildUs;
  final int rasterUs;
  final int totalUs;

  bool exceeds(int thresholdUs) =>
      buildUs > thresholdUs || rasterUs > thresholdUs || totalUs > thresholdUs;

  Map<String, Object?> toJson() => <String, Object?>{
    'build_us': buildUs,
    'raster_us': rasterUs,
    'total_us': totalUs,
  };
}

/// 汇总一组帧耗时。分位数采用最近秩法：取排序后第 `ceil(p/100 * n)` 个值。
///
/// 超预算计数一律使用严格大于：8.33ms 对应 8330us，16.67ms 对应 16670us。
/// `over_budget_frames` 里的 `any_metric` 统计 build、raster、total 任一超过
/// 阈值的帧；`build`、`raster`、`total` 三列分别是各自指标超过阈值的帧数。
Map<String, Object?> summarizeStreamingMarkdownProbeFrames(
  List<StreamingMarkdownProbeFrame> frames,
) {
  if (frames.isEmpty) {
    throw ArgumentError.value(frames, 'frames', '至少需要一帧才能汇总');
  }
  final build = frames.map((frame) => frame.buildUs).toList();
  final raster = frames.map((frame) => frame.rasterUs).toList();
  final total = frames.map((frame) => frame.totalUs).toList();
  Map<String, Object?> overBudget(int thresholdUs) => <String, Object?>{
    'threshold_us': thresholdUs,
    'build': build.where((value) => value > thresholdUs).length,
    'raster': raster.where((value) => value > thresholdUs).length,
    'total': total.where((value) => value > thresholdUs).length,
    'any_metric': frames.where((frame) => frame.exceeds(thresholdUs)).length,
  };
  return <String, Object?>{
    'frame_count': frames.length,
    'build': _summarizeChannel(build),
    'raster': _summarizeChannel(raster),
    'total': _summarizeChannel(total),
    'over_budget_frames': <String, Object?>{
      '8_33': overBudget(streamingMarkdownProbeBudgetUs),
      '16_67': overBudget(streamingMarkdownProbeReferenceBudgetUs),
    },
  };
}

Map<String, Object?> _summarizeChannel(List<int> values) {
  final sorted = <int>[...values]..sort();
  final sum = sorted.fold<int>(0, (total, value) => total + value);
  return <String, Object?>{
    'count': sorted.length,
    'min_us': sorted.first,
    'mean_us': _roundMicroseconds(sum / sorted.length),
    'p50_us': _nearestRank(sorted, 50),
    'p90_us': _nearestRank(sorted, 90),
    'p95_us': _nearestRank(sorted, 95),
    'p99_us': _nearestRank(sorted, 99),
    'max_us': sorted.last,
    'over_8_33': sorted
        .where((value) => value > streamingMarkdownProbeBudgetUs)
        .length,
    'over_16_67': sorted
        .where((value) => value > streamingMarkdownProbeReferenceBudgetUs)
        .length,
  };
}

double _roundMicroseconds(double microseconds) =>
    (microseconds * 1000).round() / 1000;

int _nearestRank(List<int> sorted, int percent) {
  final rank = (percent * sorted.length + 99) ~/ 100;
  final index = (rank - 1).clamp(0, sorted.length - 1);
  return sorted[index];
}

bool streamingMarkdownProbeFramesExceedBudget(
  List<StreamingMarkdownProbeFrame> frames, {
  int thresholdUs = streamingMarkdownProbeBudgetUs,
}) => frames.any((frame) => frame.exceeds(thresholdUs));

/// 按 ADR-0143 第 14 项的口径给出数据侧提示；是否关闭分支仍由人记录证据后决定。
Map<String, Object?> evaluateStreamingMarkdownProbeGate(
  Map<String, List<StreamingMarkdownProbeFrame>> framesByScenario,
) {
  final evaluated = streamingMarkdownProbeGateScenarios
      .where(framesByScenario.containsKey)
      .toList(growable: false);
  final complete = streamingMarkdownProbeGateScenarios.every(
    framesByScenario.containsKey,
  );
  final exceeds = evaluated.any(
    (name) => streamingMarkdownProbeFramesExceedBudget(framesByScenario[name]!),
  );
  final exceedsReference = evaluated.any(
    (name) => streamingMarkdownProbeFramesExceedBudget(
      framesByScenario[name]!,
      thresholdUs: streamingMarkdownProbeReferenceBudgetUs,
    ),
  );
  return <String, Object?>{
    'criterion': '任一帧的 build_us、raster_us 或 total_us 严格大于阈值即视为超预算',
    'evaluated_scenarios': evaluated,
    'gate_scenarios_complete': complete,
    'any_frame_exceeds_8_33': evaluated.isEmpty ? null : exceeds,
    'any_frame_exceeds_16_67': evaluated.isEmpty ? null : exceedsReference,
    'hint': evaluated.isEmpty
        ? 'not_evaluated_no_mixed_scenario'
        : exceeds
        ? 'exceeds_8_33_budget_consider_per_frame_budget_or_chunked_parse'
        : 'within_8_33_budget_record_evidence_and_close_optimization_branch',
  };
}
