import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/domain/rules/query_shape.dart';
import 'package:zhixin/domain/rules/search_terms.dart';

/// 检索规则：查询切词、全文查询串、摘要与切块位置。
///
/// 这几条规则同时被 SQL 字面命中、zvec 全文一路与向量切块使用，单独核对，
/// 改动时不必先跑一遍索引。
void main() {
  group('查询切词', () {
    test('查找比较问句保留两个对象，字面查询与原话不改写', () {
      expect(shapeQuery('请问，宽度与高度到底有什么区别？').libraryKeywords, '宽度 高度');
      expect(shapeQuery('怎样区分动词和名词').libraryKeywords, '动词 名词');
      expect(shapeQuery('熵与秩的关系').libraryKeywords, '熵 秩');
      expect(shapeQuery('和平与战争有何不同').libraryKeywords, '和平 战争');
      for (final raw in [
        '“动词和名词有什么区别”',
        'a_b',
        '例 3-2',
        'f(x) 与 g(x) 的区别',
        '对称关系',
      ]) {
        final shape = shapeQuery(raw);
        expect(shape.libraryKeywords, shape.text);
      }
      expect(containsSearchTerms('编号 3-20 第一题', ['3-2', '第一题']), isFalse);
    });

    test('比较问句保留词内的连接字，单独的连接词不要求在原文出现', () {
      for (final (raw, terms) in [
        ('互斥 与 独立 有什么区别？', ['互斥', '独立']),
        ('如何区分互斥 和 独立？', ['互斥', '独立']),
        ('请问，共和制与君主制的区别？', ['共和制', '君主制']),
        ('参与和旁观有何差别？', ['参与', '旁观']),
        ('如何区分参与、旁观？', ['参与', '旁观']),
        ('共和制 以及 代议制的关系', ['共和制', '代议制']),
      ]) {
        final shape = shapeQuery(raw);
        expect(shape.text, raw);
        expect(shape.libraryKeywords, terms.join(' '), reason: raw);
        expect(searchTerms(shape.libraryKeywords), terms, reason: raw);
      }
      final terms = searchTerms(shapeQuery('互斥 与 独立 有什么区别？').libraryKeywords);
      expect(containsSearchTerms('两个事件若互斥，就不可能相互独立。', terms), isTrue);
      for (final raw in ['分子和分母与比值的关系', '“参与和旁观有何差别？”']) {
        final shape = shapeQuery(raw);
        expect(shape.libraryKeywords, shape.text);
      }
    });

    test('长问句按虚词切开，短词原样保留', () {
      expect(searchTerms('熵增与时间箭头有关系吗'), ['熵增', '时间箭头', '关系']);
      expect(searchTerms('矩阵'), ['矩阵']);
    });

    test('常见中文数学术语不被单字虚词拆碎', () {
      expect(searchTerms('上下界定理'), ['上下界定理']);
      expect(searchTerms('对称矩阵的特征值'), ['对称矩阵', '特征值']);
      expect(searchTerms('积分中值定理'), ['积分中值定理']);
    });

    test('按标点切开并去重', () {
      expect(searchTerms('秩，秩。'), ['秩']);
    });

    test('全文查询串用空格拼词元', () {
      expect(ftsQuery('量子力学，怎么理解'), '量子力学 怎么理解');
      expect(ftsQuery('   '), '');
    });
  });

  group('摘要', () {
    test('短文本整段返回', () {
      expect(searchSnippet('矩阵乘法', const ['矩阵']), '矩阵乘法');
    });

    test('长文本以命中词为中心取窗口', () {
      final content = '${'甲' * 200}阻抗匹配${'乙' * 200}';
      final snippet = searchSnippet(content, const ['阻抗匹配'], limit: 60);
      expect(snippet, contains('阻抗匹配'));
      expect(snippet, startsWith('…'));
      expect(snippet, endsWith('…'));
    });

    test('长原话能完整放进摘要时保留末尾，摘录两侧不截断扩展汉字', () {
      const query = '条件改变以后结论还成立吗';
      final source = '${'𠮷' * 9}$query${'𠮷' * 9}';
      final snippet = searchSnippet(source, [query], literal: true, limit: 15);
      expect(snippet, contains(query));
      expect(snippet, utf8.decode(utf8.encode(snippet)));
    });

    test('本机比较查找跳过近似编号，窗口边缘仍容纳两项，其他摘要沿用原顺序', () {
      const terms = ['例3-2', '独立'];
      const phrase = '独立之后再看例3-2';
      final text = '例3-20和独立。${'前文。' * 20}$phrase。${'后文。' * 20}';
      final snippet = searchSnippet(
        text,
        terms,
        limit: phrase.length,
        preferShared: true,
      );
      expect(snippet, '…$phrase…');
      expect(materialSearchPhrase(text, snippet, terms), phrase);
      expect(materialSearchPhrase('只有例3-20。', snippet, terms), isNull);
      expect(searchSnippet(text, terms, limit: 12), startsWith('例3-20'));
    });

    test('短文本和已有关键词命中的长文本无需重新切片', () {
      int unexpected() => fail('不应读取语义切片位置');
      expect(searchSnippet('短文', const [], fallbackAt: unexpected), '短文');
      final content = '${'甲' * 200}Alpha${'乙' * 400}Beta';
      final snippet = searchSnippet(content, const [
        'beta',
        'alpha',
      ], fallbackAt: unexpected);
      expect(snippet, contains('Alpha'));
      expect(snippet, isNot(contains('Beta')));
    });

    test('没有字面命中时按片段位置取窗口，不退到页首', () {
      // 语义一路命中的是长页里的某一段；不给位置时摘要固定从页首截，给了位置
      // 之后窗口落在命中那一段附近。
      final content = '${'甲' * 200}靶心${'乙' * 200}';
      expect(searchSnippet(content, const ['不存在']), isNot(contains('靶心')));
      final around = searchSnippet(
        content,
        const ['不存在'],
        limit: 60,
        fallbackAt: () => 200,
      );
      expect(around, contains('靶心'));
    });
  });

  group('字面命中边界', () {
    test('首处命中紧接单词字符时继续找后面出现的位置', () {
      // 文档 §6 的两组样本：只有后半段才是真正的命中。
      expect(literalMatchIndex('例 3-20，见例 3-2', '例 3-2'), 8);
      expect(literalMatchIndex('a_bc 和 a_b', 'a_b'), 7);
      // 只有近似写法时不算命中。
      expect(literalMatchIndex('例 3-20', '例 3-2'), -1);
      expect(literalMatchIndex('a_bc', 'a_b'), -1);
      // 中间几处都被挡住时继续往后，命中落在最后一个。
      expect(literalMatchIndex('a_bc a_b1 a_b_ a_b', 'a_b'), 15);
    });

    test('命中在文本末尾同样成立', () {
      expect(literalMatchIndex('见例 3-2', '例 3-2'), 1);
      expect(literalMatchIndex('例 3-2', '例 3-2'), 0);
    });

    test('全库定位和材料内查找沿用各自的题号边界', () {
      const text = '例 3-20，见例 3-2';
      expect(literalOccurrences(text, '例 3-2'), [0, 8]);
      expect(literalOccurrences(text, '例 3-2', requireBoundary: true), [8]);
      expect(literalOccurrences('aaaa', 'aa', requireBoundary: true), [2]);
    });

    test('大小写按同一条规则忽略，空白查询不命中', () {
      expect(literalMatchIndex('值 A_B', 'a_b'), 2);
      expect(literalMatchIndex('a_b', '  '), -1);
    });
  });

  group('切块', () {
    test('短文本只有一块', () {
      final chunks = semanticChunks('熵是系统混乱程度的度量。');
      expect(chunks, hasLength(1));
      expect(chunks.single.index, 0);
      expect(chunks.single.start, 0);
    });

    test('长文本按上限切块并保留重叠', () {
      // 全是同一个字，没有可用的切点，按上限硬切。
      final text = '甲' * 400;
      final chunks = semanticChunks(text);
      expect(chunks, hasLength(2));
      expect(chunks.first.text.length, semanticChunkMaxChars);
      expect(chunks.last.start, semanticChunkMaxChars - semanticChunkOverlap);
      expect(chunks.last.text.length, 400 - chunks.last.start);
      // 重叠部分两边都能取到。
      expect(
        chunks.last.text.startsWith(
          chunks.first.text.substring(chunks.last.start),
        ),
        isTrue,
      );
      expect(semanticChunkStartOf(text, 0), 0);
      expect(semanticChunkStartOf(text, 1), chunks.last.start);
      expect(semanticChunkStartOf(text, 9), 0);
    });

    test('切点落在句号之后，不把一句话切断', () {
      final text = '${'甲' * 260}。${'乙' * 260}。';
      final chunks = semanticChunks(text);
      expect(chunks, hasLength(2));
      // 上限是 320，但句号在 260 字处：这一块在句末收住，不留半句。
      expect(chunks.first.text.endsWith('。'), isTrue);
      expect(chunks.first.text.length, 261);
      expect(
        chunks.first.text.length,
        lessThanOrEqualTo(semanticChunkMaxChars),
      );
      // 块起点按同一套规则可以重算出来，摘要据此定位命中段。
      for (final chunk in chunks) {
        expect(semanticChunkStartOf(text, chunk.index), chunk.start);
        expect(text.substring(chunk.start).startsWith(chunk.text), isTrue);
      }
    });

    test('页内语义块把正文与备注各自切块，两组之间不重叠', () {
      final body = '甲' * 700;
      final notes = '乙' * 350;
      final blocks = [
        const SemanticBlock(kind: SemanticBlockKind.title, text: '标题'),
        SemanticBlock(kind: SemanticBlockKind.body, text: body),
        const SemanticBlock(kind: SemanticBlockKind.table, text: '表格'),
        SemanticBlock(kind: SemanticBlockKind.notes, text: notes),
      ];
      final content = renderSemanticBlocks(blocks);
      final chunks = semanticPageChunks(content, blocks: blocks);
      expect(chunks.map((chunk) => chunk.index), [
        for (var index = 0; index < chunks.length; index++) index,
      ]);
      expect(chunks.where((chunk) => chunk.text.contains('甲')), hasLength(3));
      expect(chunks.where((chunk) => chunk.text.contains('乙')), hasLength(2));
      expect(
        chunks.any(
          (chunk) => chunk.text.contains('甲') && chunk.text.contains('乙'),
        ),
        isFalse,
        reason: '正文与备注不在同一片段里',
      );
      for (final chunk in chunks) {
        expect(
          content.substring(chunk.start).startsWith(chunk.text),
          isTrue,
          reason: '块起点仍是展示正文里的位置',
        );
      }
      expect(
        semanticChunkStartOf(
          content,
          chunks.last.index,
          semanticBlocks: blocks,
        ),
        chunks.last.start,
      );
    });

    test('短页的正文块与备注块也各自成为一个片段，不一致的块退回整页切块', () {
      final blocks = [
        const SemanticBlock(kind: SemanticBlockKind.title, text: '标题'),
        const SemanticBlock(kind: SemanticBlockKind.body, text: '正文只有一句。'),
        const SemanticBlock(kind: SemanticBlockKind.notes, text: '备注只有一句。'),
      ];
      final content = renderSemanticBlocks(blocks);
      final chunks = semanticPageChunks(content, blocks: blocks);
      expect(chunks, hasLength(2));
      expect(chunks.first.text, contains('正文只有一句。'));
      expect(chunks.first.text, isNot(contains('备注只有一句。')));
      expect(chunks.last.text, '备注只有一句。');

      final fallback = semanticPageChunks('手工改过的整页正文', blocks: blocks);
      expect(fallback.single.text, '手工改过的整页正文');
    });
  });
}
