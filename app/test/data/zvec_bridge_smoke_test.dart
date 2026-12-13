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
