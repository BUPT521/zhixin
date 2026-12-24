import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/vector/zvec_bridge.dart';

/// 字段与维度的非法输入要变成带状态码的 [ZvecBridgeException]，不能静默给空结果。
/// 首次加载与首次初始化的失败重试在各自独立的测试文件中验证。
///
/// 需要真实加载 zvec 0.9.0 的 C 库（`ZVEC_LIBRARY_PATH`），没有时跳过。
void main() {
  final reason = _skipReason();
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('zhixin-bridge-errors-');
  });

  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // 引擎还持有句柄时清不掉，留给系统临时目录。
    }
  });

  test('原生库路径按环境变量优先，空值交给平台约定', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final configured = Platform.environment['ZVEC_LIBRARY_PATH'];
    expect(ZvecBridge.resolveLibraryPath(), configured);
    // 空串表示“没有通过参数指定”，Windows 上退回到可执行文件旁边的约定路径；
    // 测试进程旁边没有这份库，因此得到空。
    expect(ZvecBridge.resolveLibraryPath(override: ''), isNull);
  });

  test('集合选项只在给定时生效，分词参数与 double 字段可以写入并读回', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    ZvecBridge.load();
    ZvecBridge.initialize(memoryLimitBytes: 256 * 1024 * 1024);

    // 只给写入缓冲、不指定 mmap：交给引擎默认值，集合照常可用。
    final collection = ZvecBridge.createCollection(
      p.join(root.path, 'mixed'),
      fields: const [
        ZvecFieldSpec(
          name: 'source_key',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.invert,
        ),
        ZvecFieldSpec(name: 'score', type: ZvecBridgeFieldType.double),
        ZvecFieldSpec(
          name: 'content',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.fts,
          tokenizer: 'jieba',
          ftsFilters: 'lowercase,ascii_folding',
          ftsParams: '{"cut_mode":"search"}',
        ),
      ],
      options: const ZvecCollectionOptions(maxBufferSize: 32 * 1024 * 1024),
    );
    addTearDown(collection.close);

    expect(
      collection.upsert([
        ZvecDocument(
          pk: 'm#0',
          fields: [
            ZvecFieldValue.string('source_key', 'm'),
            ZvecFieldValue.double('score', 0.75),
            ZvecFieldValue.string('content', '矩阵的秩'),
          ],
        ),
      ]),
      0,
    );

    final fetched = collection.fetch(
      const ['m#0'],
      outputFields: const ['score', 'content'],
    );
    expect(fetched.single.fields['score'], 0.75);
    expect(fetched.single.fields['content'], '矩阵的秩');
    expect(
      collection
          .searchText(
            field: 'content',
            matchString: '矩阵',
            topk: 5,
            outputFields: const ['source_key'],
          )
          .single
          .fields['source_key'],
      'm',
    );
  });

  test('字段名或维度写错时按状态码报出，不返回空结果', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    ZvecBridge.load();
    ZvecBridge.initialize(memoryLimitBytes: 256 * 1024 * 1024);

    final collection = ZvecBridge.createCollection(
      p.join(root.path, 'vector'),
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
      ],
    );
    addTearDown(collection.close);

    Matcher invalidArgument(String context) => throwsA(
      isA<ZvecBridgeException>()
          .having(
            (error) => error.status,
            'status',
            ZvecBridgeStatus.invalidArgument,
          )
          .having((error) => error.message, 'message', contains(context)),
    );

    // 写入：向量维度与集合不一致。
    expect(
      () => collection.upsert([
        ZvecDocument(
          pk: 'a#0',
          fields: [
            ZvecFieldValue.vector('embedding', Float32List.fromList([1, 0, 0])),
            ZvecFieldValue.string('source_key', 'a'),
          ],
        ),
      ]),
      invalidArgument('写入向量索引'),
    );
    // 写入：集合里没有这个字段。
    expect(
      () => collection.upsert([
        ZvecDocument(
          pk: 'b#0',
          fields: [ZvecFieldValue.string('unknown_field', 'x')],
        ),
      ]),
      invalidArgument('写入向量索引'),
    );
    // 向量检索：查询向量维度与索引不一致。
    expect(
      () => collection.searchVector(
        field: 'embedding',
        vector: Float32List.fromList([1, 0, 0]),
        topk: 3,
      ),
      invalidArgument('向量检索'),
    );
    // 关键词检索：字段不在集合里，不会退化成零命中。
    expect(
      () => collection.searchText(field: 'nope', matchString: '矩阵', topk: 3),
      invalidArgument('关键词检索'),
    );
    // 清理：输出字段写错时报错，不静默跳过删除。
    expect(
      () => collection.pruneSources(const {'a'}, field: 'nope'),
      throwsA(
        isA<ZvecBridgeException>().having(
          (error) => error.message,
          'message',
          contains('清理索引里过期的来源'),
        ),
      ),
    );
  });

  test('删除不存在的主键时说清哪一条没有删掉', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    ZvecBridge.load();
    ZvecBridge.initialize(memoryLimitBytes: 256 * 1024 * 1024);

    final collection = ZvecBridge.createCollection(
      p.join(root.path, 'delete'),
      fields: const [
        ZvecFieldSpec(
          name: 'source_key',
          type: ZvecBridgeFieldType.string,
          indexKind: ZvecBridgeIndexKind.invert,
        ),
      ],
    );
    addTearDown(collection.close);

    expect(
      () => collection.deleteDocs(const ['missing#0']),
      throwsA(
        isA<ZvecBridgeException>()
            .having((error) => error.status, 'status', ZvecBridgeStatus.error)
            .having(
              (error) => error.message,
              'message',
              allOf(contains('按主键删除索引条目'), contains('missing#0')),
            ),
      ),
    );
  });

  test('关闭引擎之后可以再初始化，进程级开关不锁死', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    ZvecBridge.load();
    ZvecBridge.initialize(memoryLimitBytes: 256 * 1024 * 1024);
    expect(ZvecBridge.isInitialized, isTrue);

    ZvecBridge.shutdown();
    expect(ZvecBridge.isInitialized, isFalse);

    ZvecBridge.initialize(memoryLimitBytes: 256 * 1024 * 1024);
    expect(ZvecBridge.isInitialized, isTrue);
  });
}

String? _skipReason() {
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  if (path == null || path.isEmpty) {
    return '没有设置 ZVEC_LIBRARY_PATH，跳过真实 zvec 的桥接层错误用例';
  }
  if (!File(path).existsSync()) {
    return 'ZVEC_LIBRARY_PATH 指向的文件不存在：$path';
  }
  return null;
}
