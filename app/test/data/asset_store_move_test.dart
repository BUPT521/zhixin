import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/attachment_store.dart';

import '../support/test_db.dart';

void main() {
  test('putFile 移动已校验文件、保留未校验拦截，writeFromFile 写入缓存', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final dir = await Directory.systemTemp.createTemp('zhixin_asset_move_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final root = await rig.assets.directoryFor(rig.raw);
    final bytes = Uint8List.fromList([10, 20, 30, 40, 50]);
    final hash = AssetStore.hashBytes(bytes);

    final src = File(p.join(root.path, 'staged.bin'));
    await src.parent.create(recursive: true);
    await src.writeAsBytes(bytes);
    await rig.assets.putFile(rig.raw, hash, src, verified: true, move: true);
    expect(await src.exists(), isFalse);
    expect(await rig.assets.readBytes(rig.raw, hash), bytes);

    final cache = AttachmentCache(filesDir: () => dir.path);
    final stored = await rig.assets.fileFor(rig.raw, hash);
    final cached = await cache.writeFromFile(hash, stored, verified: true);
    expect(await cached.readAsBytes(), bytes);

    final badHash = AssetStore.hashBytes(Uint8List.fromList([9, 9, 9]));
    final badSrc = File(p.join(dir.path, 'bad.bin'));
    await badSrc.writeAsBytes([1, 2, 3]);
    await expectLater(
      rig.assets.putFile(rig.raw, badHash, badSrc, move: true),
      throwsA(isA<StateError>()),
    );
    expect(await badSrc.exists(), isFalse);
    expect(await rig.assets.verify(rig.raw, badHash), isFalse);
  });

  test('scanWithImages 一次扫表返回全部引用与图片引用', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final pdfHash = AssetStore.hashBytes([1, 2, 3]);
    final imgHash = AssetStore.hashBytes([4, 5, 6]);
    const stamp = '2026-12-25T00:00:00.000Z';
    await rig.transactions.run((txn) async {
      await txn.insertValues('material', {
        'id': 'm1',
        'title': '资料',
        'source_kind': 'pdf',
        'source_file_hash': pdfHash,
        'created_at': stamp,
        'updated_at': stamp,
      });
      await txn.insertValues('question', {
        'id': 'q1',
        'stem': '题干',
        'image_hashes_json': '["$imgHash"]',
        'created_at': stamp,
        'updated_at': stamp,
      });
    });
    final columns = await AttachmentColumns.discover(rig.raw);
    final scanned = await columns.scanWithImages(rig.raw);
    expect(scanned.all, containsAll([pdfHash, imgHash]));
    expect(scanned.images, contains(imgHash));
    expect(scanned.images, isNot(contains(pdfHash)));
  });
}
