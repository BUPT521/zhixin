import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

/// 索引目录名：与 `ZvecVectorIndex.open` 对索引键取前 16 位十六进制一致。
String _collectionDirName(EmbeddingModelSpec spec) =>
    sha256.convert(utf8.encode(spec.indexKey)).toString().substring(0, 16);

void main() {
  group('materialPageId', () {
    test('按材料编号与页码推出确定性主键，同输入永远相同', () {
      const materialId = '0193f0e2-8c3a-7d1f-9b52-6e2a4f0c8d31';
      final first = materialPageId(materialId, 1);
      expect(first, materialPageId(materialId, 1));
      expect(first, isNot(materialPageId(materialId, 2)));
      expect(first, isNot(materialPageId('other-material', 1)));
      expect(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-'
          r'[0-9a-f]{12}$',
        ).hasMatch(first),
        isTrue,
        reason: '页主键是 RFC 4122 UUIDv5 文本',
      );
    });

    test('与投影使用的 uuidV5 名字一致，样本库升级得到同一批主键', () {
      // schema_upgrade 的 _projectToV43 用 `material_page|<材料>|<页码>` 重算页主键；
      // 这里把同一条规则写死，防止纯函数与投影各写一套。
      const materialId = '0193f0e2-8c3a-7d1f-9b52-6e2a4f0c8d31';
      for (final pageNo in [1, 2, 7, 120]) {
        expect(
          materialPageId(materialId, pageNo),
          uuidV5('material_page|$materialId|$pageNo'),
        );
      }
    });
  });

  group('EvidenceId', () {
    test('对象引用写成 <表名>/<id>，材料页用页主键', () {
      const materialId = '0193f0e2-8c3a-7d1f-9b52-6e2a4f0c8d31';
      final page = EvidenceId.materialPage(materialId, 7);
      expect(page.value, 'material_page/${materialPageId(materialId, 7)}');
      expect(page.kind, 'material_page');
      expect(page.pageId, materialPageId(materialId, 7));
      expect(page.primaryId, page.pageId);

      expect(EvidenceId.message('m-1').value, 'message/m-1');
      expect(EvidenceId.question('q-1').value, 'question/q-1');
      expect(EvidenceId.attempt('a-1').value, 'attempt/a-1');
      expect(EvidenceId.conversation('c-1').value, 'conversation/c-1');
      expect(EvidenceId.message('m-1').pageId, isNull);
    });

    test('tryParse 只认新格式，旧坐标写法与不完整写法都返回空', () {
      expect(EvidenceId.tryParse('material_page/page-1')?.pageId, 'page-1');
      expect(EvidenceId.tryParse('message/m-1')?.primaryId, 'm-1');
      expect(EvidenceId.tryParse('question/q-1')?.kind, 'question');
      expect(EvidenceId.tryParse('attempt/a-1')?.kind, 'attempt');
      expect(EvidenceId.tryParse('conversation/c-1')?.kind, 'conversation');

      // 升级前的写法、记忆来源键、表名不认识、编号为空与两段斜杠都不成立。
      expect(EvidenceId.tryParse('material_page:mat-1:7'), isNull);
      expect(EvidenceId.tryParse('memory:mem-1'), isNull);
      expect(EvidenceId.tryParse('unknown/1'), isNull);
      expect(EvidenceId.tryParse('material_page/'), isNull);
      expect(EvidenceId.tryParse('/page-1'), isNull);
      expect(EvidenceId.tryParse('material_page/page/1'), isNull);
      expect(EvidenceId.tryParse(''), isNull);
    });

    test('来源键还原定位：材料页带页主键，其余带记录主键', () {
      final page = locatorForSourceKey('material_page/page-1');
      expect(page, isNotNull);
      expect(page!.kind, 'material_page');
      expect(page.pageId, 'page-1');
      expect(page.materialId, isNull, reason: '索引不再保存材料的坐标');
      expect(page.pageNo, isNull);

      final message = locatorForSourceKey('message/m-1');
      expect(message!.kind, 'message');
      expect(message.messageId, 'm-1');

      final answer = locatorForSourceKey('attempt/a-1');
      expect(answer!.kind, 'answer');
      expect(answer.attemptId, 'a-1');

      final question = locatorForSourceKey('question/q-1');
      expect(question!.kind, 'question');
      expect(question.questionId, 'q-1');

      // 旧坐标写法不再还原成定位；记忆来源键按前缀单独处理。
      expect(locatorForSourceKey('material_page:mat-1:7'), isNull);
      expect(locatorForSourceKey('memory:mem-1')?.kind, 'memory');
    });
  });

  group('文本处理版本 v5', () {
    test('版本常量与索引键一起变化，旧 collection 目录不再打开', () {
      expect(semanticTextVersion, 'zhixin-text-v5');

      const current = EmbeddingModelSpec(id: 'zhixin-embedding', dim: 1024);
      final previous = EmbeddingModelSpec.fromJson({
        'id': 'zhixin-embedding',
        'dim': 1024,
        'text_version': 'zhixin-text-v4',
      })!;
      expect(current.indexKey, 'server:zhixin-embedding|1024|zhixin-text-v5');
      expect(previous.indexKey, 'server:zhixin-embedding|1024|zhixin-text-v4');
      expect(previous.indexKey, isNot(current.indexKey));
      expect(
        _collectionDirName(previous),
        isNot(_collectionDirName(current)),
        reason: '索引键参与 collection 目录名，v4 建的集合不会被 v5 打开',
      );
    });

    test('保存的设置缺 text_version 时按当前版本读取，旧集合因此不命中', () {
      const spec = EmbeddingModelSpec(id: 'zhixin-embedding', dim: 1024);
      final restored = EmbeddingModelSpec.fromJson({
        'id': spec.id,
        'dim': spec.dim,
      })!;
      expect(restored.textVersion, semanticTextVersion);
      expect(restored.indexKey, spec.indexKey);
    });
  });
}
