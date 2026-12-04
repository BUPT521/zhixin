import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show SqlError, SqliteException;
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/guarded_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/diagnostics/crash_log.dart';
import 'package:zhixin/data/revisions/asset_store.dart';
import 'package:zhixin/data/revisions/revision_digest.dart';
import 'package:zhixin/data/revisions/revision_engine.dart';
import 'package:zhixin/data/revisions/revision_package.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

import '../../support/test_db.dart';

void main() {
  test('文件库打开后台 isolate 执行整库读取与导出，内存库不挂载 worker', () async {
    final mem = await openTestDb();
    addTearDown(mem.close);
    expect(isolateWorkerOf(mem), isNull);

    final dir = await Directory.systemTemp.createTemp('zhixin-bg-db-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final dbPath = p.join(dir.path, zhixinDbFileName);
    DateTime clock() => DateTime(2026, 12, 1, 10);
    final engine = RevisionEngine(clock: clock, idleCheckpointBytes: 1);
    final raw = await openZhixinDatabase(path: dbPath, clock: clock);
    final guarded = GuardedDatabase(
      gate: DatabaseGate(),
      resolve: () => raw,
      revisions: engine,
    );
    addTearDown(guarded.close);

    expect(isolateWorkerOf(raw), isNotNull);
    expect(isolateWorkerOf(guarded), isNotNull);

    await guarded.command((txn) async {
      await insertRow(txn, 'learning_goal', {
        'id': 'goal-bg-1',
        'title': '后台连接验证',
        'created_at': '2026-12-01 10:00:00',
        'updated_at': '2026-12-01 10:00:00',
      });
    }, label: '新增目标');

    final projection = await engine.readProjection(guarded);
    final expected = revisionDigests(projection);

    final digests = await engine.currentDigests(guarded);
    expect(digests.stateDigest, expected.stateDigest);
    expect(digests.tableDigests, expected.tableDigests);
    expect(await engine.currentStateDigest(guarded), expected.stateDigest);
    expect(await engine.currentTableDigests(guarded), expected.tableDigests);

    final worker = isolateWorkerOf(guarded)!;
    final mismatched = await worker.buildSnapshot(headCommitDigest: 'wrong');
    expect(mismatched, isNull);
    final snapshot = await worker.buildSnapshot(
      headCommitDigest: expected.stateDigest,
    );
    expect(snapshot, isNotNull);
    expect(snapshot!.digest, expected.stateDigest);
    final decodedSnapshot = decodeSnapshotBytes(snapshot.bytes);
    expect(revisionStateDigest(decodedSnapshot), expected.stateDigest);

    final report = await engine.verifyIntegrity(guarded);
    expect(report.problems, isEmpty);
    expect(report.checkedCommits, greaterThan(0));

    final checkpoints = await engine.checkpoints(guarded);
    expect(
      checkpoints.any(
        (cp) => cp.kind == 'periodic' && cp.stateDigest == expected.stateDigest,
      ),
      isTrue,
    );

    final packages = RevisionPackageService(
      engine: engine,
      assets: AssetStore(),
      schemaVersion: zhixinSchemaVersion,
      appVersion: '0.3.0+1',
      clock: clock,
    );
    final exportPath = p.join(dir.path, 'current.zip');
    await packages.exportCurrent(guarded, exportPath);
    final archive = ZipDecoder().decodeBytes(
      await File(exportPath).readAsBytes(),
    );
    final dataFile = archive.findFile('data.json')!;
    final exportedProjection = decodeProjection(
      utf8.decode(dataFile.content as List<int>),
    );
    expect(revisionStateDigest(exportedProjection), expected.stateDigest);
  });

  test('后台隔离区约束错误原样解包为 SqliteException 且路径被目录占住时干净失败', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin-bg-err-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final blockerPath = p.join(dir.path, 'blocked.db');
    await Directory(blockerPath).create(recursive: true);

    // 路径被目录占住时 SQLite 打不开库文件：按“无法打开”失败，不是别的异常。
    await expectLater(
      openZhixinDatabase(path: blockerPath),
      throwsA(
        isA<SqliteException>().having(
          (error) => error.resultCode,
          'resultCode',
          SqlError.SQLITE_CANTOPEN,
        ),
      ),
    );
    await Directory(blockerPath).delete(recursive: true);

    final raw = await openZhixinDatabase(path: blockerPath);
    addTearDown(raw.close);

    await insertRow(raw, 'learning_goal', {
      'id': 'dup-goal',
      'title': '第一次写入',
      'created_at': '2026-12-01 10:00:00',
      'updated_at': '2026-12-01 10:00:00',
    });

    Object? caught;
    try {
      await insertRow(raw, 'learning_goal', {
        'id': 'dup-goal',
        'title': '重复主键',
        'created_at': '2026-12-01 10:01:00',
        'updated_at': '2026-12-01 10:01:00',
      });
    } catch (error) {
      caught = error;
    }
    expect(caught, isA<SqliteException>());
    expect(isSqliteConstraintError(caught!), isTrue);
    expect(CrashLog.describe(caught), startsWith('SqliteException('));
  });

  test('GuardedDatabase.close 去重并可在独占区内关库且保持 holdsExclusive', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin-bg-close-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final dbPath = p.join(dir.path, zhixinDbFileName);
    var current = await openZhixinDatabase(path: dbPath);
    final gate = DatabaseGate();
    final guarded = GuardedDatabase(gate: gate, resolve: () => current);

    late bool heldDuringClose;
    await gate.exclusive(() async {
      final first = guarded.close();
      final second = guarded.close();
      expect(identical(first, second), isTrue);
      await first;
      heldDuringClose = gate.holdsExclusive;
      current = await openZhixinDatabase(path: dbPath);
      guarded.connectionReplaced();
    });
    expect(heldDuringClose, isTrue);
    expect(gate.holdsExclusive, isFalse);

    final third = guarded.close();
    final fourth = guarded.close();
    expect(identical(third, fourth), isTrue);
    await third;
  });

  test('备份与预检在后台隔离区执行期间主 isolate 定时器继续推进', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin-bg-tick-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final dbPath = p.join(dir.path, zhixinDbFileName);
    final raw = await openZhixinDatabase(path: dbPath);
    addTearDown(raw.close);

    for (var i = 0; i < 40; i++) {
      await insertRow(raw, 'learning_goal', {
        'id': 'goal-tick-$i',
        'title': '目标 $i ' * 20,
        'created_at': '2026-12-01 10:00:00',
        'updated_at': '2026-12-01 10:00:00',
      });
    }

    final packages = RevisionPackageService(
      engine: RevisionEngine(),
      assets: AssetStore(),
      schemaVersion: zhixinSchemaVersion,
      appVersion: '0.3.0+1',
    );
    final repoPath = p.join(dir.path, 'repo.zip');

    var ticks = 0;
    final timer = Timer.periodic(
      const Duration(milliseconds: 5),
      (_) => ticks++,
    );
    try {
      await packages.backupRepository(raw, repoPath);
      final bytes = await File(repoPath).readAsBytes();
      final inspection = await packages.inspectRepository(bytes);
      expect(inspection, isNotNull);
    } finally {
      timer.cancel();
    }
    expect(ticks, greaterThan(0));
  });
}
