import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/vector/embedding_codec.dart';
import 'package:zhixin/data/vector/vector_store.dart';
import 'package:zhixin/data/vector/vector_store_isolate.dart';
import 'package:zhixin/domain/rules/embedding.dart';

const _spec = EmbeddingModelSpec(id: 'isolate-fail', dim: 4, provider: 'test');

const _locator = SemanticLocator(
  kind: 'message',
  sourceKey: 'message/msg-fail',
  conversationId: 'conv-1',
  messageId: 'msg-fail',
);

const _builtAt = '2026-11-16 10:00:00';

/// 没有设置库路径时返回跳过原因；zvec 实现打开索引需要本机 C 库。
String? _zvecSkipReason() {
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  if (path == null || path.trim().isEmpty) {
    return '没有设置 ZVEC_LIBRARY_PATH，跳过真实 zvec 的后台 isolate 用例';
  }
  if (!File(path).existsSync()) {
    return 'ZVEC_LIBRARY_PATH 指向的文件不存在：$path';
  }
  return null;
}

/// 后台 isolate 的失败处理：索引结构损坏时重建并把原因交回界面线程，单条
/// 操作失败时把错误交回等待方，句柄与后台线程都继续可用。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = _zvecSkipReason();
  if (skip != null) stdout.writeln(skip);

  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('zhixin-vec-fail-');
  });

  tearDown(() async {
    try {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } on FileSystemException {
      // 临时目录删不掉不影响测试结论。
    }
  });

  String indexPath() => '${directory.path}/vector_index';

  test('索引结构损坏重建时把原因交回界面线程', () async {
    final first = await IsolateVectorStore.open(path: indexPath(), spec: _spec);
    await first.replaceSource(
      locator: _locator,
      sourceVersion: 'v1',
      chunks: const ['熵是系统混乱程度的度量。'],
      hashes: [embeddingTextHash('熵是系统混乱程度的度量。')],
      vectors: const [
        [1, 0, 0, 0],
      ],
      createdAt: _builtAt,
    );
    expect(await first.entryCount(), 1);
    await first.close();

    // 删掉状态文件：无法确认模型与维度，下次打开按结构损坏重建。
    final stateFiles = Directory(indexPath())
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.json'))
        .toList();
    expect(stateFiles, hasLength(1));
    stateFiles.single.deleteSync();

    final reasons = <String>[];
    final rebuilt = await IsolateVectorStore.open(
      path: indexPath(),
      spec: _spec,
      onRebuild: reasons.add,
    );
    addTearDown(rebuilt.close);
    expect(reasons, hasLength(1));
    expect(reasons.single, contains('状态文件缺失或无法解析'));
    expect(await rebuilt.entryCount(), 0, reason: '重建后是一份空索引');
  }, skip: skip);

  test('后台线程执行失败时把错误交回等待方，句柄继续可用', () async {
    final store = await IsolateVectorStore.open(path: indexPath(), spec: _spec);
    addTearDown(store.close);

    // 片段数与向量数不一致：后台侧抛 ArgumentError，按失败回包交回等待方。
    await expectLater(
      store.replaceSource(
        locator: _locator,
        sourceVersion: 'v1',
        chunks: const ['片段一', '片段二'],
        hashes: [embeddingTextHash('片段一'), embeddingTextHash('片段二')],
        vectors: const [
          [1, 0, 0, 0],
        ],
        createdAt: _builtAt,
      ),
      throwsA(
        isA<VectorStoreFailure>().having(
          (error) => error.message,
          'message',
          contains('片段数与向量数不一致'),
        ),
      ),
    );
    expect(await store.entryCount(), 0, reason: '失败的写入没有落盘');
    expect(store.closed, isFalse);

    // 失败不结束后台线程：同一句柄随后仍能正常写入与检索。
    await store.replaceSource(
      locator: _locator,
      sourceVersion: 'v1',
      chunks: const ['熵增'],
      hashes: [embeddingTextHash('熵增')],
      vectors: const [
        [1, 0, 0, 0],
      ],
      createdAt: _builtAt,
    );
    expect(await store.entryCount(), 1);
    expect(await store.search(const [1, 0, 0, 0], k: 3), hasLength(1));
  }, skip: skip);
}
