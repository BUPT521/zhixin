import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/attachment_store.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/revisions/asset_store.dart';
import 'package:zhixin/domain/models/revision_models.dart';

import '../support/test_db.dart';

import 'package:zhixin/data/db/sql.dart';

void main() {
  late RawDatabase db;
  late Directory root;

  setUp(() async {
    db = await openTestDb();
    root = await Directory.systemTemp.createTemp('zhixin-attachment-store-');
  });

  tearDown(() async {
    await db.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('启动清理仅删除数据库不再引用的图片', () async {
    const conversationId = 'conv-1';
    await insertRow(db, 'conversation', {
      'id': conversationId,
      'entry_kind': 'photo',
      'created_at': '2026-11-08 09:00:00',
      'updated_at': '2026-11-08 09:00:00',
    });
    await insertRow(db, 'message', {
      'id': 'msg-1',
      'conversation_id': conversationId,
      'role': 'user',
      'content': '',
      'image_hashes_json': '["kept.jpg"]',
      'created_at': '2026-11-08 09:00:00',
    });
    final images = Directory('${root.path}/question_images');
    await images.create(recursive: true);
    final kept = File('${images.path}/kept.jpg');
    final orphan = File('${images.path}/orphan.jpg');
    await kept.writeAsBytes([1]);
    await orphan.writeAsBytes([2]);

    await AttachmentStore(filesDir: root.path).cleanupUnreferenced(db);

    expect(await kept.exists(), isTrue);
    expect(await orphan.exists(), isFalse);
  });

  test('候选回收保留仍被引用的图片且不扫描其他文件', () async {
    const conversationId = 'conv-1';
    await insertRow(db, 'conversation', {
      'id': conversationId,
      'entry_kind': 'photo',
      'created_at': '2026-11-08 09:00:00',
      'updated_at': '2026-11-08 09:00:00',
    });
    await insertRow(db, 'message', {
      'id': 'msg-1',
      'conversation_id': conversationId,
      'role': 'user',
      'content': '',
      'image_hashes_json': '["shared.jpg"]',
      'created_at': '2026-11-08 09:00:00',
    });
    final images = Directory('${root.path}/question_images');
    await images.create(recursive: true);
    final shared = File('${images.path}/shared.jpg');
    final orphan = File('${images.path}/orphan.jpg');
    final unrelated = File('${images.path}/unrelated.jpg');
    await shared.writeAsBytes([1]);
    await orphan.writeAsBytes([2]);
    await unrelated.writeAsBytes([3]);

    await AttachmentStore(filesDir: root.path)
        .cleanupCandidates(db, ['shared.jpg', 'orphan.jpg']);

    expect(await shared.exists(), isTrue);
    expect(await orphan.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
  });

  group('拉取时服务端缺少附件的降级', () {
    final gone = 'a' * 64;
    final kept = 'b' * 64;

    RevisionChange change(
      String table,
      String rowKey,
      Map<String, Object?> after,
    ) => RevisionChange(
      commitId: 1,
      seq: 1,
      table: table,
      rowKey: rowKey,
      op: ChangeOp.insert,
      after: {
        for (final entry in after.entries)
          entry.key: RevisionValue.of(entry.value),
      },
    );

    test('没有缺失的附件时原样返回', () {
      final changes = [
        change('material', 'm1', {'source_file_hash': gone}),
      ];
      final result = AssetStore.withoutMissingAssets(changes, const {});
      expect(result.changes, same(changes));
      expect(result.degraded, 0);
    });

    test('材料行的文件名与文件哈希成对置空，其余列保留', () {
      final result = AssetStore.withoutMissingAssets(
        [
          change('material', 'm1', {
            'title': '讲义',
            'source_file_name': 'm1.pdf',
            'source_file_hash': gone,
          }),
        ],
        {gone},
      );
      expect(result.degraded, 1);
      final after = result.changes.single.after!;
      expect(after['title']!.value, '讲义');
      expect(after['source_file_name']!.isNull, isTrue);
      expect(after['source_file_hash']!.isNull, isTrue);
    });

    test('消息的图片数组只去掉缺失的那几项，一项不剩时置空', () {
      final result = AssetStore.withoutMissingAssets(
        [
          change('message', 'msg1', {
            'image_hashes_json': '["$gone", "$kept"]',
          }),
          change('message', 'msg2', {'image_hashes_json': '["$gone"]'}),
        ],
        {gone},
      );
      expect(result.degraded, 2);
      expect(result.changes[0].after!['image_hashes_json']!.value, '["$kept"]');
      expect(result.changes[1].after!['image_hashes_json']!.isNull, isTrue);
    });

    test('没有引用缺失附件的提交不受影响', () {
      final result = AssetStore.withoutMissingAssets(
        [
          change('material', 'm2', {'title': '另一份', 'source_file_hash': kept}),
        ],
        {gone},
      );
      expect(result.degraded, 0);
      expect(result.changes.single.after!['source_file_hash']!.value, kept);
    });
  });
}
