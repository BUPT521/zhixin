import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/rules/attachments.dart';

import '../support/test_db.dart';

/// 附件对象的完整性：内容与哈希不符时不返回坏字节，孤儿回收只认哈希名并按
/// 宽限期删除，图片缓存重建在原件缺失或损坏时报错而不是留空文件。
void main() {
  late RawDatabase db;
  late Directory dir;

  setUp(() async {
    db = await openTestDb();
    dir = await Directory.systemTemp.createTemp('zhixin_asset_keep_');
  });

  tearDown(() async {
    await db.close();
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上句柄稍后释放，清理报错不影响断言。
    }
  });

  Future<String> seedQuestion(String hash) async {
    await insertRow(db, 'question', {
      'id': 'question-image',
      'stem': '带图题目',
      'image_hashes_json': jsonEncode([hash]),
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    return hash;
  }

  test('内容与哈希不符时不返回坏字节，verify 给出否', () async {
    final store = AssetStore(filesDir: dir.path);
    final hash = AssetStore.hashBytes(Uint8List.fromList([1, 2, 3]));
    // 直接按哈希路径写进另一份内容，模拟磁盘上的附件被改写。
    final file = AssetStore.fileInRoot(p.join(dir.path, assetsDirName), hash);
    await file.parent.create(recursive: true);
    await file.writeAsBytes([9, 9, 9], flush: true);

    await expectLater(
      store.readBytes(db, hash),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('内容与哈希不一致'),
        ),
      ),
    );
    expect(await store.verify(db, hash), isFalse);
    expect(await store.readBytes(db, AssetStore.hashBytes([4, 5])), isNull);
  });

  test('孤儿回收只认哈希名，按宽限期删除文件与空目录', () async {
    // 时钟推到两天之后：宽限期 24 小时，文件的实际修改时间都在宽限期之外。
    final store = AssetStore(
      filesDir: dir.path,
      clock: () => DateTime(2027, 1, 1),
    );
    final hash = AssetStore.hashBytes(Uint8List.fromList([7, 8, 9]));
    expect(
      await store.putBytes(db, hash, Uint8List.fromList([7, 8, 9])),
      isTrue,
    );
    final assetsRoot = p.join(dir.path, assetsDirName);
    final stray = File(p.join(assetsRoot, 'stray.tmp'))
      ..writeAsStringSync('不是附件');
    final strayNested = File(p.join(assetsRoot, 'zz', 'leftover.bin'))
      ..createSync(recursive: true)
      ..writeAsStringSync('残留');

    expect(await store.objectHashes(db), {hash});
    // 不传 keep 时按当前对象哈希保留：哈希名留下，其他文件与空目录清掉。
    final removed = await store.collectOrphanFiles(db);
    expect(removed, 2);
    expect(stray.existsSync(), isFalse);
    expect(strayNested.existsSync(), isFalse);
    expect(Directory(p.join(assetsRoot, 'zz')).existsSync(), isFalse);
    expect(
      AssetStore.fileInRoot(assetsRoot, hash).existsSync(),
      isTrue,
      reason: '被引用的附件对象不删',
    );

    // 传入空集合表示没有需要保留的对象，回收数量按对象哈希统计。
    expect(await store.collectGarbage(db, keep: const {}), 1);
    expect(AssetStore.fileInRoot(assetsRoot, hash).existsSync(), isFalse);
    expect(await store.collectOrphanFiles(db), 0);

    // 宽限期内尚未删除的对象不计入 collectGarbage 返回的已删除数。
    final freshStore = AssetStore(filesDir: dir.path);
    final freshHash = AssetStore.hashBytes(Uint8List.fromList([1, 2, 3, 4]));
    await freshStore.putBytes(db, freshHash, Uint8List.fromList([1, 2, 3, 4]));
    expect(await freshStore.collectGarbage(db, keep: const {}), 0);
    expect(AssetStore.fileInRoot(assetsRoot, freshHash).existsSync(), isTrue);
  });

  test('AttachmentCache.write 在长度相同但内容损坏时重写缓存文件', () async {
    final cache = AttachmentCache(filesDir: () => dir.path);
    final good = Uint8List.fromList([1, 2, 3, 4]);
    final hash = AssetStore.hashBytes(good);
    final target = File(cache.pathFor(hash));
    await target.parent.create(recursive: true);
    await target.writeAsBytes([9, 9, 9, 9], flush: true);

    await cache.write(hash, good);
    expect(await target.readAsBytes(), good);
  });

  test('没有指定数据目录时附件目录落在库文件旁边', () async {
    final dbPath = p.join(dir.path, 'zhixin.db');
    final fileDb = await openZhixinDatabase(path: dbPath);
    addTearDown(fileDb.close);
    final store = AssetStore();
    final bytes = Uint8List.fromList([2, 4, 6, 8]);
    final hash = AssetStore.hashBytes(bytes);

    expect(await store.putBytes(fileDb, hash, bytes), isTrue);
    final file = AssetStore.fileInRoot(p.join(dir.path, assetsDirName), hash);
    expect(file.existsSync(), isTrue, reason: '从 PRAGMA database_list 推出附件根目录');
    expect(await file.readAsBytes(), bytes);
    expect(await store.readBytes(fileDb, hash), bytes);
  });

  test('图片缓存预订在全部结算之后才解除保护', () async {
    final cache = AttachmentCache(filesDir: () => dir.path);
    final bytes = Uint8List.fromList([3, 1, 4, 1, 5]);
    final hash = AssetStore.hashBytes(bytes);
    final source = File(p.join(dir.path, 'source.jpg'))
      ..writeAsBytesSync(bytes);
    final cachedPath = cache.pathFor(hash);
    expect(cache.protects(cachedPath), isFalse);

    final first = await cache.ingest([source.path]);
    final second = await cache.ingest([source.path]);
    expect(first.refs, [hash]);
    expect(first.pending.single.hash, hash);
    expect(cache.protects(cachedPath), isTrue);
    expect(File(cachedPath).existsSync(), isTrue);

    first.markSettled();
    expect(cache.protects(cachedPath), isTrue, reason: '还有一次预订没有结算');
    second.markSettled();
    expect(cache.protects(cachedPath), isFalse);
  });

  test('同一批里内容相同的两张图片只写一次，读不到的路径原样留下', () async {
    final cache = AttachmentCache(filesDir: () => dir.path);
    final bytes = Uint8List.fromList([6, 2, 8, 0]);
    final hash = AssetStore.hashBytes(bytes);
    final first = File(p.join(dir.path, 'a.jpg'))..writeAsBytesSync(bytes);
    final second = File(p.join(dir.path, 'b.jpg'))..writeAsBytesSync(bytes);
    final missing = p.join(dir.path, 'not-there.jpg');

    final batch = await cache.ingest([first.path, second.path, missing]);
    expect(batch.refs, [hash, missing]);
    expect(batch.pending, hasLength(1));
    batch.markSettled();
    expect(cache.protects(cache.pathFor(hash)), isFalse);
  });

  test('缓存重建从有效原件修复截断与等长损坏的图片', () async {
    final store = AssetStore(filesDir: dir.path);
    final cache = AttachmentCache(filesDir: () => dir.path);
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final hash = await seedQuestion(AssetStore.hashBytes(bytes));
    await store.putBytes(db, hash, bytes);
    final cached = await cache.write(hash, bytes);
    for (final damaged in [
      [1, 2],
      [1, 2, 3, 0],
    ]) {
      await cached.writeAsBytes(damaged, flush: true);
      await cache.rebuild(db, store);
      expect(await cached.readAsBytes(), bytes);
    }
    expect(await store.verify(db, hash), isTrue);
  });

  test('缓存重建在原件缺失或损坏时报错，不写坏文件', () async {
    final store = AssetStore(filesDir: dir.path);
    final cache = AttachmentCache(
      filesDir: () => dir.path,
      clock: () => DateTime(2026, 12, 22, 10),
    );
    final bytes = Uint8List.fromList([1, 1, 2, 3, 5, 8]);
    final hash = await seedQuestion(AssetStore.hashBytes(bytes));
    final cachedFile = File(cache.pathFor(hash));
    expect(cachedFile.existsSync(), isFalse);

    await expectLater(
      cache.rebuild(db, store),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('图片附件缺失'),
        ),
      ),
    );
    expect(cachedFile.existsSync(), isFalse);

    // 原件先写进对象目录：重建把同一份内容写进图片缓存。
    await store.putBytes(db, hash, bytes);
    await cache.rebuild(db, store);
    expect(await cachedFile.readAsBytes(), bytes);

    // 原件长度相同但内容损坏时，已有缓存仍可用，缺失的缓存不能用坏原件补建。
    final corrupted = AssetStore.fileInRoot(
      p.join(dir.path, assetsDirName),
      hash,
    );
    await corrupted.writeAsBytes(Uint8List(bytes.length), flush: true);
    await cache.rebuild(db, store);
    expect(await cachedFile.readAsBytes(), bytes);
    await cachedFile.delete();
    await expectLater(
      cache.rebuild(db, store),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('内容与哈希不一致'),
        ),
      ),
    );
    expect(cachedFile.existsSync(), isFalse);
  });
}
