import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/diagnostics.dart';
import 'package:zhixin/domain/models/json_extras.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/memory_draft.dart';
import 'package:zhixin/domain/models/model_api_key.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/domain/rules/time_format.dart';

/// 模型层的只读值对象：JSON 读回时保留未知键，缺字段与坏类型有固定兜底。
void main() {
  test('未知键随整列写回，认识的键与非字符串键不进来', () {
    final extras = jsonExtras(
      <dynamic, dynamic>{
        'material_id': 'm1',
        '来自新版的字段': <String, Object?>{'value': 87},
        '额外标记': true,
        3: '不是字符串键',
      },
      const {'material_id'},
    );

    expect(extras, {
      '来自新版的字段': {'value': 87},
      '额外标记': true,
    });
    expect(
      () => extras['x'] = 1,
      throwsUnsupportedError,
      reason: '读出来的未知键不能再改',
    );
  });

  test('引用读到非对象时给一条空引用', () {
    for (final value in [
      null,
      '不是对象',
      <int>[1, 2],
    ]) {
      final citation = Citation.fromJson(value);
      expect(citation.materialId, '', reason: '$value');
      expect(citation.pageNo, 0, reason: '$value');
      expect(citation.quote, '', reason: '$value');
      expect(citation.verified, isFalse, reason: '$value');
      expect(citation.extras, isEmpty, reason: '$value');
      expect(citation.materialTitle, isNull, reason: '$value');
    }
  });

  test('引用读出字段并保留未知键，引文去掉首尾空白', () {
    final citation = Citation.fromJson({
      'material_id': 'm1',
      'page_no': 3,
      'quote': '  特征值之和等于迹  ',
      'verified': true,
      'material_title': '线性代数讲义',
      '来自新版的字段': {'confidence': 0.8},
    });

    expect(citation.materialId, 'm1');
    expect(citation.pageNo, 3);
    expect(citation.quote, '特征值之和等于迹');
    expect(citation.verified, isTrue);
    expect(citation.materialTitle, '线性代数讲义');
    expect(citation.extras, {
      '来自新版的字段': {'confidence': 0.8},
    });
    expect(citation.place, '《线性代数讲义》 第 3 页');

    final written = citation.toJson();
    expect(written['来自新版的字段'], {'confidence': 0.8}, reason: '写回时未知键不能丢');
    final reread = Citation.fromJson(written);
    expect(reread.materialId, 'm1');
    expect(reread.verified, isTrue);
    expect(reread.place, '《线性代数讲义》 第 3 页');
  });

  test('引用缺标题时按材料主键查标题，字段类型不对按缺省', () {
    final withTitle = Citation.fromJson(
      {'material_id': 'm2', 'page_no': 2, 'quote': '结论', 'verified': true},
      materialTitles: {'m2': '习题册'},
    );
    expect(withTitle.materialTitle, '习题册');
    expect(withTitle.place, '《习题册》 第 2 页');

    final withoutTitle = Citation.fromJson({
      'material_id': 'm2',
      'page_no': 2,
      'quote': '结论',
      'verified': true,
    });
    expect(withoutTitle.materialTitle, isNull);
    expect(withoutTitle.place, '材料 第 2 页');

    final badTypes = Citation.fromJson({
      'material_id': 'm2',
      'page_no': 2.5,
      'quote': 3,
      'verified': 'true',
    });
    expect(badTypes.materialId, 'm2');
    expect(badTypes.pageNo, 0, reason: '页码不是整数时按缺省');
    expect(badTypes.quote, '');
    expect(badTypes.verified, isFalse, reason: '只有 JSON 的 true 才算核对通过');
  });

  test('页内语义块按类型往返，认不出的类型与坏值给空', () {
    const block = SemanticBlock(kind: SemanticBlockKind.notes, text: '讲稿');
    expect(block.toJson(), {'kind': 'notes', 'text': '讲稿'});
    final reread = SemanticBlock.fromJson(block.toJson());
    expect(reread!.kind, SemanticBlockKind.notes);
    expect(reread.text, '讲稿');

    for (final kind in SemanticBlockKind.values) {
      expect(SemanticBlockKind.fromValue(kind.value), kind);
    }
    expect(SemanticBlockKind.fromValue('aside'), isNull);
    expect(SemanticBlockKind.fromValue(null), isNull);
    expect(SemanticBlock.fromJson(null), isNull);
    expect(SemanticBlock.fromJson('标题'), isNull);
    expect(SemanticBlock.fromJson({'kind': 'aside', 'text': '标题'}), isNull);
    expect(SemanticBlock.fromJson({'kind': 'title', 'text': 7}), isNull);
  });

  test('写入结果分三态：实际写入、跳过与事务未结束', () {
    const applied = WriteResult.applied(receiptId: 'receipt-1');
    expect(applied.changed, isTrue);
    expect(applied.receiptId, 'receipt-1');
    expect(applied.skippedReason, isNull);
    expect(applied.pending, isFalse);

    const skipped = WriteResult.skipped('记录已经删除');
    expect(skipped.changed, isFalse);
    expect(skipped.receiptId, isNull);
    expect(skipped.skippedReason, '记录已经删除');
    expect(skipped.pending, isFalse);

    const pending = WriteResult.pending('正在写入');
    expect(pending.changed, isFalse);
    expect(pending.pending, isTrue);
    expect(pending.skippedReason, '正在写入');

    expect(const WriteResult.applied().receiptId, isNull);
    expect(const WriteResult.skipped().skippedReason, isNull);
  });

  test('模型密钥保留签发时间与最近使用时间，撤销后仍可读回', () {
    final createdAt = DateTime.utc(2026, 12, 1, 8);
    final lastUsedAt = DateTime.utc(2026, 12, 20, 9);
    final used = ModelApiKey(
      id: 'key-1',
      name: '家里的电脑',
      prefix: 'zx_live_ab',
      revoked: false,
      createdAt: createdAt,
      lastUsedAt: lastUsedAt,
    );
    expect(used.prefix, 'zx_live_ab');
    expect(used.revoked, isFalse);
    expect(used.createdAt, createdAt);
    expect(used.lastUsedAt, lastUsedAt);

    final revoked = ModelApiKey(
      id: 'key-2',
      name: '旧电脑',
      prefix: 'zx_live_cd',
      revoked: true,
      createdAt: createdAt,
    );
    expect(revoked.revoked, isTrue);
    expect(revoked.lastUsedAt, isNull);
  });

  test('崩溃汇总按最近的在前给出条数与最近一条', () {
    expect(CrashSummary.empty.count, 0);
    expect(CrashSummary.empty.latest, isNull);
    expect(CrashSummary.empty.launches, 0);

    final newest = CrashEntry(
      at: DateTime.utc(2026, 12, 22, 10),
      kind: 'framework',
      message: '渲染失败',
      stack: '#1 build',
    );
    final older = CrashEntry(
      at: DateTime.utc(2026, 12, 21, 9),
      kind: 'platform',
      message: '异步异常',
      stack: '',
    );
    final summary = CrashSummary(launches: 3, crashes: [newest, older]);
    expect(summary.count, 2);
    expect(summary.launches, 3);
    expect(summary.latest, same(newest));
    expect(summary.latest!.kind, 'framework');
  });

  test('批改与记忆草案时间戳统一按毫秒精度序列化与比较', () {
    final withMicros = DateTime.utc(2026, 12, 22, 10, 20, 30, 456, 789);
    final grading = AttemptGrading(gradedAt: withMicros);
    expect(grading.toJson()['graded_at'], formatDateTime(withMicros));

    final draft = MemoryDraft(content: '测试', validUntil: withMicros);
    final roundTripped = MemoryDraft.fromJson(draft.toJson())!;
    expect(draft.contentId, roundTripped.contentId);

    final snapshot = MemoryDraftSnapshot.fromJson(
      MemoryDraftSnapshot.of(
        Memory(id: 'm1', content: '测试', validUntil: withMicros),
      ).toJson(),
    )!;
    expect(
      snapshot.matches(Memory(id: 'm1', content: '测试', validUntil: withMicros)),
      isTrue,
    );
  });
}
