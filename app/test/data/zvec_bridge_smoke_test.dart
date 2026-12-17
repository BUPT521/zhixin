import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/vector/zvec_bridge.dart';

/// 桥接层的冒烟用例：真实加载 zvec 0.9.0 的 C 库，跑通建表、写入、检索、
/// 取出与删除。没有本机库时跳过，原因写进跳过信息。
void main() {
  final reason = _skipReason();
  test('桥接层跑通文本与向量两条路径', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    ZvecBridge.load();
    expect(ZvecBridge.isAvailable, isTrue);
    expect(ZvecBridge.abiVersion, zvecBridgeAbiVersion);
    expect(zvecBridgeAbiVersion, 3);
    expect(ZvecBridge.version, contains('0.9'));
    ZvecBridge.initialize(memoryLimitBytes: 512 * 1024 * 1024);
    expect(ZvecBridge.isInitialized, isTrue);

    final root = Directory.systemTemp.createTempSync('zhixin-bridge-');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } on FileSystemException {
        // 清不掉时留给系统临时目录。
      }
    });

    final text = ZvecBridge.createCollection(
      '${root.path}/text',
      fields: const [
        ZvecFieldSpec(
          name: 'source_key',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.invert,
        ),
        ZvecFieldSpec(
          name: 'kind',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.invert,
        ),
        ZvecFieldSpec(
          name: 'content',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.fts,
          tokenizer: 'jieba',
        ),
        ZvecFieldSpec(name: 'source_version', type: ZvecBridgeFieldType.string),
        ZvecFieldSpec(name: 'chunk', type: ZvecBridgeFieldType.int64),
        ZvecFieldSpec(name: 'chunk_count', type: ZvecBridgeFieldType.int64),
      ],
    );
    addTearDown(text.close);

    final errors = text.upsert([
      ZvecDocument(
        pk: 'material:1#0',
        fields: [
          ZvecFieldValue.string('source_key', 'material:1'),
          ZvecFieldValue.string('kind', 'material_page'),
          ZvecFieldValue.string('content', '矩阵乘法要求内维相同，这是线性代数的基础。'),
          ZvecFieldValue.string('source_version', 'v1'),
          ZvecFieldValue.int64('chunk', 0),
          ZvecFieldValue.int64('chunk_count', 1),
        ],
      ),
      ZvecDocument(
        pk: 'message:2#0',
        fields: [
          ZvecFieldValue.string('source_key', 'message:2'),
          ZvecFieldValue.string('kind', 'message'),
          ZvecFieldValue.string('content', '今天练习了抛物线方程的求根公式。'),
          ZvecFieldValue.string('source_version', 'v1'),
          ZvecFieldValue.int64('chunk', 0),
          ZvecFieldValue.int64('chunk_count', 1),
        ],
      ),
    ]);
    expect(errors, 0);
    expect(text.docCount(), 2);

    final roundTrip = text.fetch(
      const ['material:1#0'],
      outputFields: const ['content'],
    );
    expect(roundTrip.first.fields['content'], '矩阵乘法要求内维相同，这是线性代数的基础。');

    final hits = text.searchText(
      field: 'content',
      matchString: '矩阵 乘法',
      topk: 5,
      outputFields: const ['source_key', 'chunk', 'content', 'source_version'],
    );
    expect(hits, isNotEmpty);
    expect(hits.first.fields['source_key'], 'material:1');
    expect(hits.first.fields['content'], contains('矩阵'));
    expect(hits.first.score, greaterThan(0));

    final fetched = text.fetch(
      const ['material:1#0', 'missing#0'],
      outputFields: const ['source_key', 'chunk_count', 'content'],
    );
    expect(fetched, hasLength(1));
    expect(fetched.first.fields['chunk_count'], 1);
    expect(fetched.first.fields['content'], '矩阵乘法要求内维相同，这是线性代数的基础。');

    // 空串按零字节写入，读回来仍是空串：末尾的 NUL 不算正文，也不能被当成截断。
    expect(
      text.upsert([
        ZvecDocument(
          pk: 'empty#0',
          fields: [
            ZvecFieldValue.string('source_key', 'empty'),
            ZvecFieldValue.string('kind', 'message'),
            ZvecFieldValue.string('content', ''),
            ZvecFieldValue.string('source_version', 'v1'),
            ZvecFieldValue.int64('chunk', 0),
            ZvecFieldValue.int64('chunk_count', 1),
          ],
        ),
      ]),
      0,
    );
    final emptyRow = text.fetch(
      const ['empty#0'],
      outputFields: const ['content'],
    );
    expect(emptyRow.single.fields['content'], '');
    text.deleteByFilter("source_key = 'empty'");

    text.deleteByFilter("source_key = 'message:2'");
    expect(text.docCount(), 1);

    // 清理走文档迭代器：只保留一部分来源时，其余来源的条目按主键删除。
    final pruned = text.pruneSources({'material:1'}, field: 'source_key');
    expect(pruned, 0); // message:2 已经在上一行按过滤条件删掉。
    expect(text.docCount(), 1);

    final vector = ZvecBridge.createCollection(
      '${root.path}/vector',
      fields: const [
        ZvecFieldSpec(
          name: 'embedding',
          type: ZvecBridgeFieldType.vector,
          dimension: 4,
          indexKind: ZvecBridgeIndexKind.flat,
          metric: ZvecBridgeMetric.cosine,
        ),
        ZvecFieldSpec(
          name: 'source_key',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.invert,
        ),
        ZvecFieldSpec(name: 'chunk', type: ZvecBridgeFieldType.int64),
      ],
    );
    addTearDown(vector.close);
    final written = vector.upsert([
      ZvecDocument(
        pk: 'a#0',
        fields: [
          ZvecFieldValue.vector(
            'embedding',
            Float32List.fromList([1, 0, 0, 0]),
          ),
          ZvecFieldValue.string('source_key', 'a'),
          ZvecFieldValue.int64('chunk', 0),
        ],
      ),
      ZvecDocument(
        pk: 'b#0',
        fields: [
          ZvecFieldValue.vector(
            'embedding',
            Float32List.fromList([0, 1, 0, 0]),
          ),
          ZvecFieldValue.string('source_key', 'b'),
          ZvecFieldValue.int64('chunk', 0),
        ],
      ),
    ]);
    expect(written, 0);
    final found = vector.searchVector(
      field: 'embedding',
      vector: Float32List.fromList([1, 0, 0, 0]),
      topk: 2,
      filter: "source_key != 'nothing'",
      outputFields: const ['source_key', 'chunk'],
    );
    expect(found, hasLength(2));
    expect(found.first.fields['source_key'], 'a');

    // 向量 collection 也走同一条清理路径：只留 a，按主键删掉 b#0。
    expect(vector.pruneSources({'a'}, field: 'source_key'), 1);
    expect(vector.docCount(), 1);
  });

  test('打开集合时核对全文分词管道与可空性', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    ZvecBridge.load();
    ZvecBridge.initialize(memoryLimitBytes: 512 * 1024 * 1024);
    final root = Directory.systemTemp.createTempSync('zhixin-bridge-schema-');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } on FileSystemException {
        // 清不掉时留给系统临时目录。
      }
    });

    // 建出来的集合只挂 lowercase 过滤器，material_id 不可空。
    final created = ZvecBridge.createCollection(
      '${root.path}/text',
      fields: const [
        ZvecFieldSpec(
          name: 'content',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.fts,
          tokenizer: 'jieba',
          ftsFilters: 'lowercase',
        ),
        ZvecFieldSpec(
          name: 'material_id',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.invert,
        ),
      ],
    );
    created.close();

    // 期望的词元过滤器多一项：打开阶段就该失败，不能等到检索时才暴露。
    expect(
      () => ZvecBridge.openCollection(
        '${root.path}/text',
        expectedFields: const [
          ZvecFieldSpec(
            name: 'content',
            type: ZvecBridgeFieldType.string,
            indexKind: ZvecBridgeIndexKind.fts,
            tokenizer: 'jieba',
            ftsFilters: 'lowercase,ascii_folding',
          ),
          ZvecFieldSpec(
            name: 'material_id',
            type: ZvecBridgeFieldType.string,
            indexKind: ZvecBridgeIndexKind.invert,
          ),
        ],
      ),
      throwsA(isA<ZvecBridgeException>()),
    );

    // 分词管道一致、可空性不一致：同样按结构不符报出。
    expect(
      () => ZvecBridge.openCollection(
        '${root.path}/text',
        expectedFields: const [
          ZvecFieldSpec(
            name: 'content',
            type: ZvecBridgeFieldType.string,
            indexKind: ZvecBridgeIndexKind.fts,
            tokenizer: 'jieba',
            ftsFilters: 'lowercase',
          ),
          ZvecFieldSpec(
            name: 'material_id',
            type: ZvecBridgeFieldType.string,
            indexKind: ZvecBridgeIndexKind.invert,
            nullable: true,
          ),
        ],
      ),
      throwsA(isA<ZvecBridgeException>()),
    );

    // 与期望完全一致时可以打开。
    final reopened = ZvecBridge.openCollection(
      '${root.path}/text',
      expectedFields: const [
        ZvecFieldSpec(
          name: 'content',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.fts,
          tokenizer: 'jieba',
          ftsFilters: 'lowercase',
        ),
        ZvecFieldSpec(
          name: 'material_id',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.invert,
        ),
      ],
    );
    reopened.close();
  });

  test('混合查询通过原生 MultiQuery 按 RRF 融合全文与向量两路', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    ZvecBridge.load();
    expect(ZvecBridge.abiVersion, zvecBridgeAbiVersion);
    ZvecBridge.initialize(memoryLimitBytes: 512 * 1024 * 1024);
    final root = Directory.systemTemp.createTempSync('zhixin-bridge-hybrid-');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } on FileSystemException {
        // 清不掉时留给系统临时目录。
      }
    });

    final mixed = ZvecBridge.createCollection(
      '${root.path}/mixed',
      fields: const [
        ZvecFieldSpec(
          name: 'embedding',
          type: ZvecBridgeFieldType.vector,
          dimension: 4,
          indexKind: ZvecBridgeIndexKind.flat,
          metric: ZvecBridgeMetric.cosine,
          nullable: true,
        ),
        ZvecFieldSpec(
          name: 'source_key',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.invert,
        ),
        ZvecFieldSpec(
          name: 'content',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.fts,
          tokenizer: 'jieba',
          ftsFilters: 'lowercase,ascii_folding',
        ),
        ZvecFieldSpec(name: 'source_version', type: ZvecBridgeFieldType.string),
        ZvecFieldSpec(name: 'chunk', type: ZvecBridgeFieldType.int64),
      ],
    );
    addTearDown(mixed.close);

    ZvecDocument doc(
      String pk,
      String sourceKey,
      String content, {
      List<double>? vector,
    }) => ZvecDocument(
      pk: pk,
      fields: [
        if (vector == null)
          ZvecFieldValue.nullField(
            'embedding',
            type: ZvecBridgeFieldType.vector,
          )
        else
          ZvecFieldValue.vector('embedding', Float32List.fromList(vector)),
        ZvecFieldValue.string('source_key', sourceKey),
        ZvecFieldValue.string('content', content),
        ZvecFieldValue.string('source_version', 'v1'),
        ZvecFieldValue.int64('chunk', 0),
      ],
    );

    expect(
      mixed.upsert([
        // 全文一路：a（矩阵 3 次）在 d（2 次）与 b（1 次）前；
        // 向量一路：b 最近，a 最远；d 只写正文、没有向量。
        doc('a#0', 'a', '矩阵 矩阵 矩阵 的秩', vector: const [0, 1, 0, 0]),
        doc('b#0', 'b', '矩阵 的线性变换', vector: const [1, 0, 0, 0]),
        doc('d#0', 'd', '矩阵 矩阵 的应用'),
      ]),
      0,
    );

    const fields = ['source_key', 'chunk', 'source_version'];
    List<ZvecBridgeHit> hybrid({
      required String text,
      required List<double> vector,
      int topk = 10,
      int rankConstant = 60,
      String? filter,
    }) => mixed.searchHybrid(
      textField: 'content',
      matchString: text,
      vectorField: 'embedding',
      vector: Float32List.fromList(vector),
      topk: topk,
      rankConstant: rankConstant,
      filter: filter,
      outputFields: fields,
    );
    List<String> keys(List<ZvecBridgeHit> hits) => [
      for (final hit in hits) hit.fields['source_key'] as String,
    ];

    // 两路一起：a 全文第 1 + 向量第 2，b 全文第 3 + 向量第 1，d 只有全文
    // 第 2。没有向量的 d 照常进入结果，分数仍按两路名次求和。
    final both = hybrid(text: '矩阵', vector: const [1, 0, 0, 0]);
    expect(keys(both), ['a', 'b', 'd']);
    expect(both[0].score, closeTo(1 / 61 + 1 / 62, 1e-6));
    expect(both[1].score, closeTo(1 / 63 + 1 / 61, 1e-6));
    expect(both[2].score, closeTo(1 / 62, 1e-6));
    expect(both[0].pk, 'a#0');
    expect(both[0].fields['chunk'], 0);
    expect(both[0].fields['source_version'], 'v1');

    // 空文本只走向量一路：分数 1/(60+名次+1)。
    final vectorOnly = hybrid(text: '', vector: const [1, 0, 0, 0]);
    expect(keys(vectorOnly), ['b', 'a']);
    expect(vectorOnly[0].score, closeTo(1 / 61, 1e-6));
    expect(vectorOnly[1].score, closeTo(1 / 62, 1e-6));

    // 空向量只走全文一路：没有向量的 d 仍在 b 前。
    final textOnly = hybrid(text: '矩阵', vector: const []);
    expect(keys(textOnly), ['a', 'd', 'b']);
    expect(textOnly[0].score, closeTo(1 / 61, 1e-6));
    expect(textOnly[2].score, closeTo(1 / 63, 1e-6));

    // 两路都为空：空数组。
    expect(hybrid(text: '', vector: const []), isEmpty);

    // 全文有查询串但一路零命中：只剩向量一路，不报错。
    final noText = hybrid(text: '拓扑', vector: const [1, 0, 0, 0]);
    expect(keys(noText), ['b', 'a']);
    expect(noText[0].score, closeTo(1 / 61, 1e-6));

    // 预过滤接在 MultiQuery 上，两路都生效：b 被过滤掉，d 仍由全文一路回来。
    final filtered = hybrid(
      text: '矩阵',
      vector: const [1, 0, 0, 0],
      filter: "source_key in ('a', 'd')",
    );
    expect(keys(filtered), ['a', 'd']);
    expect(filtered[0].score, closeTo(1 / 61 + 1 / 61, 1e-6));
    expect(filtered[1].score, closeTo(1 / 62, 1e-6));

    // RRF 常数从参数透传：同一组候选换成 10 之后按 1/(10+名次+1) 算。
    final custom = hybrid(
      text: '矩阵',
      vector: const [1, 0, 0, 0],
      rankConstant: 10,
    );
    expect(keys(custom), ['a', 'b', 'd']);
    expect(custom[0].score, closeTo(1 / 11 + 1 / 12, 1e-5));
    expect(custom[1].score, closeTo(1 / 13 + 1 / 11, 1e-5));
    expect(custom[2].score, closeTo(1 / 12, 1e-5));

    // 参数不合法与引擎报错都要交回带状态码的异常，而不是静默给空结果。
    expect(
      () => hybrid(text: '矩阵', vector: const [1, 0, 0, 0], topk: 0),
      throwsA(isA<ZvecBridgeException>()),
    );
    expect(
      () => hybrid(text: '矩阵', vector: const [1, 0, 0, 0], rankConstant: -1),
      throwsA(isA<ZvecBridgeException>()),
    );
    expect(
      () => hybrid(
        text: '矩阵',
        vector: const [1, 0, 0, 0],
        filter: 'source_key = ',
      ),
      throwsA(isA<ZvecBridgeException>()),
    );
    expect(
      () => hybrid(text: '矩阵', vector: const [1, 0, 0]),
      throwsA(isA<ZvecBridgeException>()),
    );
  });
}

String? _skipReason() {
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  if (path == null || path.isEmpty) {
    return '没有设置 ZVEC_LIBRARY_PATH，跳过真实 zvec 的桥接层用例';
  }
  if (!File(path).existsSync()) {
    return 'ZVEC_LIBRARY_PATH 指向的文件不存在：$path';
  }
  return null;
}
