import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/application/search_index_fusion.dart';
import 'package:zhixin/data/vector/embedding_codec.dart';

import '../support/memory_vector_index.dart';

import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/vector_store.dart';
import 'package:zhixin/data/vector/zvec_bridge.dart';
import 'package:zhixin/data/vector/zvec_vector_index.dart';
import 'package:zhixin/domain/rules/embedding.dart';

/// 语义索引的契约测试：同一组用例分别跑内存实现与 zvec 实现。
///
/// 用例范围见 ADR-0022 实施方案第 8 节。内存实现是服务层测试的替身，zvec 实现
/// 是运行时真正使用的索引；两者对同一个调用序列必须给出相同的可观察结果
/// （条数、来源状态、检索来源集合、统计），服务层才不需要区分引擎。
///
/// 关键词与向量拆成两个 collection（ADR-0030 决定第 4 条）：文本 collection
/// 用 [textOnlyModelSpec] 打开，只接受正文、提供 [VectorIndex.searchText]；
/// 向量 collection 用嵌入来源的 spec 打开，只接受向量与文本哈希、提供
/// [VectorIndex.search]。写入辅助函数同时给两套参数，各实现取自己那一组。
///
/// zvec 实现需要本机 C 库：设置 `ZVEC_LIBRARY_PATH` 指向 `zvec_c_api.dll`
/// （Linux 为 `libzvec_c_api.so`），库文件只依赖系统库，不需要再改 `PATH`；
/// 没有设置时 zvec 两组整体跳过，并打印原因。
const _spec = EmbeddingModelSpec(
  id: 'contract-embed',
  dim: 4,
  provider: 'test',
);

const _specB = EmbeddingModelSpec(
  id: 'contract-embed-b',
  dim: 8,
  provider: 'test',
);

const _createdAt = '2026-11-16 10:00:00';
const _builtAt = '2026-11-16 10:05:00';

const _pageA = SemanticLocator(
  kind: 'material_page',
  sourceKey: 'material_page:mat-a:1',
  materialId: 'mat-a',
  pageNo: 1,
);

const _pageB = SemanticLocator(
  kind: 'material_page',
  sourceKey: 'material_page:mat-b:1',
  materialId: 'mat-b',
  pageNo: 1,
);

const _message = SemanticLocator(
  kind: 'message',
  sourceKey: 'message:msg-1',
  conversationId: 'conv-1',
  messageId: 'msg-1',
);

const _attempt = SemanticLocator(
  kind: 'answer',
  sourceKey: 'attempt:att-1',
  conversationId: 'conv-2',
  attemptId: 'att-1',
);

final _unitVector = [1.0, 0.0, 0.0, 0.0];

/// 没有设置库路径时返回跳过原因；设置了但文件不存在也跳过，提示路径写错。
String? _zvecSkipReason() {
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  if (path == null || path.trim().isEmpty) {
    return '没有设置 ZVEC_LIBRARY_PATH，跳过 zvec 索引实现；'
        '本机用 tool/fetch_zvec.dart 下载后指向它打印的 zvec_c_api.dll 路径';
  }
  if (!File(path).existsSync()) {
    return 'ZVEC_LIBRARY_PATH 指向的文件不存在：$path';
  }
  return null;
}

/// 写入一个来源的片段；与 `SearchIndexService` 的调用方式一致。
///
/// 文本 collection 取 [chunks]，向量 collection 取按正文算出的哈希与
/// [vectors]，一次调用同时覆盖两套参数。
void _replace(
  VectorIndex index,
  SemanticLocator locator, {
  required String version,
  required List<String> chunks,
  required List<List<double>> vectors,
}) {
  index.replaceSource(
    locator: locator,
    sourceVersion: version,
    chunks: chunks,
    hashes: [for (final chunk in chunks) embeddingTextHash(chunk)],
    vectors: vectors,
    createdAt: _createdAt,
  );
}

/// 检索结果的来源集合；片段也计入，覆盖与缩短片段之后能看出残留。
Set<String> _identities(List<StoredVector> matches) => {
  for (final match in matches) '${match.sourceKey}#${match.chunk}',
};

/// 有序的命中标识；融合顺序本身就是要核对的结果，不能按集合比较。
List<String> _orderedIdentities(List<StoredVector> matches) => [
  for (final match in matches) '${match.sourceKey}#${match.chunk}',
];

/// 在同一个索引上分别发起全文与向量查询，再用应用层的 `fuseCandidates`
/// 融合。混合检索的候选集合、顺序与分数都应当与它一致；某一路没有载荷时
/// 不调用对应查询，避免空向量触发维度校验。
List<StoredVector> _fusedRoutes(
  VectorIndex index,
  String text,
  List<double> query, {
  required int k,
  VectorPrefilter? prefilter,
}) => fuseCandidates([
  if (text.trim().isNotEmpty)
    index.searchText(text, k: k, prefilter: prefilter, includeContent: false),
  if (query.isNotEmpty) index.search(query, k: k, prefilter: prefilter),
]);

String _shortHash(EmbeddingModelSpec spec) =>
    sha256.convert(utf8.encode(spec.indexKey)).toString().substring(0, 16);

String _collectionPath(Directory root, EmbeddingModelSpec spec) =>
    p.join(root.path, _shortHash(spec));

String _statePath(Directory root, EmbeddingModelSpec spec) =>
    p.join(root.path, '${_shortHash(spec)}.json');

/// 通用契约：内存实现与 zvec 实现都要满足。
///
/// [open] 收到一个已经存在的空目录，返回打开后的索引；实现可以忽略这个目录。
/// [openTextOnly] 按纯文本索引打开同一个目录，给出时补一条只走关键词的用例。
/// [supportsFilter] 为假时，预过滤用例只要求结果集合包含范围允许的来源
/// （预过滤可以更宽），为真时要求两者相等。
void runVectorIndexContract(
  String label,
  VectorIndex Function(Directory dir) open, {
  VectorIndex Function(Directory dir)? openTextOnly,
  bool supportsFilter = true,
  String? skip,
}) {
  group(label, () {
    late Directory root;
    VectorIndex? index;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('zhixin-vec-contract-');
    });

    tearDown(() async {
      try {
        index?.close();
      } on Object {
        // 用例中途已经关闭或已经失败，收尾不再报错。
      }
      index = null;
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录删不掉不影响测试结论。
      }
    });

    VectorIndex openIndex() => index = open(root);

    test('写入、覆盖与缩短片段', () {
      final index = openIndex();
      expect(index.spec.indexKey, _spec.indexKey);
      expect(index.entryCount, 0);

      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0', '甲-1'],
        vectors: const [
          [1, 0, 0, 0],
          [0, 1, 0, 0],
        ],
      );
      expect(index.entryCount, 2);

      final first = index.search(_unitVector, k: 10);
      expect(_identities(first), {
        '${_pageA.sourceKey}#0',
        '${_pageA.sourceKey}#1',
      });
      // 向量 collection 不存正文，检索结果只带来源、片段号与版本；定位由来源键
      // 还原，不再单独存一份 JSON。
      expect(first.first.content, isEmpty);
      expect(first.first.sourceVersion, 'v1');
      expect(first.first.chunk, 0);
      expect(first.first.distance, lessThan(0.001));
      expect(first.first.locator?.sourceKey, _pageA.sourceKey);

      final indexed = index.indexedSources([
        _pageA.sourceKey,
        'material_page:missing:1',
      ]);
      expect(indexed.keys, [_pageA.sourceKey]);
      expect(indexed[_pageA.sourceKey]!.sourceVersion, 'v1');
      expect(indexed[_pageA.sourceKey]!.chunks, 2);

      // 同一个来源写入更少的片段：旧的多余片段必须被删掉。
      _replace(
        index,
        _pageA,
        version: 'v2',
        chunks: const ['乙-0'],
        vectors: const [
          [0, 1, 0, 0],
        ],
      );
      expect(index.entryCount, 1);
      final second = index.search(const [0, 1, 0, 0], k: 10);
      expect(second, hasLength(1));
      expect(second.single.content, isEmpty);
      expect(second.single.sourceVersion, 'v2');
      expect(second.single.chunk, 0);
      expect(
        index.indexedSources([_pageA.sourceKey])[_pageA.sourceKey]!.chunks,
        1,
      );
    }, skip: skip);

    test('窗口批量写入合并提交，缩减的旧片段按主键删除', () {
      final index = openIndex();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0', '甲-1', '甲-2'],
        vectors: const [
          [1, 0, 0, 0],
          [0, 1, 0, 0],
          [0, 0, 1, 0],
        ],
      );
      expect(index.entryCount, 3);

      // 一个窗口里两条来源：pageA 缩减到一段，pageB 是新来源的两段。
      final deleted = index.writeSources([
        VectorSourceWrite(
          locator: _pageA,
          sourceVersion: 'v2',
          previousChunks: 3,
          createdAt: _createdAt,
          chunks: const ['甲-新'],
          hashes: [embeddingTextHash('甲-新')],
          vectors: [
            normalizeVectorF32(const [0.5, 0.5, 0, 0]),
          ],
        ),
        VectorSourceWrite(
          locator: _pageB,
          sourceVersion: 'v1',
          previousChunks: 0,
          createdAt: _createdAt,
          chunks: const ['乙-0', '乙-1'],
          hashes: [embeddingTextHash('乙-0'), embeddingTextHash('乙-1')],
          vectors: [
            normalizeVectorF32(const [0, 0, 1, 0]),
            normalizeVectorF32(const [0, 0, 0, 1]),
          ],
        ),
      ]);

      expect(deleted, 2);
      expect(index.entryCount, 3);
      expect(_identities(index.search(_unitVector, k: 10)), {
        '${_pageA.sourceKey}#0',
        '${_pageB.sourceKey}#0',
        '${_pageB.sourceKey}#1',
      });
      final indexed = index.indexedSources([
        _pageA.sourceKey,
        _pageB.sourceKey,
      ]);
      expect(indexed[_pageA.sourceKey]!.sourceVersion, 'v2');
      expect(indexed[_pageA.sourceKey]!.chunks, 1);
      expect(indexed[_pageB.sourceKey]!.sourceVersion, 'v1');
      expect(indexed[_pageB.sourceKey]!.chunks, 2);
    }, skip: skip);

    test('片段清空即删除来源', () {
      final index = openIndex();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0', '甲-1'],
        vectors: const [
          [1, 0, 0, 0],
          [0, 1, 0, 0],
        ],
      );
      _replace(
        index,
        _pageB,
        version: 'v1',
        chunks: const ['乙-0'],
        vectors: const [
          [0.8, 0.2, 0, 0],
        ],
      );
      expect(index.entryCount, 3);

      _replace(
        index,
        _pageA,
        version: 'v2',
        chunks: const [],
        vectors: const [],
      );
      expect(index.entryCount, 1);
      expect(index.indexedSources([_pageA.sourceKey]), isEmpty);
      expect(_identities(index.search(_unitVector, k: 10)), {
        '${_pageB.sourceKey}#0',
      });
    }, skip: skip);

    test('pruneSources 返回删除的向量条数', () {
      final index = openIndex();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0', '甲-1'],
        vectors: const [
          [1, 0, 0, 0],
          [0, 1, 0, 0],
        ],
      );
      _replace(
        index,
        _pageB,
        version: 'v1',
        chunks: const ['乙-0', '乙-1', '乙-2'],
        vectors: const [
          [0, 0, 1, 0],
          [0, 0, 0, 1],
          [0.5, 0.5, 0, 0],
        ],
      );
      expect(index.entryCount, 5);

      // 删除 pageA 的两条，返回删除条数而不是来源数。
      expect(index.pruneSources({_pageB.sourceKey}), 2);
      expect(index.entryCount, 3);
      expect(_identities(index.search(_unitVector, k: 10)), {
        '${_pageB.sourceKey}#0',
        '${_pageB.sourceKey}#1',
        '${_pageB.sourceKey}#2',
      });

      // 没有可删的来源时返回 0。
      expect(index.pruneSources({_pageB.sourceKey}), 0);

      // keep 为空等同于清空，返回清空前的向量条数。
      expect(index.pruneSources(const {}), 3);
      expect(index.entryCount, 0);
      expect(index.search(_unitVector, k: 10), isEmpty);
    }, skip: skip);

    test('indexedSources 按 500 个键一批读取并忽略不存在的键', () {
      final index = openIndex();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0', '甲-1'],
        vectors: const [
          [1, 0, 0, 0],
          [0, 1, 0, 0],
        ],
      );
      _replace(
        index,
        _pageB,
        version: 'v2',
        chunks: const ['乙-0', '乙-1', '乙-2'],
        vectors: const [
          [0, 1, 0, 0],
          [0, 0, 1, 0],
          [0, 0, 0, 1],
        ],
      );

      expect(index.indexedSources(const []), isEmpty);
      final keys = [
        _pageA.sourceKey,
        _pageB.sourceKey,
        for (var number = 0; number < 998; number++)
          'material_page:missing-$number:1',
      ];
      final indexed = index.indexedSources(keys);
      expect(indexed, hasLength(2));
      expect(indexed[_pageA.sourceKey]!.sourceVersion, 'v1');
      expect(indexed[_pageA.sourceKey]!.chunks, 2);
      expect(indexed[_pageB.sourceKey]!.sourceVersion, 'v2');
      expect(indexed[_pageB.sourceKey]!.chunks, 3);
    }, skip: skip);

    test('search 的无过滤与三种预过滤', () {
      final index = openIndex();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0'],
        vectors: const [
          [1, 0, 0, 0],
        ],
      );
      _replace(
        index,
        _pageB,
        version: 'v1',
        chunks: const ['乙-0'],
        vectors: const [
          [0.8, 0.2, 0, 0],
        ],
      );
      _replace(
        index,
        _message,
        version: 'v1',
        chunks: const ['消息-0'],
        vectors: const [
          [0.6, 0.4, 0, 0],
        ],
      );
      _replace(
        index,
        _attempt,
        version: 'v1',
        chunks: const ['作答-0'],
        vectors: const [
          [0.4, 0.6, 0, 0],
        ],
      );

      final all = _identities(index.search(_unitVector, k: 10));
      expect(all, hasLength(4));

      // 材料范围：只排除其他材料的材料页，消息与作答放行。
      final material = _identities(
        index.search(
          _unitVector,
          k: 10,
          prefilter: const MaterialVectorPrefilter('mat-a'),
        ),
      );
      final allowedByMaterial = {
        '${_pageA.sourceKey}#0',
        '${_message.sourceKey}#0',
        '${_attempt.sourceKey}#0',
      };
      if (supportsFilter) {
        expect(material, allowedByMaterial);
      } else {
        expect(material.containsAll(allowedByMaterial), isTrue);
        expect(material.length, lessThanOrEqualTo(all.length));
      }

      // 回答前检索：当前讨论的来源与本轮带入的来源。
      final conversation = _identities(
        index.search(
          _unitVector,
          k: 10,
          prefilter: ConversationVectorPrefilter(
            conversationId: 'conv-1',
            sourceKeys: {_pageB.sourceKey},
          ),
        ),
      );
      // 43 起索引不保存讨论编号（B19），这一层只按本轮带入的来源放行，
      // 讨论范围在召回之后由 SQL 判断。
      final allowedByConversation = {'${_pageB.sourceKey}#0'};
      if (supportsFilter) {
        expect(conversation, allowedByConversation);
      } else {
        expect(conversation.containsAll(allowedByConversation), isTrue);
      }

      // 记忆召回：只放行给定的来源键，空集合一条也不放行。
      final bySourceKeys = _identities(
        index.search(
          _unitVector,
          k: 10,
          prefilter: SourceKeysVectorPrefilter([
            _attempt.sourceKey,
            _pageA.sourceKey,
          ]),
        ),
      );
      if (supportsFilter) {
        expect(bySourceKeys, {
          '${_attempt.sourceKey}#0',
          '${_pageA.sourceKey}#0',
        });
        expect(
          index.search(
            _unitVector,
            k: 10,
            prefilter: SourceKeysVectorPrefilter(const []),
          ),
          isEmpty,
        );
      } else {
        expect(bySourceKeys.containsAll({'${_attempt.sourceKey}#0'}), isTrue);
      }
    }, skip: skip);

    test('search 只走向量一路，关键词集合对它是空的', () {
      final index = openIndex();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['矩阵的秩'],
        vectors: const [
          [1, 0, 0, 0],
        ],
      );
      _replace(
        index,
        _pageB,
        version: 'v1',
        chunks: const ['天气与出行'],
        vectors: const [
          [0.9, 0.1, 0, 0],
        ],
      );
      _replace(
        index,
        _message,
        version: 'v1',
        chunks: const ['线性代数'],
        vectors: const [
          [0, 1, 0, 0],
        ],
      );

      // 向量一路自己就能给出候选：查询向量接近哪一段，哪一段排在最前。
      final nearest = index.search(const [0, 1, 0, 0], k: 3);
      expect(nearest.first.sourceKey, _message.sourceKey);
      expect(
        nearest.map((match) => match.sourceKey),
        contains(_pageA.sourceKey),
      );

      // 单一混合集合在写入向量时一并写入原文与全文索引，关键词一路也能召回。
      expect(
        index.searchText('矩阵', k: 10).map((match) => match.sourceKey),
        contains(_pageA.sourceKey),
      );
      expect(
        index.searchText('线性代数', k: 10).map((match) => match.sourceKey),
        contains(_message.sourceKey),
      );

      // 预过滤在向量一路同样生效。
      final filtered = index.search(
        const [0, 1, 0, 0],
        k: 10,
        prefilter: const MaterialVectorPrefilter('mat-b'),
      );
      final filteredKeys = {for (final match in filtered) match.sourceKey};
      expect(filteredKeys, isNot(contains(_pageA.sourceKey)));
      expect(filteredKeys, contains(_pageB.sourceKey));
    }, skip: skip);

    test('searchHybrid 按 RRF 融合全文与向量两路', () {
      final index = openIndex();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['矩阵 矩阵 矩阵 的秩'],
        vectors: const [
          [0, 1, 0, 0],
        ],
      );
      _replace(
        index,
        _pageB,
        version: 'v1',
        chunks: const ['矩阵 的线性变换'],
        vectors: const [
          [1, 0, 0, 0],
        ],
      );
      _replace(
        index,
        _message,
        version: 'v1',
        chunks: const ['天气与出行安排'],
        vectors: const [
          [0.8, 0.2, 0, 0],
        ],
      );

      // 两路名次故意不同：全文一路 A 在 B 前，向量一路 B、C 在 A 前。
      // 融合后 B 在全文第 2、向量第 1；A 在全文第 1、向量第 3；C 只有向量
      // 第 2。这个顺序与任何一路单独排都不同，能看出确实做了名次融合。
      final textRoute = index.searchText('矩阵', k: 3, includeContent: false);
      final vectorRoute = index.search(const [1, 0, 0, 0], k: 3);
      expect(_orderedIdentities(textRoute), [
        '${_pageA.sourceKey}#0',
        '${_pageB.sourceKey}#0',
      ]);
      expect(_orderedIdentities(vectorRoute), [
        '${_pageB.sourceKey}#0',
        '${_message.sourceKey}#0',
        '${_pageA.sourceKey}#0',
      ]);

      final expected = fuseCandidates([textRoute, vectorRoute]);
      final hits = index.searchHybrid('矩阵', const [1, 0, 0, 0], k: 3);

      expect(_orderedIdentities(hits), [
        '${_pageB.sourceKey}#0',
        '${_pageA.sourceKey}#0',
        '${_message.sourceKey}#0',
      ]);
      expect(
        _orderedIdentities(hits),
        _orderedIdentities(expected).take(3).toList(),
      );
      expect(hits.map((hit) => hit.sourceVersion), everyElement('v1'));
      // 分数逐条等于 1/(60+名次) 的和：B 全文第 2 + 向量第 1，A 全文第 1 +
      // 向量第 3，C 向量第 2。zvec 用 float 存融合分，容差 1e-6 足够。
      final expectedScores = {
        '${_pageA.sourceKey}#0': 1 / 61 + 1 / 63,
        '${_pageB.sourceKey}#0': 1 / 62 + 1 / 61,
        '${_message.sourceKey}#0': 1 / 62,
      };
      for (final hit in hits) {
        final key = '${hit.sourceKey}#${hit.chunk}';
        expect(hit.score, closeTo(expectedScores[key]!, 1e-6), reason: key);
        expect(hit.distance, 0);
        expect(hit.content, isEmpty);
        expect(hit.locator?.sourceKey, hit.sourceKey);
      }
      // 同一来源同一片段只留一条。
      expect(
        hits.map((hit) => '${hit.sourceKey}#${hit.chunk}').toSet(),
        hasLength(hits.length),
      );
      // k 同时是每路子查询的候选数与融合后的条数：两路各取 2 条时向量第 2
      // 的 C 与全文第 2 的 B 仍进融合，但 C 的名次分数排在 A 之后被截掉。
      final shorter = index.searchHybrid('矩阵', const [1, 0, 0, 0], k: 2);
      final shorterExpected = _fusedRoutes(index, '矩阵', const [
        1,
        0,
        0,
        0,
      ], k: 2);
      expect(_orderedIdentities(shorter), [
        '${_pageB.sourceKey}#0',
        '${_pageA.sourceKey}#0',
      ]);
      expect(
        _orderedIdentities(shorter),
        _orderedIdentities(shorterExpected).take(2).toList(),
      );
    }, skip: skip);

    test('searchHybrid 的预过滤同时作用于两路', () {
      final index = openIndex();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['矩阵 矩阵 矩阵 的秩'],
        vectors: const [
          [0, 1, 0, 0],
        ],
      );
      _replace(
        index,
        _pageB,
        version: 'v1',
        chunks: const ['矩阵 的线性变换'],
        vectors: const [
          [1, 0, 0, 0],
        ],
      );
      _replace(
        index,
        _message,
        version: 'v1',
        chunks: const ['天气与出行安排'],
        vectors: const [
          [0.8, 0.2, 0, 0],
        ],
      );

      // 只放行 A 与 C：B 在两路里都要被过滤掉。全文一路只剩 A，向量一路
      // 是 C 在 A 前；融合后 A 靠全文第 1 与向量第 2 排第一，C 只有向量第 1。
      final allowed = SourceKeysVectorPrefilter([
        _pageA.sourceKey,
        _message.sourceKey,
      ]);
      final textRoute = index.searchText(
        '矩阵',
        k: 3,
        prefilter: allowed,
        includeContent: false,
      );
      final vectorRoute = index.search(
        const [1, 0, 0, 0],
        k: 3,
        prefilter: allowed,
      );
      expect(_orderedIdentities(textRoute), ['${_pageA.sourceKey}#0']);
      expect(_orderedIdentities(vectorRoute), [
        '${_message.sourceKey}#0',
        '${_pageA.sourceKey}#0',
      ]);

      final expected = fuseCandidates([textRoute, vectorRoute]);
      final hits = index.searchHybrid(
        '矩阵',
        const [1, 0, 0, 0],
        k: 3,
        prefilter: allowed,
      );
      expect(_orderedIdentities(hits), [
        '${_pageA.sourceKey}#0',
        '${_message.sourceKey}#0',
      ]);
      expect(
        _orderedIdentities(hits),
        _orderedIdentities(expected).take(3).toList(),
      );
      expect(hits.first.score, closeTo(1 / 61 + 1 / 62, 1e-6));
      expect(hits.last.score, closeTo(1 / 61, 1e-6));
      expect(
        hits.map((hit) => hit.sourceKey),
        isNot(contains(_pageB.sourceKey)),
      );

      // 空候选集一条也不放行：两路都被过滤掉。
      expect(
        index.searchHybrid(
          '矩阵',
          const [1, 0, 0, 0],
          k: 3,
          prefilter: SourceKeysVectorPrefilter(const []),
        ),
        isEmpty,
      );

      // 材料范围：只排除其他材料的材料页，消息放行。
      final material = index.searchHybrid(
        '矩阵',
        const [1, 0, 0, 0],
        k: 3,
        prefilter: const MaterialVectorPrefilter('mat-a'),
      );
      expect(_identities(material), {
        '${_pageA.sourceKey}#0',
        '${_message.sourceKey}#0',
      });
      expect(
        material.map((hit) => hit.sourceKey),
        isNot(contains(_pageB.sourceKey)),
      );
    }, skip: skip);

    test('searchHybrid 的空文本、空向量与无向量来源', () {
      final index = openIndex();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['矩阵 矩阵 矩阵 的秩'],
        vectors: const [
          [0, 1, 0, 0],
        ],
      );
      _replace(
        index,
        _pageB,
        version: 'v1',
        chunks: const ['矩阵 的线性变换'],
        vectors: const [
          [1, 0, 0, 0],
        ],
      );
      // 只写正文、没有向量的来源：全文一路能召回，向量一路没有它。
      _replace(
        index,
        _attempt,
        version: 'v1',
        chunks: const ['矩阵 矩阵 的应用'],
        vectors: const [],
      );

      final textRoute = index.searchText('矩阵', k: 10, includeContent: false);
      final vectorRoute = index.search(const [1, 0, 0, 0], k: 10);
      expect(_orderedIdentities(textRoute), [
        '${_pageA.sourceKey}#0',
        '${_attempt.sourceKey}#0',
        '${_pageB.sourceKey}#0',
      ]);
      expect(_orderedIdentities(vectorRoute), [
        '${_pageB.sourceKey}#0',
        '${_pageA.sourceKey}#0',
      ]);

      // 空文本：只看向量一路，名次与分数仍是 RRF 口径。
      final vectorOnly = index.searchHybrid('', const [1, 0, 0, 0], k: 10);
      expect(_orderedIdentities(vectorOnly), [
        '${_pageB.sourceKey}#0',
        '${_pageA.sourceKey}#0',
      ]);
      expect(vectorOnly.map((hit) => hit.score), [
        closeTo(1 / 61, 1e-6),
        closeTo(1 / 62, 1e-6),
      ]);

      // 空向量：只看全文一路；没有向量的来源照常从这里回来。
      final textOnly = index.searchHybrid('矩阵', const [], k: 10);
      expect(_orderedIdentities(textOnly), [
        '${_pageA.sourceKey}#0',
        '${_attempt.sourceKey}#0',
        '${_pageB.sourceKey}#0',
      ]);
      expect(textOnly.map((hit) => hit.score), [
        closeTo(1 / 61, 1e-6),
        closeTo(1 / 62, 1e-6),
        closeTo(1 / 63, 1e-6),
      ]);

      // 两路一起：全文第 1 的 A 与向量第 2 的 A 相加排第一；没有向量的
      // attempt 只在全文一路出现，仍然进入结果。
      final both = index.searchHybrid('矩阵', const [1, 0, 0, 0], k: 10);
      expect(_orderedIdentities(both), [
        '${_pageA.sourceKey}#0',
        '${_pageB.sourceKey}#0',
        '${_attempt.sourceKey}#0',
      ]);
      expect(
        _orderedIdentities(both),
        _orderedIdentities(fuseCandidates([textRoute, vectorRoute])),
      );
      // 全文有查询串但一路零命中：只剩向量一路，不报错也不丢候选。
      final noTextMatch = index.searchHybrid('拓扑', const [1, 0, 0, 0], k: 10);
      expect(_orderedIdentities(noTextMatch), [
        '${_pageB.sourceKey}#0',
        '${_pageA.sourceKey}#0',
      ]);
      expect(noTextMatch.first.score, closeTo(1 / 61, 1e-6));

      // 两路都为空（包括只有空白的文本）：空列表。
      expect(index.searchHybrid('', const [], k: 10), isEmpty);
      expect(index.searchHybrid('   ', const [], k: 10), isEmpty);
    }, skip: skip);

    if (openTextOnly != null) {
      test('searchText 只走关键词一路，向量集合对它是空的', () {
        final textIndex = openTextOnly(root);
        addTearDown(textIndex.close);
        _replace(
          textIndex,
          _pageA,
          version: 'v1',
          chunks: const ['矩阵的秩'],
          vectors: const [],
        );
        _replace(
          textIndex,
          _pageB,
          version: 'v1',
          chunks: const ['天气与出行'],
          vectors: const [],
        );

        // 关键词检索走索引的全文子查询，不需要向量，分数越大越相关。
        final hits = textIndex.searchText('矩阵', k: 10);
        expect(hits.map((match) => match.sourceKey), [_pageA.sourceKey]);
        expect(hits.single.content, '矩阵的秩');
        expect(hits.single.score, greaterThan(0));
        // 没有向量字段时向量检索没有结果，正文里没有查询词时也不命中。
        expect(textIndex.search(_unitVector, k: 10), isEmpty);
        expect(textIndex.searchText('拓扑', k: 10), isEmpty);

        // 记忆召回按来源键把排序限制在本次候选里，空候选一条也不返回。
        final scoped = textIndex.searchText(
          '矩阵',
          k: 10,
          prefilter: SourceKeysVectorPrefilter([_pageA.sourceKey]),
        );
        expect(scoped.map((match) => match.sourceKey), [_pageA.sourceKey]);
        expect(
          textIndex.searchText(
            '矩阵',
            k: 10,
            prefilter: SourceKeysVectorPrefilter(const []),
          ),
          isEmpty,
        );
      }, skip: skip);

      test('文本 collection 的混合检索只看全文一路', () {
        final textIndex = openTextOnly(root);
        addTearDown(textIndex.close);
        _replace(
          textIndex,
          _pageA,
          version: 'v1',
          chunks: const ['矩阵 矩阵 矩阵 的秩'],
          vectors: const [],
        );
        _replace(
          textIndex,
          _pageB,
          version: 'v1',
          chunks: const ['矩阵 的线性变换'],
          vectors: const [],
        );
        _replace(
          textIndex,
          _message,
          version: 'v1',
          chunks: const ['天气与出行安排'],
          vectors: const [],
        );

        // 文本 collection 没有向量字段，混合检索只按全文一路融合；分数仍是
        // 1/(60+名次) 的 RRF 口径，与 fuseCandidates 的结果一致。
        final hits = textIndex.searchHybrid('矩阵', const [1, 0, 0, 0], k: 10);
        expect(_orderedIdentities(hits), [
          '${_pageA.sourceKey}#0',
          '${_pageB.sourceKey}#0',
        ]);
        expect(hits.first.score, closeTo(1 / 61, 1e-6));
        expect(hits.last.score, closeTo(1 / 62, 1e-6));
        final expected = _fusedRoutes(textIndex, '矩阵', const [
          1,
          0,
          0,
          0,
        ], k: 10);
        expect(
          _orderedIdentities(hits),
          _orderedIdentities(expected).take(10).toList(),
        );
        // 没有全文候选时，空文本与空向量一样返回空列表。
        expect(textIndex.searchHybrid('', const [1, 0, 0, 0], k: 10), isEmpty);
      }, skip: skip);
    }

    if (openTextOnly != null) {
      test('来源键超过一处 `in (...)` 分块时预过滤仍然可用', () {
        final textIndex = openTextOnly(root);
        addTearDown(textIndex.close);
        // 记忆召回会把当前范围内的全部记忆写进预过滤，长期使用后可能上百上千
        // 条；过滤表达式按 128 个键一块拼接，这里让放行的键跨过这个边界。
        const total = 300;
        const allowedCount = 150;
        final keys = [
          for (var index = 0; index < total; index++) 'memory:bulk-$index',
        ];
        textIndex.writeSources([
          for (final key in keys)
            VectorSourceWrite(
              locator: SemanticLocator(kind: 'memory', sourceKey: key),
              sourceVersion: 'v1',
              previousChunks: 0,
              createdAt: _createdAt,
              chunks: ['共同词元 ${key.split('-').last}'],
            ),
        ]);
        final allowed = keys.sublist(0, allowedCount);
        final hits = textIndex.searchText(
          '共同词元',
          k: total,
          prefilter: SourceKeysVectorPrefilter(allowed),
        );
        final found = {for (final hit in hits) hit.sourceKey};
        expect(found, isNotEmpty);
        expect(found.difference(allowed.toSet()), isEmpty);
      }, skip: skip);
    }

    test('统计在 finishRefresh 之后写入，clear 之后归零', () {
      final index = openIndex();
      expect(index.sourceCount, 0);
      expect(index.meta('epoch'), '0');

      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0', '甲-1'],
        vectors: const [
          [1, 0, 0, 0],
          [0, 1, 0, 0],
        ],
      );
      _replace(
        index,
        _pageB,
        version: 'v1',
        chunks: const ['乙-0'],
        vectors: const [
          [0, 1, 0, 0],
        ],
      );
      index.finishRefresh(builtAt: _builtAt, sourceCount: 2, writtenEntries: 3);
      expect(index.sourceCount, 2);
      expect(index.meta('built_at'), _builtAt);
      expect(index.meta('source_count'), '2');

      index.setMeta('epoch', '7');
      expect(index.meta('epoch'), '7');

      // 来源戳表也是普通元数据：写入后能读回，清空索引时一并清掉。
      expect(index.meta('source_stamps'), isNull);
      index.setMeta('source_stamps', '{"message:msg-1":"stamp-1"}');
      expect(index.meta('source_stamps'), '{"message:msg-1":"stamp-1"}');

      index.clear();
      expect(index.entryCount, 0);
      expect(index.sourceCount, 0);
      expect(index.meta('built_at'), isNull);
      expect(index.meta('source_count'), '0');
      expect(index.meta('source_stamps'), isNull);
      expect(index.search(_unitVector, k: 10), isEmpty);
    }, skip: skip);

    test('元数据只接受规定的键', () {
      final index = openIndex();
      expect(() => index.meta('model_key'), throwsArgumentError);
      expect(() => index.setMeta('dim', '4'), throwsArgumentError);
    }, skip: skip);
  });
}

/// zvec 独占的用例：磁盘布局、生命周期与损坏恢复在内存实现里没有对应概念。
void _runZvecOnlyTests(String? skip) {
  group('zvec 磁盘与生命周期', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('zhixin-vec-zvec-');
    });

    tearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录删不掉不影响测试结论。
      }
    });

    ZvecVectorIndex openZvec({
      EmbeddingModelSpec spec = _spec,
      void Function(String reason)? onRebuild,
    }) => ZvecVectorIndex.open(
      rootPath: root.path,
      spec: spec,
      onRebuild: onRebuild,
    );

    /// 打开、写入两段并结算统计；返回关闭前的索引。
    ZvecVectorIndex writeAndClose() {
      final index = openZvec();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0', '甲-1'],
        vectors: const [
          [1, 0, 0, 0],
          [0, 1, 0, 0],
        ],
      );
      index.finishRefresh(builtAt: _builtAt, sourceCount: 1, writtenEntries: 2);
      index.close();
      return index;
    }

    test('关闭后重开，已写入的来源与统计仍在', () {
      writeAndClose();
      final reasons = <String>[];
      final reopened = openZvec(onRebuild: reasons.add);
      addTearDown(reopened.close);

      expect(reasons, isEmpty);
      expect(reopened.entryCount, 2);
      expect(reopened.sourceCount, 1);
      expect(reopened.meta('built_at'), _builtAt);
      expect(
        reopened.indexedSources([
          _pageA.sourceKey,
        ])[_pageA.sourceKey]!.sourceVersion,
        'v1',
      );
      expect(_identities(reopened.search(_unitVector, k: 10)), {
        '${_pageA.sourceKey}#0',
        '${_pageA.sourceKey}#1',
      });
    }, skip: skip);

    test('来源戳表随状态文件保存，重开仍在，清空后移除', () {
      final index = openZvec();
      index.setMeta('source_stamps', '{"message:msg-1":"stamp-1"}');
      index.close();

      final reopened = openZvec();
      addTearDown(reopened.close);
      expect(reopened.meta('source_stamps'), '{"message:msg-1":"stamp-1"}');

      reopened.clear();
      expect(reopened.meta('source_stamps'), isNull);
    }, skip: skip);

    test('来源超过两万个时清理按遍历完成，不依赖关系表达式的列表上限', () {
      // 换机重建与历史裁剪后的全量扫描会把当时所有来源键交给清理；zvec 的单条
      // 关系表达式最多两万个列表元素，二十万片段约六七万个来源，拼表达式必然
      // 超限。现在清理走文档迭代器，开销只与索引条数有关。
      final index = openZvec();
      addTearDown(index.close);
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0'],
        vectors: const [
          [1, 0, 0, 0],
        ],
      );
      final keep = <String>{_pageA.sourceKey};
      for (var i = 0; i < 20001; i++) {
        keep.add('page:$i');
      }
      expect(index.pruneSources(keep), 0);
      expect(index.entryCount, 1);
    }, skip: skip);

    test('旧状态文件里的已处理提交编号仍能读，重写时不再带它', () {
      // 迁移之前的状态文件里有 `commit_id`：同一版本内产生的旧文件要能继续读，
      // 多出来的键被忽略；已处理到的提交编号改记在 `revision_cursor` 的非阻塞
      // 位置，所以任意一次状态写入都按当前字段重写（方案 3.12）。
      writeAndClose();
      final stateFile = File(_statePath(root, _spec));
      final legacy =
          jsonDecode(stateFile.readAsStringSync()) as Map<String, Object?>;
      legacy['commit_id'] = '12';
      stateFile.writeAsStringSync(jsonEncode(legacy));

      final reopened = openZvec();
      addTearDown(reopened.close);
      expect(reopened.sourceCount, 1);
      expect(reopened.meta('built_at'), _builtAt);
      expect(() => reopened.meta('commit_id'), throwsArgumentError);

      reopened.setMeta('epoch', '3');
      final rewritten =
          jsonDecode(stateFile.readAsStringSync()) as Map<String, Object?>;
      expect(rewritten.containsKey('commit_id'), isFalse);
      expect(rewritten['epoch'], '3');
    }, skip: skip);

    test('小批量刷新累计到阈值才整理，刷盘与整理耗时分开返回', () {
      final index = openZvec();
      _replace(
        index,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0'],
        vectors: const [
          [1, 0, 0, 0],
        ],
      );
      final first = index.finishRefresh(
        builtAt: _builtAt,
        sourceCount: 1,
        writtenEntries: 60,
      );
      expect(first.optimized, isFalse);
      expect(first.optimizeMs, 0);
      expect(first.flushMs, greaterThanOrEqualTo(0));
      index.close();

      // 待整理片段数随状态文件保存；重开之后累加 150 条才越过阈值。
      final reopened = openZvec();
      addTearDown(reopened.close);
      final second = reopened.finishRefresh(
        builtAt: _builtAt,
        sourceCount: 1,
        writtenEntries: 150,
      );
      expect(second.optimized, isTrue);
      expect(second.optimizeMs, greaterThanOrEqualTo(0));
      expect(second.flushMs, greaterThanOrEqualTo(0));
    }, skip: skip);

    test('分词管道与期望不一致时按结构损坏重建', () {
      // 打开时要核对 FTS 的分词器与词元过滤器：换了管道之后旧索引里的词元与
      // 新的查询对不上，继续用那份索引会让关键词一路悄悄漏召回。
      final hash = _shortHash(textOnlyModelSpec);
      final collectionPath = p.join(root.path, hash);
      final collection = ZvecBridge.createCollection(
        collectionPath,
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
            name: 'material_id',
            type: ZvecBridgeFieldType.string,
            indexKind: ZvecBridgeIndexKind.invert,
            nullable: true,
          ),
          ZvecFieldSpec(
            name: 'conversation_id',
            type: ZvecBridgeFieldType.string,
            indexKind: ZvecBridgeIndexKind.invert,
            nullable: true,
          ),
          // 只留 lowercase，少了应用期望的 ascii_folding。
          ZvecFieldSpec(
            name: 'content',
            type: ZvecBridgeFieldType.string,
            indexKind: ZvecBridgeIndexKind.fts,
            tokenizer: 'jieba',
            ftsFilters: 'lowercase',
          ),
          ZvecFieldSpec(
            name: 'source_version',
            type: ZvecBridgeFieldType.string,
          ),
          ZvecFieldSpec(name: 'locator_json', type: ZvecBridgeFieldType.string),
          ZvecFieldSpec(name: 'created_at', type: ZvecBridgeFieldType.string),
          ZvecFieldSpec(name: 'chunk', type: ZvecBridgeFieldType.int64),
          ZvecFieldSpec(name: 'chunk_count', type: ZvecBridgeFieldType.int64),
        ],
      );
      collection.close();
      File(_statePath(root, textOnlyModelSpec)).writeAsStringSync(
        jsonEncode({
          'model_key': textOnlyModelSpec.indexKey,
          'dim': textOnlyModelSpec.dim,
          'text_version': textOnlyModelSpec.textVersion,
          'epoch': '0',
          'built_at': _builtAt,
          'source_count': '0',
          'share_signature': null,
        }),
      );

      String? rebuilt;
      final index = ZvecVectorIndex.open(
        rootPath: root.path,
        spec: textOnlyModelSpec,
        onRebuild: (reason) => rebuilt = reason,
      );
      addTearDown(index.close);
      expect(rebuilt, isNotNull);
      expect(rebuilt, contains('field fts filters do not match'));
      expect(index.entryCount, 0, reason: '不一致的集合被隔离，换成了空索引');
    }, skip: skip);

    test('模型 A→B→A 快速切换后 A 的内容还在', () {
      // 顺序按实施方案第 2 节：A 开着的时候打开 B，B 打开时删不掉 A 的目录；
      // 之后关闭 A 再打开 A，A 的 collection 与状态文件应当完整。
      final a = openZvec();
      addTearDown(a.close);
      _replace(
        a,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0', '甲-1'],
        vectors: const [
          [1, 0, 0, 0],
          [0, 1, 0, 0],
        ],
      );
      a.finishRefresh(builtAt: _builtAt, sourceCount: 1, writtenEntries: 2);

      final b = openZvec(spec: _specB);
      addTearDown(b.close);
      _replace(
        b,
        _pageB,
        version: 'v1',
        chunks: const ['乙-0'],
        vectors: const [
          [1, 0, 0, 0, 0, 0, 0, 0],
        ],
      );

      a.close();
      final reopenedA = openZvec();
      addTearDown(reopenedA.close);
      expect(reopenedA.entryCount, 2);
      expect(reopenedA.sourceCount, 1);
      expect(_identities(reopenedA.search(_unitVector, k: 10)), {
        '${_pageA.sourceKey}#0',
        '${_pageA.sourceKey}#1',
      });
      b.close();
    }, skip: skip);

    test('清理旧模型目录时只碰索引管理的内容', () {
      writeAndClose();
      final oldDir = Directory(_collectionPath(root, _spec));
      final oldState = File(_statePath(root, _spec));
      expect(oldDir.existsSync(), isTrue);
      expect(oldState.existsSync(), isTrue);

      final notes = Directory(p.join(root.path, 'notes'))..createSync();
      File(p.join(notes.path, 'readme.txt')).writeAsStringSync('保留');
      final notesState = File(p.join(root.path, 'notes.json'))
        ..writeAsStringSync('{}');
      final unknown = Directory(p.join(root.path, '0123456789abcdef'))
        ..createSync();
      File(p.join(unknown.path, 'data.bin')).writeAsStringSync('保留');
      final unknownState = File(p.join(root.path, '0123456789abcdef.json'))
        ..writeAsStringSync('{}');
      final trash = Directory(p.join(root.path, '${_shortHash(_spec)}.trash-1'))
        ..createSync();
      final broken = Directory(
        p.join(root.path, '${_shortHash(_spec)}.broken-2'),
      )..createSync();

      final other = openZvec(spec: _specB);
      addTearDown(other.close);

      expect(oldDir.existsSync(), isFalse, reason: '已关闭的旧模型索引按管理规则清理');
      expect(oldState.existsSync(), isFalse);
      expect(trash.existsSync(), isFalse);
      expect(broken.existsSync(), isFalse);
      expect(notes.existsSync(), isTrue);
      expect(File(p.join(notes.path, 'readme.txt')).existsSync(), isTrue);
      expect(notesState.existsSync(), isTrue);
      expect(unknown.existsSync(), isTrue, reason: '无法确认是管理目录时保留');
      expect(unknownState.existsSync(), isTrue);
    }, skip: skip);

    test('同一目录被另一个句柄占用时报“索引正被占用”且目录还在', () {
      final first = openZvec();
      addTearDown(first.close);
      _replace(
        first,
        _pageA,
        version: 'v1',
        chunks: const ['甲-0'],
        vectors: const [
          [1, 0, 0, 0],
        ],
      );
      final collectionPath = _collectionPath(root, _spec);
      expect(Directory(collectionPath).existsSync(), isTrue);

      final stopwatch = Stopwatch()..start();
      expect(
        () => openZvec(),
        throwsA(
          isA<VectorStoreFailure>().having(
            (error) => error.toString(),
            'toString',
            contains('索引正被占用'),
          ),
        ),
      );
      stopwatch.stop();
      expect(
        stopwatch.elapsed,
        greaterThan(const Duration(milliseconds: 2000)),
        reason: '占用时按退避重试约 3 秒',
      );
      // 被占用不是损坏：目录不能被删掉，否则下一次刷新要全部重新嵌入。
      expect(Directory(collectionPath).existsSync(), isTrue);
      expect(first.entryCount, 1);
      expect(_identities(first.search(_unitVector, k: 10)), {
        '${_pageA.sourceKey}#0',
      });
    }, skip: skip);

    test('删掉 manifest.1 后打开得到空索引并通知重建一次', () {
      writeAndClose();
      final manifest = File(p.join(_collectionPath(root, _spec), 'manifest.1'));
      expect(manifest.existsSync(), isTrue);
      manifest.deleteSync();

      final reasons = <String>[];
      final rebuilt = openZvec(onRebuild: reasons.add);
      addTearDown(rebuilt.close);
      expect(reasons, hasLength(1));
      expect(reasons.single, isNotEmpty);
      expect(rebuilt.entryCount, 0);
      expect(rebuilt.search(_unitVector, k: 10), isEmpty);
      expect(Directory(_collectionPath(root, _spec)).existsSync(), isTrue);
    }, skip: skip);

    test('删掉段目录 0/ 后打开得到空索引并通知重建一次', () {
      writeAndClose();
      final segment = Directory(p.join(_collectionPath(root, _spec), '0'));
      expect(segment.existsSync(), isTrue);
      segment.deleteSync(recursive: true);

      final reasons = <String>[];
      final rebuilt = openZvec(onRebuild: reasons.add);
      addTearDown(rebuilt.close);
      expect(reasons, hasLength(1));
      expect(reasons.single, isNotEmpty);
      expect(rebuilt.entryCount, 0);
      expect(rebuilt.search(_unitVector, k: 10), isEmpty);
    }, skip: skip);

    test('状态文件写成非法 JSON 后打开得到空索引并通知重建一次', () {
      writeAndClose();
      final stateFile = File(_statePath(root, _spec));
      expect(stateFile.existsSync(), isTrue);
      stateFile.writeAsStringSync('{ 这不是 JSON');

      final reasons = <String>[];
      final rebuilt = openZvec(onRebuild: reasons.add);
      addTearDown(rebuilt.close);
      expect(reasons, hasLength(1));
      expect(reasons.single, contains('状态文件'));
      expect(rebuilt.entryCount, 0);
      expect(rebuilt.search(_unitVector, k: 10), isEmpty);
      // 重建之后状态文件恢复成可解析的内容。
      expect(() => jsonDecode(stateFile.readAsStringSync()), returnsNormally);
    }, skip: skip);

    test('两种实现的检索来源集合一致', () {
      final memory = MemoryVectorIndex(_spec);
      addTearDown(memory.close);
      final zvec = openZvec();
      addTearDown(zvec.close);

      for (final index in [memory, zvec]) {
        _replace(
          index,
          _pageA,
          version: 'v1',
          chunks: const ['甲-0'],
          vectors: const [
            [1, 0, 0, 0],
          ],
        );
        _replace(
          index,
          _pageB,
          version: 'v1',
          chunks: const ['乙-0'],
          vectors: const [
            [0.8, 0.2, 0, 0],
          ],
        );
        _replace(
          index,
          _message,
          version: 'v1',
          chunks: const ['消息-0'],
          vectors: const [
            [0.6, 0.4, 0, 0],
          ],
        );
        _replace(
          index,
          _attempt,
          version: 'v1',
          chunks: const ['作答-0'],
          vectors: const [
            [0.4, 0.6, 0, 0],
          ],
        );
      }

      final prefilters = <String, VectorPrefilter?>{
        '无过滤': null,
        '材料范围': const MaterialVectorPrefilter('mat-a'),
        '回答前检索': ConversationVectorPrefilter(
          conversationId: 'conv-1',
          sourceKeys: {_pageB.sourceKey},
        ),
        '记忆候选': SourceKeysVectorPrefilter([
          _pageA.sourceKey,
          _attempt.sourceKey,
        ]),
      };
      for (final entry in prefilters.entries) {
        final expected = _identities(
          memory.search(_unitVector, k: 10, prefilter: entry.value),
        );
        final actual = _identities(
          zvec.search(_unitVector, k: 10, prefilter: entry.value),
        );
        expect(actual, unorderedEquals(expected), reason: entry.key);
      }
    }, skip: skip);
  });
}

void main() {
  final reason = _zvecSkipReason();
  if (reason != null) {
    // 跳过时也把原因打印出来，看输出就知道是环境没配好还是用例真的失败了。
    stdout.writeln(reason);
  }

  runVectorIndexContract(
    '内存索引',
    (dir) => MemoryVectorIndex(_spec),
    openTextOnly: (dir) => MemoryVectorIndex(textOnlyModelSpec),
  );

  runVectorIndexContract(
    'zvec 索引',
    (dir) => ZvecVectorIndex.open(rootPath: dir.path, spec: _spec),
    openTextOnly: (dir) =>
        ZvecVectorIndex.open(rootPath: dir.path, spec: textOnlyModelSpec),
    skip: reason,
  );

  _runZvecOnlyTests(reason);
}
