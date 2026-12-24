import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/attachment_store.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:drift/drift.dart' show DatabaseConnectionUser;

import '../support/test_db.dart';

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

  test('空缓存不扫描引用，读取同步表的附件列只查询一次', () async {
    await Directory('${root.path}/question_images').create();
    final executor = _LateReferenceExecutor(db, afterFirstScan: () async {});
    await AttachmentStore(filesDir: root.path).cleanupUnreferenced(executor);
    expect(executor.queries, 0);
    final columns = await AttachmentColumns.discover(executor);
    expect(executor.queries, 1);
    expect(columns.inPayload('material', {'source_file_hash': 'source'}), [
      'source',
    ]);
    expect(columns.inPayload('question', {'image_hashes_json': '["a","b"]'}), [
      'a',
      'b',
    ]);
  });

  test('启动清理仅删除数据库不再引用的图片', () async {
    const conversationId = 'conv-1';
    await insertRow(db, 'conversation', {
      'id': conversationId,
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
      'updated_at': '2026-11-08 09:00:00',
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
      'updated_at': '2026-11-08 09:00:00',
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

  test('仅材料页引用的缓存图片不会被启动清理删除', () async {
    await insertRow(db, 'material', {
      'id': 'mat-1',
      'title': '讲义',
      'source_kind': 'text',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await insertRow(db, 'material_page', {
      'id': 'page-1',
      'material_id': 'mat-1',
      'page_no': 1,
      'content': '第一页',
      'image_hashes_json': '["page-image.jpg"]',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    final images = Directory('${root.path}/question_images');
    await images.create(recursive: true);
    final kept = File('${images.path}/page-image.jpg');
    final orphan = File('${images.path}/orphan.jpg');
    await kept.writeAsBytes([1]);
    await orphan.writeAsBytes([2]);

    await AttachmentStore(filesDir: root.path).cleanupUnreferenced(db);

    expect(await kept.exists(), isTrue);
    expect(await orphan.exists(), isFalse);
  });

  test('三处共用图片在最后一处引用移除前保留，软删除也计入', () async {
    const image = 'shared.jpg';
    await insertRow(db, 'conversation', {
      'id': 'conv-1',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await insertRow(db, 'message', {
      'id': 'msg-1',
      'conversation_id': 'conv-1',
      'role': 'user',
      'content': '',
      'image_hashes_json': '["$image"]',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await insertRow(db, 'question', {
      'id': 'q-1',
      'stem': '',
      'image_hashes_json': '["$image"]',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await insertRow(db, 'material', {
      'id': 'mat-1',
      'title': '讲义',
      'source_kind': 'text',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await insertRow(db, 'material_page', {
      'id': 'page-1',
      'material_id': 'mat-1',
      'page_no': 1,
      'content': '',
      'image_hashes_json': '["$image"]',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    final images = Directory('${root.path}/question_images');
    await images.create(recursive: true);
    final shared = File('${images.path}/$image');
    await shared.writeAsBytes([1]);

    final store = AttachmentStore(
      filesDir: root.path,
      clock: () => DateTime.utc(2026, 12, 16, 12),
    );
    await store.cleanupUnreferenced(db);
    expect(await shared.exists(), isTrue);

    const deletedAt = '2026-12-16 10:00:00';
    await db.execute("UPDATE message SET deleted_at = ? WHERE id = 'msg-1'", [
      deletedAt,
    ]);
    await db.execute("UPDATE question SET deleted_at = ? WHERE id = 'q-1'", [
      deletedAt,
    ]);
    await db.execute(
      "UPDATE material_page SET deleted_at = ? WHERE id = 'page-1'",
      [deletedAt],
    );
    await store.cleanupUnreferenced(db);
    expect(await shared.exists(), isTrue, reason: '回收站保留期内仍可恢复图片');

    await db.execute("DELETE FROM message WHERE id = 'msg-1'");
    await db.execute("DELETE FROM question WHERE id = 'q-1'");
    await db.execute("DELETE FROM material_page WHERE id = 'page-1'");
    await store.cleanupUnreferenced(db);
    expect(await shared.exists(), isFalse);
  });

  test('缓存写入到事务提交前受保护，提交后才可清理', () async {
    final cache = AttachmentCache(
      filesDir: () => root.path,
      clock: () => DateTime.utc(2026, 12, 16, 12),
    );
    final bytes = Uint8List.fromList([7, 8, 9]);
    final source = File('${root.path}/来源图片.bin');
    await source.writeAsBytes(bytes);
    final ingested = await cache.ingest([source.path]);
    final hash = AssetStore.hashBytes(bytes);
    final cached = File(cache.pathFor(hash));
    expect(await cached.exists(), isTrue);

    final store = AttachmentStore(
      filesDir: root.path,
      isProtected: cache.protects,
    );
    await store.cleanupUnreferenced(db);
    expect(await cached.exists(), isTrue, reason: '消息还没有提交，缓存文件不能被清理');

    ingested.markSettled();
    await store.cleanupUnreferenced(db);
    expect(await cached.exists(), isFalse);
  });

  test('缓存重建纳入材料页与回收站中的图片', () async {
    final bytes = Uint8List.fromList([11, 22, 33]);
    final hash = AssetStore.hashBytes(bytes);
    final assets = AssetStore(filesDir: root.path);
    await assets.putBytes(db, hash, bytes);
    await insertRow(db, 'material', {
      'id': 'mat-1',
      'title': '讲义',
      'source_kind': 'text',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await insertRow(db, 'material_page', {
      'id': 'page-1',
      'material_id': 'mat-1',
      'page_no': 1,
      'content': '',
      'image_hashes_json': '["$hash"]',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
      'deleted_at': '2026-12-16 10:00:00',
    });

    final cache = AttachmentCache(
      filesDir: () => root.path,
      clock: () => DateTime.utc(2026, 12, 16, 12),
    );
    await cache.rebuild(db, assets);

    expect(await File(cache.pathFor(hash)).exists(), isTrue);
  });

  test('备份保留回收站图片，同步默认只算未删除行', () async {
    final hash = List.filled(64, 'a').join();
    await insertRow(db, 'question', {
      'id': 'q-deleted',
      'stem': '',
      'image_hashes_json': '["$hash"]',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
      'deleted_at': '2026-12-16 10:00:00',
    });

    expect(await AssetStore.currentHashes(db), isNot(contains(hash)));
    expect(
      await AssetStore.currentHashes(db, includeDeleted: true),
      contains(hash),
    );
  });

  test('扫描之后新提交的引用在删除前复核并保留缓存', () async {
    await insertRow(db, 'material', {
      'id': 'mat-late',
      'title': '讲义',
      'source_kind': 'text',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    final images = Directory('${root.path}/question_images');
    await images.create(recursive: true);
    final late = File('${images.path}/late.jpg');
    await late.writeAsBytes([3]);

    // 第一次扫描完成之后、删除之前插入一条材料页引用，模拟另一处提交。
    final executor = _LateReferenceExecutor(
      db,
      afterFirstScan: () => insertRow(db, 'material_page', {
        'id': 'page-late',
        'material_id': 'mat-late',
        'page_no': 1,
        'content': '新页',
        'image_hashes_json': '["late.jpg"]',
        'created_at': '2026-12-16 10:00:00',
        'updated_at': '2026-12-16 10:00:00',
      }),
    );

    await AttachmentStore(filesDir: root.path).cleanupUnreferenced(executor);

    expect(await late.exists(), isTrue, reason: '删除前重读引用，保留刚提交的图片');
  });
}

/// 每轮引用扫描都要读一次材料页；在第二轮的材料页查询之前插入一条新引用，
/// 用来核对清理删除前的复核。按最近一次扫描的表名触发，不依赖查询总次数。
class _LateReferenceExecutor implements RawExecutor {
  _LateReferenceExecutor(this._inner, {required this.afterFirstScan});

  final RawExecutor _inner;
  final Future<void> Function() afterFirstScan;
  int _pageReads = 0;
  int queries = 0;

  @override
  DatabaseConnectionUser? get driftConnection => _inner.driftConnection;

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) =>
      _inner.execute(sql, arguments);

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    queries++;
    if (sql.contains('material_page')) {
      _pageReads++;
      if (_pageReads == 2) await afterFirstScan();
    }
    return _inner.rawQuery(sql, arguments);
  }

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _inner.selectGenerated(query);

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _inner.writeGenerated(query);
}
