import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/backup_manifest.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/backup/restore_journal.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/restore_inspection.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/attachments.dart';
import 'package:zhixin/domain/rules/package_budget.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

/// 造一条有作答的学习记录，用作导出与恢复的数据标记。
Future<String> _captureRecord(RawDatabase db, String stem) async {
  final questions = QuestionRepository(db);
  final id = await questions.create(stem: stem);
  await AttemptRepository(db).ensureOpen(id);
  return id;
}

Future<String?> _recordStem(RawDatabase db, String id) async =>
    (await QuestionRepository(db).byId(id))?.stem;

/// 按当前格式造一份数据包：清单、库文件与分片附件。
Future<Uint8List> _packageBytes(String dbPath, List<List<int>> assets) async {
  final entries = <String, List<int>>{
    for (final bytes in assets)
      assetZipPath(sha256.convert(bytes).toString()): bytes,
  };
  final manifest = BackupManifest(
    schemaVersion: zhixinSchemaVersion,
    appVersion: 'test',
    exportedAt: DateTime.utc(2026, 11, 6).toIso8601String(),
    assetCount: entries.length,
    assets: {
      for (final entry in entries.entries)
        entry.key: sha256.convert(entry.value).toString(),
    },
  );
  final archive = Archive()
    ..addFile(
      ArchiveFile.bytes(
        manifestEntryName,
        utf8.encode(jsonEncode(manifest.toJson())),
      ),
    )
    ..addFile(ArchiveFile.bytes(dbEntryName, await File(dbPath).readAsBytes()));
  for (final entry in entries.entries) {
    archive.addFile(
      ArchiveFile.bytes(entry.key, Uint8List.fromList(entry.value)),
    );
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

/// 一份只用于失败路径的预检产物：库字节打不开，行数为空。
RestoreInspection _brokenInspection(Directory dir) {
  final stage = Directory(p.join(dir.path, '${restoreStagingPrefix}broken'))
    ..createSync();
  final database = File(p.join(stage.path, 'broken-staged.db'));
  database.writeAsBytesSync([1, 2, 3, 4]);
  return RestoreInspection(
    schemaVersion: zhixinSchemaVersion,
    appVersion: 'test',
    exportedAt: DateTime.utc(2026, 11, 7).toIso8601String(),
    stagingDirectory: stage.path,
    databasePath: database.path,
    databaseByteLength: 4,
    databaseSha256: sha256.convert([1, 2, 3, 4]).toString(),
    expectedRows: const {},
  );
}

void main() {
  test('导出数据包能在新目录恢复，题目、讨论与归属一起带回', () async {
    final dir1 = await Directory.systemTemp.createTemp('zhixin_export_');
    final dir2 = await Directory.systemTemp.createTemp('zhixin_restore_');
    addTearDown(() async {
      for (final dir in [dir1, dir2]) {
        try {
          if (await dir.exists()) await dir.delete(recursive: true);
        } on FileSystemException {
          // Windows 临时句柄稍后释放时忽略清理报错。
        }
      }
    });

    final path1 = '${dir1.path}/zhixin.db';
    final db1 = await openZhixinDatabase(path: path1);
    final recordId = await _captureRecord(db1, '导出前的题目');
    final ratedId = await QuestionRepository(db1)
        .create(stem: '明确标记为未掌握的题目', mastery: QuestionMastery.unmastered);
    final goalId = 'goal-1';
    await insertRow(db1, 'tag', {
      'id': goalId,
      'name': '概率论期末',
      'created_at': '2026-11-06 09:00:00',
      'updated_at': '2026-11-06 09:00:00',
    });
    final materialId = 'mat-1';
    await insertRow(db1, 'material', {
      'id': materialId,
      'title': '概率论课件',
      'source_kind': 'pdf',
      'created_at': '2026-11-06 08:00:00',
      'updated_at': '2026-11-06 08:00:00',
    });
    await insertRow(db1, 'link', {
      'id': 'link-material-tag',
      'kind': 'tag',
      'source_table': 'material',
      'source_id': materialId,
      'target_table': 'tag',
      'target_id': goalId,
      'created_at': '2026-11-06 08:00:00',
      'updated_at': '2026-11-06 08:00:00',
    });
    await insertRow(db1, 'material_page', {
      'id': 'page-1',
      'material_id': materialId,
      'page_no': 12,
      'label': '条件概率',
      'content': '条件概率的定义与乘法公式。',
      'created_at': '2026-11-06 08:00:00',
      'updated_at': '2026-11-06 08:00:00',
    });
    final imageBytes = Uint8List.fromList([4, 5, 6]);
    final imageHash = AssetStore.hashBytes(imageBytes);
    await AssetStore(filesDir: dir1.path).putBytes(db1, imageHash, imageBytes);
    final conversationId = 'conv-1';
    await insertRow(db1, 'conversation', {
      'id': conversationId,
      'title': '为什么这里需要独立性',
      'created_at': '2026-11-06 09:00:00',
      'updated_at': '2026-11-06 09:05:00',
    });
    for (final link in [
      (
        id: 'link-conversation-tag',
        kind: 'tag',
        targetTable: 'tag',
        targetId: goalId,
      ),
      (
        id: 'link-conversation-about',
        kind: 'about',
        targetTable: 'material',
        targetId: materialId,
      ),
    ]) {
      await insertRow(db1, 'link', {
        'id': link.id,
        'kind': link.kind,
        'source_table': 'conversation',
        'source_id': conversationId,
        'target_table': link.targetTable,
        'target_id': link.targetId,
        'created_at': '2026-11-06 09:00:00',
        'updated_at': '2026-11-06 09:00:00',
      });
    }
    await insertRow(db1, 'message', {
      'id': 'msg-1',
      'conversation_id': conversationId,
      'role': 'user',
      'content': '为什么这里需要独立性',
      'image_hashes_json': '["$imageHash"]',
      'created_at': '2026-11-06 09:00:00',
      'updated_at': '2026-11-06 09:00:00',
    });
    await insertRow(db1, 'plan_item', {
      'id': 'item-1',
      'title': '重做第 8 题',
      'status': 'todo',
      'start_at': '2026-11-07T00:00:00.000Z',
      'created_at': '2026-11-06 09:06:00',
      'updated_at': '2026-11-06 09:06:00',
    });
    await insertRow(db1, 'link', {
      'id': 'link-item-question',
      'kind': 'about',
      'source_table': 'plan_item',
      'source_id': 'item-1',
      'target_table': 'question',
      'target_id': recordId,
      'created_at': '2026-11-06 09:06:00',
      'updated_at': '2026-11-06 09:06:00',
    });

    final service1 = DataPackageService(
      filesDir: dir1.path,
      dbPath: path1,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    await db1.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final bytes = await service1.exportPackage();
    final inspection = await service1.inspectPackage(bytes);
    final stagingDirectory = inspection.stagingDirectory;
    expect(inspection.schemaVersion, zhixinSchemaVersion);
    expect(inspection.exportedAt, isNotEmpty);
    expect(inspection.rowCount, greaterThan(0));
    await db1.close();

    final path2 = '${dir2.path}/zhixin.db';
    final db2 = await openZhixinDatabase(path: path2);
    final service2 = DataPackageService(
      filesDir: dir2.path,
      dbPath: path2,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    final restored = await service2.restorePackage(
      inspection,
      currentDb: db2,
      openDb: () => openZhixinDatabase(path: path2),
    );
    addTearDown(restored.close);
    expect(
      await Directory(stagingDirectory).exists(),
      isFalse,
      reason: '恢复成功后清理预检暂存目录',
    );

    expect(await _recordStem(restored, recordId), '导出前的题目');
    final restoredQuestions = QuestionRepository(restored);
    expect(
      (await restoredQuestions.byId(recordId))!.mastery,
      QuestionMastery.unrated,
    );
    expect(
      (await restoredQuestions.byId(ratedId))!.mastery,
      QuestionMastery.unmastered,
    );

    final conversations = await selectRows(restored, 'conversation');
    expect(conversations, hasLength(1));
    final discussion = conversations.single;
    expect(discussion['title'], '为什么这里需要独立性');
    final discussionLinks = await selectRows(
      restored,
      'link',
      where: "source_table = 'conversation' AND source_id = ?",
      whereArgs: [discussion['id']],
    );
    expect(
      discussionLinks.map((link) => '${link['kind']}/${link['target_id']}'),
      containsAll(['tag/$goalId', 'about/$materialId']),
    );

    final pages = await selectRows(restored, 'material_page');
    expect(pages, hasLength(1));
    expect(pages.first['content'], '条件概率的定义与乘法公式。');

    final messages = await selectRows(restored, 'message');
    expect(messages, hasLength(1));
    final imageMessage = messages.single;

    // 附件随包恢复，数据库里仍只存内容哈希。
    final targetAssets = AssetStore(filesDir: dir2.path);
    expect(await targetAssets.verify(restored, imageHash), isTrue);
    expect(await targetAssets.readBytes(restored, imageHash), imageBytes);
    expect(imageMessage['image_hashes_json'], '["$imageHash"]');

    final tasks = TaskRepository(restored);
    expect((await tasks.goalById(goalId))?.active, isTrue);
    final items = await tasks.items();
    expect(items, hasLength(1));
    expect(items.single.questionId, recordId);
    expect(items.single.status, PlanItemStatus.todo);
    expect(items.single.startAt, DateTime.utc(2026, 11, 7));
  });

  test('恢复中断后按阶段记录回到恢复前的库', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_interrupt_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/zhixin.db';
    final db = await openZhixinDatabase(path: path);
    final recordId = await _captureRecord(db, '恢复前的题目');
    await db.close();

    // 模拟“替换之后进程结束”：正式库已经是包里的另一份数据，
    // 回滚目录里留着恢复前的库，阶段记录停在 replacing。
    final snapshotDir = Directory('${dir.path}/.restore-1');
    await snapshotDir.create(recursive: true);
    await File(path).copy('${snapshotDir.path}/$dbEntryName');
    await Directory('${snapshotDir.path}/$questionImagesDirName')
        .create(recursive: true);

    final incomingDb = await openZhixinDatabase(
      path: '${dir.path}/incoming.db',
    );
    await _captureRecord(incomingDb, '替换后的题目');
    await incomingDb.close();
    await File('${dir.path}/incoming.db').copy(path);

    // 半成品文件也留一个，启动时应当被清掉。
    await File('${dir.path}/incoming.db').copy('$path.incoming');

    await RestoreJournal(dir.path).write(
      RestoreJournalEntry(
        stage: RestoreStage.replacing,
        rollbackDir: snapshotDir.path,
        startedAt: '2026-11-07T00:00:00Z',
        manifestSchemaVersion: zhixinSchemaVersion,
      ),
    );

    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: path,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    final rolledBack = await service.recoverInterruptedRestore();
    expect(rolledBack, isTrue);
    expect(await RestoreJournal(dir.path).read(), isNull);
    expect(await snapshotDir.exists(), isFalse);
    expect(await File('$path.incoming').exists(), isFalse);

    final recovered = await openZhixinDatabase(path: path);
    addTearDown(recovered.close);
    expect(await _recordStem(recovered, recordId), '恢复前的题目');
  });

  test('阶段记录尚未创建就中断时清掉半成品，不动正式库', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_stale_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/zhixin.db';
    final db = await openZhixinDatabase(path: path);
    final recordId = await _captureRecord(db, '中断前的题目');
    await db.close();

    // 初始阶段记录尚未创建，正式库还没有进入替换阶段。
    await Directory('${dir.path}/.restore-1').create(recursive: true);
    await File('${dir.path}/.restore-1/zhixin.db').writeAsBytes([1, 2, 3]);
    await File('$path.incoming').writeAsBytes([4, 5, 6]);

    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: path,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    expect(await service.recoverInterruptedRestore(), isFalse);
    expect(await RestoreJournal(dir.path).read(), isNull);
    expect(await Directory('${dir.path}/.restore-1').exists(), isFalse);
    expect(await File('$path.incoming').exists(), isFalse);

    final reopened = await openZhixinDatabase(path: path);
    addTearDown(reopened.close);
    expect(await _recordStem(reopened, recordId), '中断前的题目');
  });

  test('恢复日志损坏时保留当前数据与回滚副本', () async {
    final dir = await Directory.systemTemp.createTemp(
      'zhixin_corrupt_journal_',
    );
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/zhixin.db';
    final db = await openZhixinDatabase(path: path);
    final recordId = await _captureRecord(db, '当前正式数据');
    await db.close();

    final snapshot = Directory('${dir.path}/.restore-keep');
    await snapshot.create(recursive: true);
    await File(path).copy('${snapshot.path}/$dbEntryName');
    await Directory('${snapshot.path}/$questionImagesDirName').create();
    await File('${dir.path}/.restore-journal.00000000000000000001.json')
        .writeAsString('{');
    await File('$path.incoming').writeAsBytes([1, 2, 3]);

    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: path,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    await expectLater(
      service.recoverInterruptedRestore(),
      throwsA(isA<BackupException>()),
    );
    expect(await snapshot.exists(), isTrue);
    expect(
      await File('${dir.path}/.restore-journal.00000000000000000001.json')
          .exists(),
      isTrue,
    );
    expect(await File('$path.incoming').exists(), isTrue);

    final reopened = await openZhixinDatabase(path: path);
    addTearDown(reopened.close);
    expect(await _recordStem(reopened, recordId), '当前正式数据');
  });

  test('回滚快照缺少数据库时保留正式图片与阶段记录', () async {
    final dir = await Directory.systemTemp.createTemp(
      'zhixin_incomplete_snapshot_',
    );
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/zhixin.db';
    final images = Directory('${dir.path}/$questionImagesDirName');
    await images.create(recursive: true);
    final image = File('${images.path}/current.jpg');
    await image.writeAsBytes([7, 8, 9]);
    final db = await openZhixinDatabase(path: path);
    await _captureRecord(db, '当前正式数据');
    await db.close();

    final rollbackDir = '${dir.path}/.restore-incomplete';
    await Directory(rollbackDir).create(recursive: true);
    await Directory('$rollbackDir/$questionImagesDirName').create();
    await RestoreJournal(dir.path).write(
      RestoreJournalEntry(
        stage: RestoreStage.replacing,
        rollbackDir: rollbackDir,
        startedAt: DateTime.now().toUtc().toIso8601String(),
        manifestSchemaVersion: zhixinSchemaVersion,
      ),
    );
    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: path,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );

    await expectLater(
      service.recoverInterruptedRestore(),
      throwsA(isA<BackupException>()),
    );
    expect(await image.exists(), isTrue);
    expect(await image.readAsBytes(), [7, 8, 9]);
    expect(await RestoreJournal(dir.path).read(), isNotNull);
    expect(await Directory(rollbackDir).exists(), isTrue);
  });

  test('恢复阶段的结构版本不符时保留回滚副本，不执行替换或清理', () async {
    final dir = await Directory.systemTemp.createTemp(
      'zhixin_journal_version_',
    );
    addTearDown(() => dir.delete(recursive: true));
    final rollback = await Directory(p.join(dir.path, '.restore-1')).create();
    final journal = RestoreJournal(dir.path);
    await journal.write(
      RestoreJournalEntry(
        stage: RestoreStage.committed,
        rollbackDir: rollback.path,
        startedAt: DateTime.now().toUtc().toIso8601String(),
        manifestSchemaVersion: zhixinSchemaVersion - 1,
      ),
    );
    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: p.join(dir.path, 'zhixin.db'),
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    await expectLater(
      service.recoverInterruptedRestore(),
      throwsA(isA<BackupException>()),
    );
    expect(await journal.read(), isNotNull);
    expect(await rollback.exists(), isTrue);
  });

  test('已提交阶段中断后只清理回滚副本，不回滚新数据', () async {
    final dir = await Directory.systemTemp.createTemp(
      'zhixin_committed_journal_',
    );
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/zhixin.db';
    final current = await openZhixinDatabase(path: path);
    final recordId = await _captureRecord(current, '已提交的新数据');
    await current.close();

    final rollbackDir = '${dir.path}/.restore-committed';
    await Directory(rollbackDir).create(recursive: true);
    final old = await openZhixinDatabase(path: '${dir.path}/old.db');
    await _captureRecord(old, '旧数据');
    await old.close();
    await File('${dir.path}/old.db').copy('$rollbackDir/$dbEntryName');
    await Directory('$rollbackDir/$questionImagesDirName').create();
    await RestoreJournal(dir.path).write(
      RestoreJournalEntry(
        stage: RestoreStage.committed,
        rollbackDir: rollbackDir,
        startedAt: DateTime.now().toUtc().toIso8601String(),
        manifestSchemaVersion: zhixinSchemaVersion,
      ),
    );

    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: path,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    expect(await service.recoverInterruptedRestore(), isFalse);
    expect(await Directory(rollbackDir).exists(), isFalse);
    final reopened = await openZhixinDatabase(path: path);
    addTearDown(reopened.close);
    expect(await _recordStem(reopened, recordId), '已提交的新数据');
  });

  test('替换后的库打不开时退回原来的数据，阶段记录清掉', () async {
    final dir = await Directory.systemTemp.createTemp(
      'zhixin_restore_rollback_',
    );
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final path = '${dir.path}/zhixin.db';
    final db = await openZhixinDatabase(path: path);
    final recordId = await _captureRecord(db, '恢复前的题目');
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: path,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );

    // 预检产物里的字节已经装进正式库，但打开时失败：恢复应当把快照放回去、
    // 重新打开成功，并清掉阶段记录与回滚目录。
    RawDatabase? reopened;
    var opened = 0;
    await expectLater(
      service.restorePackage(
        _brokenInspection(dir),
        currentDb: db,
        openDb: () async {
          opened++;
          if (opened == 1) throw StateError('模拟替换后的库打不开');
          reopened = await openZhixinDatabase(path: path);
          return reopened!;
        },
      ),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('已退回原来的数据'),
        ),
      ),
    );
    addTearDown(() async => reopened?.close());

    expect(opened, 2, reason: '回滚之后要重新打开一次确认可用');
    expect(
      await Directory(p.join(dir.path, '${restoreStagingPrefix}broken'))
          .exists(),
      isFalse,
      reason: '恢复失败并回滚后也要清理预检暂存目录',
    );
    expect(await RestoreJournal(dir.path).read(), isNull);
    expect(await File('$path.incoming').exists(), isFalse);
    final rollbackDirs = await dir
        .list(followLinks: false)
        .where(
          (entity) =>
              entity is Directory &&
              p.basename(entity.path).startsWith('.restore-'),
        )
        .toList();
    expect(rollbackDirs, isEmpty, reason: '回滚成功之后不留回滚目录');
    expect(await _recordStem(reopened!, recordId), '恢复前的题目');
  });

  test('回滚也没有完成时把原因写进异常并保留阶段记录与快照', () async {
    final dir = await Directory.systemTemp.createTemp(
      'zhixin_restore_failed_rollback_',
    );
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final path = '${dir.path}/zhixin.db';
    final db = await openZhixinDatabase(path: path);
    final recordId = await _captureRecord(db, '替换失败前的题目');
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    // `.incoming` 被一个目录占着：新的库写不进去，回滚也写不进去。
    await Directory('$path.incoming').create(recursive: true);
    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: path,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );

    await expectLater(
      service.restorePackage(
        _brokenInspection(dir),
        currentDb: db,
        openDb: () => openZhixinDatabase(path: path),
      ),
      throwsA(
        isA<BackupException>()
            .having((error) => error.message, 'message', contains('回滚也没有完成'))
            .having(
              (error) => error.detail ?? '',
              'detail',
              contains('回滚快照没有放回去'),
            ),
      ),
    );

    // 回滚没有完成时不能把阶段记录与快照当成已经处理过。
    expect(await RestoreJournal(dir.path).read(), isNotNull);
    final rollbackDirs = await dir
        .list(followLinks: false)
        .where(
          (entity) =>
              entity is Directory &&
              p.basename(entity.path).startsWith('.restore-'),
        )
        .toList();
    expect(rollbackDirs, hasLength(1));
    final recovered = await openZhixinDatabase(path: path);
    addTearDown(recovered.close);
    expect(await _recordStem(recovered, recordId), '替换失败前的题目');
  });

  test('其他版本的备份都在恢复入口拒绝，且不碰当前库', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_old_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/zhixin.db';
    final db = await openZhixinDatabase(path: path);
    addTearDown(db.close);

    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: path,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );

    for (final oldVersion in [11, 12, 16, 17, 18, 19, 21]) {
      final manifest = BackupManifest(
        schemaVersion: oldVersion,
        appVersion: 'old',
        exportedAt: DateTime.now().toUtc().toIso8601String(),
        assetCount: 0,
        assets: const {},
      );
      final archive = Archive()
        ..addFile(
          ArchiveFile.bytes(
            manifestEntryName,
            utf8.encode(jsonEncode(manifest.toJson())),
          ),
        )
        ..addFile(
          ArchiveFile.bytes(dbEntryName, Uint8List.fromList([1, 2, 3])),
        );
      await expectLater(
        service.inspectPackage(ZipEncoder().encodeBytes(archive)),
        throwsA(isA<BackupException>()),
        reason: 'v$oldVersion 的包应当在替换前被拒绝',
      );
    }
    expect(await selectRows(db, 'conversation'), isEmpty);
    final version = await db.rawQuery('PRAGMA user_version');
    expect(version.first.values.first, zhixinSchemaVersion);
  });

  test('包级预算超限时在替换数据库之前拒绝，当前库不动', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_budget_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final path = '${dir.path}/zhixin.db';
    final db = await openZhixinDatabase(path: path);
    addTearDown(db.close);
    final recordId = await _captureRecord(db, '预算检查前的题目');
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final bytes = await _packageBytes(path, [
      [4, 5, 6],
    ]);

    Future<void> expectRejected(PackageBudget budget, String item) async {
      final service = DataPackageService(
        filesDir: dir.path,
        dbPath: path,
        appVersion: 'test',
        schemaVersion: zhixinSchemaVersion,
        budget: budget,
      );
      await expectLater(
        service.inspectPackage(bytes),
        throwsA(
          isA<BackupException>().having(
            (error) => error.message,
            'message',
            allOf(contains(item), contains('没有读取')),
          ),
        ),
      );
      expect(await RestoreJournal(dir.path).read(), isNull);
    }

    // 包里有 manifest、zhixin.db 与一个附件，共 3 个条目。
    await expectRejected(const PackageBudget(maxEntries: 2), '条目');
    await expectRejected(
      const PackageBudget(maxUncompressedBytes: 1024),
      '累计解压',
    );

    expect(await _recordStem(db, recordId), '预算检查前的题目');
    expect(await selectRows(db, 'question'), hasLength(1));
    final version = await db.rawQuery('PRAGMA user_version');
    expect(version.first.values.first, zhixinSchemaVersion);
  });

  test('数据包预检拒绝版本不一致与附件校验失败的包', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_inspect_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: '${dir.path}/zhixin.db',
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    final payload = Uint8List.fromList([4, 5, 6]);
    final actualHash = AssetStore.hashBytes(payload);
    final sourcePath = p.join(dir.path, 'source.db');
    final sourceDb = await openZhixinDatabase(path: sourcePath);
    await AssetStore(filesDir: dir.path)
        .putBytes(sourceDb, actualHash, payload);
    await insertRow(sourceDb, 'material', {
      'id': 'mat-inspect-asset',
      'title': '用于校验附件哈希的材料',
      'source_kind': 'pdf',
      'source_file_hash': actualHash,
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await sourceDb.close();
    final sourceBytes = await File(sourcePath).readAsBytes();
    final zipPath = assetZipPath(actualHash);

    Uint8List packageOf(int schemaVersion, {List<int>? storedAsset}) {
      final manifest = BackupManifest(
        schemaVersion: schemaVersion,
        appVersion: 'test',
        exportedAt: DateTime.now().toUtc().toIso8601String(),
        assetCount: 1,
        assets: {zipPath: actualHash},
      );
      final archive = Archive()
        ..addFile(
          ArchiveFile.bytes(
            manifestEntryName,
            utf8.encode(jsonEncode(manifest.toJson())),
          ),
        )
        ..addFile(ArchiveFile.bytes(dbEntryName, sourceBytes))
        ..addFile(
          ArchiveFile.bytes(
            zipPath,
            Uint8List.fromList(storedAsset ?? payload),
          ),
        );
      return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
    }

    await expectLater(
      service.inspectPackage(packageOf(zhixinSchemaVersion - 1)),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('schema'),
        ),
      ),
    );
    await expectLater(
      service.inspectPackage(
        packageOf(
          zhixinSchemaVersion,
          storedAsset: Uint8List.fromList([9, 9, 9]),
        ),
      ),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('附件校验失败'),
        ),
      ),
    );
  });

  test('导出包打包 assets 目录下的附件，整库恢复后库与磁盘文件一起还原', () async {
    final sourceDir = await Directory.systemTemp.createTemp(
      'zhixin_repobak_src_',
    );
    final targetDir = await Directory.systemTemp.createTemp(
      'zhixin_repobak_dst_',
    );
    addTearDown(() async {
      if (await sourceDir.exists()) await sourceDir.delete(recursive: true);
      if (await targetDir.exists()) await targetDir.delete(recursive: true);
    });

    final sourceDbPath = p.join(sourceDir.path, 'zhixin.db');
    final sourceRaw = await openZhixinDatabase(path: sourceDbPath);
    addTearDown(sourceRaw.close);
    final sourceAssets = AssetStore(filesDir: sourceDir.path);
    final imageBytes = Uint8List.fromList(
      List<int>.generate(4096, (i) => (i * 13 + 7) % 256),
    );
    final imageHash = AssetStore.hashBytes(imageBytes);

    await sourceRaw.transaction((txn) async {
      await insertRow(txn, 'conversation', {
        'id': 'conv-asset',
        'title': '含附件备份',
        'created_at': '2026-11-10 09:00:00',
        'updated_at': '2026-11-10 09:00:00',
      });
      await sourceAssets.putBytes(txn, imageHash, imageBytes);
      await insertRow(txn, 'message', {
        'id': 'msg-asset',
        'conversation_id': 'conv-asset',
        'role': 'user',
        'content': '',
        'image_hashes_json': '["$imageHash"]',
        'created_at': '2026-11-10 09:00:00',
        'updated_at': '2026-11-10 09:00:00',
      });
    });

    final sourcePackages = DataPackageService(
      filesDir: sourceDir.path,
      dbPath: sourceDbPath,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    await sourceRaw.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final bytes = await sourcePackages.exportPackage();
    final inspection = await sourcePackages.inspectPackage(bytes);
    expect(inspection.assets.keys, contains(assetZipPath(imageHash)));

    final targetDbPath = p.join(targetDir.path, 'zhixin.db');
    final currentDb = await openZhixinDatabase(path: targetDbPath);
    final dataPackages = DataPackageService(
      filesDir: targetDir.path,
      dbPath: targetDbPath,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    final restoredDb = await dataPackages.restorePackage(
      inspection,
      currentDb: currentDb,
      openDb: () => openZhixinDatabase(path: targetDbPath),
    );
    addTearDown(restoredDb.close);

    final targetAssets = AssetStore(filesDir: targetDir.path);
    expect(await targetAssets.verify(restoredDb, imageHash), isTrue);
    expect(await targetAssets.readBytes(restoredDb, imageHash), imageBytes);
    final restoredFile = await targetAssets.fileFor(restoredDb, imageHash);
    expect(restoredFile.existsSync(), isTrue);
  });

  test('导出包保留回收站中软删除行的图片', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_deleted_asset_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');
    final db = await openZhixinDatabase(path: dbPath);
    addTearDown(db.close);

    final imageBytes = Uint8List.fromList([9, 8, 7]);
    final imageHash = AssetStore.hashBytes(imageBytes);
    final assets = AssetStore(filesDir: dir.path);
    await assets.putBytes(db, imageHash, imageBytes);
    await insertRow(db, 'question', {
      'id': 'q-deleted',
      'stem': '已删除的题目',
      'image_hashes_json': jsonEncode([imageHash]),
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
      'deleted_at': '2026-12-16 10:00:00',
    });

    final packages = DataPackageService(
      filesDir: dir.path,
      dbPath: dbPath,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
      clock: () => DateTime.utc(2026, 12, 16, 12),
    );
    final bytes = await packages.exportPackage();
    final inspection = await packages.inspectPackage(bytes);
    addTearDown(inspection.dispose);
    expect(inspection.assets.keys, contains(assetZipPath(imageHash)));
  });
}
