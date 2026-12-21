import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/attachment_store.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/rules/attachments.dart';
import 'package:zhixin/domain/rules/time_format.dart';

import '../support/test_db.dart';

void main() {
  late RawDatabase db;
  late Directory root;
  late MutableTestClock clock;
  late AssetStore assets;

  setUp(() async {
    db = await openTestDb();
    root = await Directory.systemTemp.createTemp('zhixin-asset-retention-');
    clock = MutableTestClock(DateTime.utc(2026, 12, 16, 12));
    assets = AssetStore(
      filesDir: root.path,
      clock: clock.call,
      gracePeriod: Duration.zero,
    );
  });

  tearDown(() async {
    await db.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<String> put(List<int> bytes) async {
    final data = Uint8List.fromList(bytes);
    final hash = AssetStore.hashBytes(data);
    await assets.putBytes(db, hash, data);
    // 回收按文件真实修改时间与宽限期判断；用例里的时钟是固定的，写入文件时
    // 显式对齐到同一基准，避免真实时钟晚于清理时钟时文件被当成刚写入。
    await AssetStore.fileInRoot(
      p.join(root.path, assetsDirName),
      hash,
    ).setLastModified(clock());
    return hash;
  }

  Future<int> collect() async {
    final keep = await AssetStore.retainedHashes(db, now: clock());
    return assets.collectGarbage(db, keep: keep);
  }

  Future<void> insertQuestion(
    String id, {
    List<String> hashes = const [],
    DateTime? deletedAt,
  }) => insertRow(db, 'question', {
    'id': id,
    'stem': '',
    'image_hashes_json': jsonEncode(hashes),
    'created_at': formatDateTime(clock().subtract(const Duration(days: 60))),
    'updated_at': formatDateTime(clock().subtract(const Duration(days: 60))),
    if (deletedAt != null) 'deleted_at': formatDateTime(deletedAt),
  });

  Future<Set<String>> objectHashes() => assets.objectHashes(db);

  Future<bool> fileExists(String hash) =>
      AssetStore.fileInRoot(p.join(root.path, assetsDirName), hash).exists();

  test('同表新增单个与数组引用后，扫描和拉取只认本机同步列', () async {
    final first = await put([1]);
    final second = await put([2]);
    final other = await put([3]);
    final payload = {
      'cover_hash': first,
      'extra_hashes_json': '  ${jsonEncode([second, second])}',
      'future_hash': other,
      'stem': jsonEncode({'nested_hash': other}),
    };
    final before = await AttachmentColumns.discover(db);
    expect(before.inPayload('question', payload), isEmpty);
    await db.execute('ALTER TABLE question ADD COLUMN cover_hash TEXT');
    await db.execute('ALTER TABLE question ADD COLUMN extra_hashes_json TEXT');
    await db.execute('ALTER TABLE app_meta ADD COLUMN cover_hash TEXT');
    final columns = await AttachmentColumns.discover(db);
    expect(columns.inPayload('question', payload).toSet(), {first, second});
    expect(columns.inPayload('app_meta', payload), isEmpty);
    expect(columns.inPayload('future_table', payload), isEmpty);
    await insertQuestion('extra');
    await db.execute(
      'UPDATE question SET cover_hash = ?, extra_hashes_json = ?, stem = ?',
      [first, payload['extra_hashes_json'], payload['stem']],
    );
    expect(await AssetStore.currentHashes(db), {first, second});
    expect(await retainedImageReferences(db, now: clock()), isEmpty);
    expect(await collect(), 1);
    expect(await assets.verify(db, first), isTrue);
    expect(await assets.verify(db, second), isTrue);
    await db.execute('UPDATE question SET deleted_at = ?', [
      formatDateTime(clock()),
    ]);
    expect(await AssetStore.currentHashes(db), isEmpty);
    expect(await AssetStore.retainedHashes(db, now: clock()), {first, second});
  });

  test('未删除、保留期内与未确认删除的附件保留，过期且已确认的才回收', () async {
    final live = await put([1]);
    final trashed = await put([2]);
    final expired = await put([3]);
    final pending = await put([4]);
    final orphan = await put([5]);

    final now = clock();
    await insertQuestion('q-live', hashes: [live]);
    await insertQuestion(
      'q-trashed',
      hashes: [trashed],
      deletedAt: now.subtract(const Duration(days: 10)),
    );
    await insertQuestion(
      'q-expired',
      hashes: [expired],
      deletedAt: now.subtract(const Duration(days: 40)),
    );
    await insertQuestion(
      'q-pending',
      hashes: [pending],
      deletedAt: now.subtract(const Duration(days: 40)),
    );
    await insertRow(db, 'sync_outbox', {
      'table_name': 'question',
      'row_id': 'q-pending',
      'queued_at': formatDateTime(now),
    });

    // 文件写入时间早于清理时的时钟，宽限期为零才可回收。
    clock.now = now.add(const Duration(days: 2));
    final removed = await collect();

    expect(removed, 2, reason: '只有过期且已确认的附件与无引用的孤儿被回收');
    expect(await objectHashes(), containsAll(<String>[live, trashed, pending]));
    expect(await objectHashes(), isNot(contains(expired)));
    expect(await objectHashes(), isNot(contains(orphan)));
    expect(await fileExists(live), isTrue);
    expect(await fileExists(pending), isTrue);
    expect(await fileExists(expired), isFalse);
    expect(await fileExists(orphan), isFalse);
  });

  test('共享附件在仍有一行保活时保留，最后一处过期后才回收', () async {
    final shared = await put([7]);
    final now = clock();
    await insertQuestion('q-live', hashes: [shared]);
    await insertQuestion(
      'q-old',
      hashes: [shared],
      deletedAt: now.subtract(const Duration(days: 40)),
    );

    clock.now = now.add(const Duration(days: 2));
    await collect();
    expect(await objectHashes(), contains(shared));

    await db.execute("DELETE FROM question WHERE id = 'q-live'");
    final removed = await collect();
    expect(removed, 1);
    expect(await objectHashes(), isEmpty);
    expect(await fileExists(shared), isFalse);
  });

  test('材料源文件与材料页图片按同一保活规则处理', () async {
    final sourceLive = await put([11]);
    final sourceOld = await put([12]);
    final pageOld = await put([13]);
    final now = clock();
    await insertRow(db, 'material', {
      'id': 'mat-live',
      'title': '讲义',
      'source_kind': 'pdf',
      'source_file_hash': sourceLive,
      'created_at': formatDateTime(now),
      'updated_at': formatDateTime(now),
    });
    await insertRow(db, 'material', {
      'id': 'mat-old',
      'title': '旧讲义',
      'source_kind': 'pdf',
      'source_file_hash': sourceOld,
      'created_at': formatDateTime(now.subtract(const Duration(days: 60))),
      'updated_at': formatDateTime(now.subtract(const Duration(days: 60))),
      'deleted_at': formatDateTime(now.subtract(const Duration(days: 40))),
    });
    await insertRow(db, 'material_page', {
      'id': 'page-old',
      'material_id': 'mat-old',
      'page_no': 1,
      'content': '',
      'image_hashes_json': jsonEncode([pageOld]),
      'created_at': formatDateTime(now.subtract(const Duration(days: 60))),
      'updated_at': formatDateTime(now.subtract(const Duration(days: 60))),
      'deleted_at': formatDateTime(now.subtract(const Duration(days: 40))),
    });

    clock.now = now.add(const Duration(days: 2));
    await collect();

    expect(await objectHashes(), {sourceLive});
    expect(await fileExists(sourceLive), isTrue);
    expect(await fileExists(sourceOld), isFalse);
    expect(await fileExists(pageOld), isFalse);
  });

  test('保留期按整 14 天算，边界当天仍保留', () async {
    final boundary = await put([21]);
    final stale = await put([22]);
    clock.now = clock().add(const Duration(days: 2));
    final now = clock();
    await insertQuestion(
      'q-boundary',
      hashes: [boundary],
      deletedAt: now.subtract(trashRetention),
    );
    await insertQuestion(
      'q-stale',
      hashes: [stale],
      deletedAt: now
          .subtract(trashRetention)
          .subtract(const Duration(seconds: 1)),
    );

    await collect();

    expect(await objectHashes(), {boundary});
  });

  test('重复清理是幂等的', () async {
    final hash = await put([31]);
    await insertQuestion(
      'q-old',
      hashes: [hash],
      deletedAt: clock().subtract(const Duration(days: 40)),
    );

    clock.now = clock().add(const Duration(days: 2));
    expect(await collect(), 1);
    expect(await collect(), 0);
    expect(await AssetStore.retainedHashes(db, now: clock()), isEmpty);
  });

  test('缓存重建跳过已经回收的过期回收站图片', () async {
    final now = clock();
    final released = AssetStore.hashBytes(Uint8List.fromList([41]));
    await insertQuestion(
      'q-expired',
      hashes: [released],
      deletedAt: now.subtract(const Duration(days: 40)),
    );

    final cache = AttachmentCache(filesDir: () => root.path, clock: clock.call);
    // 过期的行不再要求原件，重建不能因为读不到而整体失败。
    await cache.rebuild(db, assets);
    expect(await File(cache.pathFor(released)).exists(), isFalse);
  });
}
