import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/vector_store.dart';
import 'package:zhixin/data/vector/zvec_vector_index.dart';
import 'package:zhixin/domain/rules/embedding.dart';

/// zvec 索引的元数据、参数校验与引擎报错：这些分支把“调用方写错参数”和“引擎拒绝
/// 这一批数据”转成明确的异常，而不是让索引静默少数据。
///
/// 需要真实加载 zvec 0.9.0 的 C 库（`ZVEC_LIBRARY_PATH`），没有时跳过。
void main() {
  final reason = _skipReason();
  const spec = EmbeddingModelSpec(id: 'test-model', dim: 4, provider: 'local');
  const createdAt = '2026-12-22T00:00:00.000Z';
  const locator = SemanticLocator(
    kind: 'material_page',
    sourceKey: 'material_page/page-1',
  );

  late Directory root;
  final opened = <ZvecVectorIndex>[];

  setUp(() {
    root = Directory.systemTemp.createTempSync('zhixin-zvec-index-state-');
  });

  tearDown(() {
    for (final index in opened) {
      index.close();
    }
    opened.clear();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // 引擎还持有句柄时清不掉，留给系统临时目录。
    }
  });

  ZvecVectorIndex openIndex() {
    final index = ZvecVectorIndex.open(rootPath: root.path, spec: spec);
    opened.add(index);
    return index;
  }

  test('元数据按键写入状态文件，来源戳表解析不了时按清空处理', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final index = openIndex();

    index.setMeta('built_at', '2026-12-22T10:00:00.000Z');
    index.setMeta('source_count', '12');
    index.setMeta('share_signature', 'share:material-1');
    expect(index.meta('built_at'), '2026-12-22T10:00:00.000Z');
    expect(index.meta('source_count'), '12');
    expect(index.sourceCount, 12);
    expect(index.meta('share_signature'), 'share:material-1');

    // 来源戳表是 JSON 对象串；坏内容按清空处理，不让一份损坏的加速表挡住索引。
    index.setMeta('source_stamps', '{"material_page/page-1":"v3"}');
    expect(index.meta('source_stamps'), '{"material_page/page-1":"v3"}');
    index.setMeta('source_stamps', '不是 JSON');
    expect(index.meta('source_stamps'), isNull);
    index.setMeta('source_stamps', '[]');
    expect(index.meta('source_stamps'), isNull);

    // 元数据只写状态文件，关闭重开之后仍在。
    index.setMeta('source_stamps', '{"material_page/page-1":"v4"}');
    index.close();
    final reopened = openIndex();
    expect(reopened.meta('built_at'), '2026-12-22T10:00:00.000Z');
    expect(reopened.sourceCount, 12);
    expect(reopened.meta('source_stamps'), '{"material_page/page-1":"v4"}');
  });

  test('片段数与向量数不一致时按参数错误报出，索引保持为空', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final index = openIndex();

    expect(
      () => index.replaceSource(
        locator: locator,
        sourceVersion: 'v1',
        chunks: const ['第一段', '第二段'],
        hashes: const ['hash-1'],
        vectors: const [
          [1, 0, 0, 0],
        ],
        previousChunks: 0,
        createdAt: createdAt,
      ),
      throwsArgumentError,
    );
    expect(
      () => index.writeSources([
        VectorSourceWrite(
          locator: locator,
          sourceVersion: 'v1',
          previousChunks: 0,
          createdAt: createdAt,
          chunks: const ['第一段', '第二段'],
          hashes: const ['hash-1'],
          vectors: [
            Float32List.fromList([1, 0, 0, 0]),
          ],
        ),
      ]),
      throwsArgumentError,
    );
    expect(index.entryCount, 0);
  });

  test('来源键带不允许的字符时按参数错误报出', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final index = openIndex();

    // 来源键会拼进过滤表达式：引号、空格与反斜杠不允许出现。
    expect(
      () => index.replaceSource(
        locator: const SemanticLocator(
          kind: 'material_page',
          sourceKey: 'material_page/bad key',
        ),
        sourceVersion: 'v1',
        chunks: const ['正文'],
        previousChunks: 0,
        createdAt: createdAt,
      ),
      throwsArgumentError,
    );
    expect(index.entryCount, 0);
  });

  test('写入维度与索引不一致时整批失败，索引随后仍可正常写入', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final index = openIndex();

    expect(
      () => index.replaceSource(
        locator: locator,
        sourceVersion: 'v1',
        chunks: const ['正文'],
        hashes: const ['hash-1'],
        vectors: const [
          [1, 0, 0],
        ],
        previousChunks: 0,
        createdAt: createdAt,
      ),
      throwsA(
        isA<VectorStoreFailure>().having(
          (error) => error.message,
          'message',
          contains('写入向量索引失败'),
        ),
      ),
    );
    expect(index.entryCount, 0, reason: '整批失败时不留半条数据');

    index.replaceSource(
      locator: locator,
      sourceVersion: 'v2',
      chunks: const ['正文'],
      hashes: const ['hash-1'],
      vectors: const [
        [1, 0, 0, 0],
      ],
      previousChunks: 0,
      createdAt: createdAt,
    );
    expect(index.entryCount, 1);
  });

  test('查询向量维度与索引不一致时报检索失败', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final index = openIndex();
    index.replaceSource(
      locator: locator,
      sourceVersion: 'v1',
      chunks: const ['正文'],
      hashes: const ['hash-1'],
      vectors: const [
        [1, 0, 0, 0],
      ],
      previousChunks: 0,
      createdAt: createdAt,
    );

    expect(
      () => index.search(const [1, 0, 0]),
      throwsA(
        isA<VectorStoreFailure>().having(
          (error) => error.message,
          'message',
          contains('向量检索失败'),
        ),
      ),
    );
    expect(index.search(const [1, 0, 0, 0]), hasLength(1));
  });

  test('状态文件的位置被目录占住时重建索引，写状态失败给出说明', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final index = openIndex();
    final statePath = index.statePath;
    index.close();

    // 状态文件读不出来，旧 collection 按结构损坏隔离重建；重建之后新状态写不进
    // 这个位置，要当成明确的失败报出来，而不是拿到一份状态未知的索引。
    File(statePath).deleteSync();
    Directory(statePath).createSync(recursive: true);

    expect(
      () => ZvecVectorIndex.open(rootPath: root.path, spec: spec),
      throwsA(
        isA<VectorStoreFailure>().having(
          (error) => error.message,
          'message',
          contains('无法写入向量索引状态'),
        ),
      ),
    );
  });
}

String? _skipReason() {
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  if (path == null || path.isEmpty) {
    return '没有设置 ZVEC_LIBRARY_PATH，跳过真实 zvec 的索引状态用例';
  }
  if (!File(path).existsSync()) {
    return 'ZVEC_LIBRARY_PATH 指向的文件不存在：$path';
  }
  return null;
}
