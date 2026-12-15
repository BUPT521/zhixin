import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/drift/drift_raw.dart';
import 'package:zhixin/data/db/guarded_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

/// 在 Dart VM 上开一份 Schema 37 drift 内存库；每个用例各自一份，互不影响。
Future<RawDatabase> openTestDb() async {
  final app = AppDatabase.memory();
  final raw = DriftRawDatabase(app);
  await insertRow(raw, 'app_meta', {
    'key': 'schema_version',
    'value': '$zhixinSchemaVersion',
    'updated_at': '2026-11-10T02:00:00.000Z',
  }, replace: true);
  await insertRow(raw, 'app_meta', {
    'key': syncProtocolVersionMetaKey,
    'value': '$zhixinSyncProtocolVersion',
    'updated_at': '2026-11-10T02:00:00.000Z',
  }, replace: true);
  return raw;
}

class MutableTestClock {
  MutableTestClock([DateTime? start])
    : now = (start ?? DateTime.utc(2026, 1, 1, 9));

  DateTime now;

  DateTime call() => now;

  void advance(Duration duration) => now = now.add(duration);
}

class TestRig {
  TestRig({
    required this.raw,
    required this.db,
    required this.transactions,
    required this.assets,
    required this.cache,
    required this.filesDir,
  });

  final RawDatabase raw;
  final GuardedDatabase db;
  final WriteTransactions transactions;
  final AssetStore assets;
  final AttachmentCache cache;
  final String filesDir;

  Future<void> close() async {
    await db.close();
    final dir = Directory(filesDir);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<TestRig> openTestRig({
  Clock clock = systemClock,
  DatabaseGate? gate,
  void Function(Set<String> tables)? onCommitted,
}) async {
  final dir = await Directory.systemTemp.createTemp('zhixin_test_rig');
  final raw = await openTestDb();
  final db = GuardedDatabase(gate: gate ?? DatabaseGate(), resolve: () => raw);
  if (onCommitted != null) {
    db.onCommitted = onCommitted;
  }
  final transactions = WriteTransactions(db, clock: clock);
  final assets = AssetStore(filesDir: dir.path, clock: clock);
  final cache = AttachmentCache(filesDir: () => dir.path);
  return TestRig(
    raw: raw,
    db: db,
    transactions: transactions,
    assets: assets,
    cache: cache,
    filesDir: dir.path,
  );
}
