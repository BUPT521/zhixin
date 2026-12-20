import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/embedding_batch.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/domain/rules/embedding.dart';

import '../support/direct_vector_store.dart';
import '../support/memory_vector_index.dart';
import '../support/test_db.dart';

const _spec = EmbeddingModelSpec(
  id: 'batch-test-embed',
  dim: 4,
  provider: 'test',
);

List<({String hash, String text})> _jobs(int count) => [
  for (var index = 0; index < count; index++)
    (hash: 'h$index', text: 'x' * 320),
];

/// 生产刷新每页 880 个不含切点字符的正文会被切成 3 个 320 字符片段。
String _pageContent(int index) {
  const alphabet =
      '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';
  final buffer = StringBuffer();
  var state = index + 1;
  for (var at = 0; at < 880; at++) {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    buffer.write(alphabet[state % alphabet.length]);
  }
  return buffer.toString();
}

class _RecordingBatchClient extends EmbeddingClient {
  _RecordingBatchClient({
    this.delay = Duration.zero,
    this.failBatchCalls = 0,
    this.shortBatch = false,
    this.sourceDown = false,
  });

  @override
  final EmbeddingModelSpec spec = _spec;
  final Duration delay;
  int failBatchCalls;
  final bool shortBatch;
  final bool sourceDown;

  final List<int> batchSizes = [];
  final List<int> batchChars = [];
  final List<String> singleCalls = [];
  int batchCalls = 0;
  int active = 0;
  int maxActive = 0;

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    batchCalls++;
    batchSizes.add(texts.length);
    batchChars.add(texts.fold(0, (sum, text) => sum + text.length));
    active++;
    if (active > maxActive) maxActive = active;
    try {
      if (delay != Duration.zero) await Future<void>.delayed(delay);
      if (sourceDown) throw const EmbeddingSourceUnavailable('嵌入来源限流');
      if (failBatchCalls > 0) {
        failBatchCalls--;
        throw const EmbeddingUnavailable('批量请求被拒');
      }
      final count = shortBatch ? texts.length - 1 : texts.length;
      return [
        for (var index = 0; index < count; index++) [1.0, 0.0, 0.0, 0.0],
      ];
    } finally {
      active--;
    }
  }

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    singleCalls.add(text);
    return [1.0, 0.0, 0.0, 0.0];
  }
}

void main() {
  group('生产批量参数与分片边界', () {
    test('生产参数为 20 条、8000 字符、并发 4、两次批量尝试', () {
      const policy = EmbeddingBatchPolicy.production;
      expect(policy.maxItems, 20);
      expect(policy.maxChars, 8000);
      expect(policy.concurrency, 4);
      expect(policy.batchAttempts, 2);
    });

    test('20 条 320 字符片段同批，旧 4000 字符上限会提前切成 12 与 8', () {
      final jobs = List.filled(20, 'x' * 320);
      List<int> sizes(EmbeddingBatchPolicy policy) => [
        for (final batch in embeddingBatches(
          jobs,
          (text) => text,
          policy: policy,
        ))
          batch.length,
      ];
      expect(sizes(EmbeddingBatchPolicy.production), [20]);
      const oldCharLimit = EmbeddingBatchPolicy(
        maxItems: 20,
        maxChars: 4000,
        concurrency: 4,
        batchAttempts: 2,
      );
      expect(sizes(oldCharLimit), [12, 8]);
      expect(
        sizes(
          const EmbeddingBatchPolicy(
            maxItems: 10,
            maxChars: 4000,
            concurrency: 4,
            batchAttempts: 2,
          ),
        ),
        [10, 10],
      );
    });

    test('超过 20 条按 20 条切分并保留末尾余数', () {
      List<int> sizes(int count) => [
        for (final batch in embeddingBatches(
          List.filled(count, 'x' * 320),
          (text) => text,
        ))
          batch.length,
      ];
      expect(sizes(0), isEmpty);
      expect(sizes(1), [1]);
      expect(sizes(40), [20, 20]);
      expect(sizes(41), [20, 20, 1]);
    });

    test('字符上限先到时切分，恰好 8000 字符仍同批，超长单条单独成批', () {
      List<List<String>> split(List<String> jobs) =>
          embeddingBatches(jobs, (text) => text);
      expect(
        [
          for (final batch in split(['x' * 4000, 'y' * 4000, 'z']))
            batch.length,
        ],
        [2, 1],
      );
      expect(split(['x' * 4000, 'y' * 4000]).single.length, 2);
      expect(
        [for (final batch in split(List.filled(20, 'x' * 420))) batch.length],
        [19, 1],
      );
      expect(
        [
          for (final batch in split(['x' * 9000, 'a', 'b'])) batch.length,
        ],
        [1, 2],
      );
    });
  });

  group('批量执行', () {
    test('同时最多 4 个请求，100 个片段分成 5 批且全部拿到向量', () async {
      final client = _RecordingBatchClient(
        delay: const Duration(milliseconds: 5),
      );
      final result = await runEmbeddingBatches(
        embedder: client,
        missing: _jobs(100),
        writeCache: false,
        ensureCurrent: () {},
      );
      expect(client.batchCalls, 5);
      expect(client.batchSizes, everyElement(20));
      expect(client.maxActive, 4);
      expect(result.sourceDown, isNull);
      expect(result.vectors, hasLength(100));
    });

    test('批量两次失败后逐条回退，当前批为 12 次请求、候选批为 22 次请求', () async {
      final counts = <int, int>{};
      for (final policy in const [
        EmbeddingBatchPolicy(
          maxItems: 10,
          maxChars: 4000,
          concurrency: 4,
          batchAttempts: 2,
        ),
        EmbeddingBatchPolicy.production,
      ]) {
        final client = _RecordingBatchClient(failBatchCalls: 1000);
        final result = await runEmbeddingBatches(
          embedder: client,
          missing: _jobs(policy.maxItems),
          writeCache: false,
          ensureCurrent: () {},
          policy: policy,
        );
        expect(client.batchCalls, 2);
        expect(client.singleCalls, hasLength(policy.maxItems));
        expect(result.vectors, hasLength(policy.maxItems));
        counts[policy.maxItems] = client.batchCalls + client.singleCalls.length;
      }
      expect(counts, {10: 12, 20: 22});
    });

    test('第一次批量失败、第二次成功时不再逐条回退', () async {
      final client = _RecordingBatchClient(failBatchCalls: 1);
      final result = await runEmbeddingBatches(
        embedder: client,
        missing: _jobs(20),
        writeCache: false,
        ensureCurrent: () {},
      );
      expect(client.batchCalls, 2);
      expect(client.singleCalls, isEmpty);
      expect(result.vectors, hasLength(20));
    });

    test('批量响应少一条按失败处理，两次后逐条回退补齐', () async {
      final client = _RecordingBatchClient(shortBatch: true);
      final result = await runEmbeddingBatches(
        embedder: client,
        missing: _jobs(20),
        writeCache: false,
        ensureCurrent: () {},
      );
      expect(client.batchCalls, 2);
      expect(client.singleCalls, hasLength(20));
      expect(result.vectors, hasLength(20));
    });

    test('来源不可用不重试也不逐条回退', () async {
      final client = _RecordingBatchClient(sourceDown: true);
      final result = await runEmbeddingBatches(
        embedder: client,
        missing: _jobs(25),
        writeCache: false,
        ensureCurrent: () {},
        policy: const EmbeddingBatchPolicy(
          maxItems: 20,
          maxChars: 8000,
          concurrency: 1,
          batchAttempts: 2,
        ),
      );
      expect(client.batchCalls, 1);
      expect(client.singleCalls, isEmpty);
      expect(result.vectors, isEmpty);
      expect(result.sourceDown?.message, '嵌入来源限流');
    });
  });

  group('刷新接入', () {
    test('32 页 96 个 320 字符片段组成 5 批，20 条满批为 6400 字符，并发不超过 4', () async {
      final db = await openTestDb();
      final materials = MaterialRepository(db);
      final material = await materials.create(title: '批量边界');
      for (var index = 0; index < 32; index++) {
        await materials.addPage(
          materialId: material,
          pageNo: index + 1,
          content: _pageContent(index),
        );
      }
      final index = MemoryVectorIndex(_spec);
      final client = _RecordingBatchClient(
        delay: const Duration(milliseconds: 5),
      );
      final service = SearchIndexService(
        repository: EvidenceRepository(db),
        initialClient: client,
        indexPath: '',
        storeOpener: (_) async => DirectVectorStore(index),
      );
      addTearDown(() async {
        await service.close();
        index.close();
        await db.close();
      });

      final result = await service.refresh();
      expect(result.failed, 0);
      expect(result.embedded, 32);
      expect(client.batchSizes.toList()..sort(), [16, 20, 20, 20, 20]);
      expect(client.maxActive, 4);
      expect(client.batchChars, everyElement(greaterThan(4000)));
      expect(client.batchChars, everyElement(lessThanOrEqualTo(8000)));
      expect(index.sourceCount, 32);
    });

    test('批量被拒两次后刷新逐条回退，4 条来源都写入向量', () async {
      final db = await openTestDb();
      final materials = MaterialRepository(db);
      final material = await materials.create(title: '回退');
      for (var index = 0; index < 4; index++) {
        await materials.addPage(
          materialId: material,
          pageNo: index + 1,
          content: '第 $index 段短正文',
        );
      }
      final index = MemoryVectorIndex(_spec);
      final client = _RecordingBatchClient(failBatchCalls: 1000);
      final service = SearchIndexService(
        repository: EvidenceRepository(db),
        initialClient: client,
        indexPath: '',
        storeOpener: (_) async => DirectVectorStore(index),
      );
      addTearDown(() async {
        await service.close();
        index.close();
        await db.close();
      });

      final result = await service.refresh();
      expect(result.failed, 0);
      expect(result.embedded, 4);
      expect(client.batchCalls, 2);
      expect(client.singleCalls, hasLength(4));
      expect(index.sourceCount, 4);
    });
  });
}
