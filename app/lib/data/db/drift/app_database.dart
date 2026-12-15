import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../domain/rules/schema_version.dart';
import 'tables.dart';

part 'app_database.g.dart';

/// 在尚未建表的全新库上开启增量空闲页回收，之后随 `PRAGMA incremental_vacuum`
/// 在线归还页空间而不必整库重建（ADR-0019 / 批 5 Z4）。
void configureZhixinSqliteDatabase(sqlite.Database db) {
  final hasTables = db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' "
    "AND name NOT LIKE 'sqlite_%' LIMIT 1",
  );
  if (hasTables.isEmpty) {
    db.execute('PRAGMA auto_vacuum = INCREMENTAL');
  }
}

final Map<Object, void Function()> _databaseCloseHooks = {};

/// 为打开的库实例登记关闭清理回调（目前仅用于释放内存库隔离的临时附件目录）。
void registerDatabaseCloseHook(Object key, void Function() hook) {
  _databaseCloseHooks[key] = hook;
}

/// drift 版的本地库（Schema 37，17 张表与 33 个索引）。
@DriftDatabase(
  include: {
    'queries/attempts.drift',
    'queries/conversations.drift',
    'queries/goals.drift',
    'queries/knowledge_tags.drift',
    'queries/material_pages.drift',
    'queries/materials.drift',
    'queries/memories.drift',
    'queries/memory_usage.drift',
    'queries/messages.drift',
    'queries/plan_items.drift',
    'queries/questions.drift',
    'queries/settings.drift',
    'queries/study_logs.drift',
  },
  tables: [
    // Sync v2 同步表（按无环外键拓扑依赖顺序排列）：
    LearningGoals,
    Materials,
    MaterialPages,
    KnowledgeTags,
    Conversations,
    Questions,
    QuestionTags,
    Attempts,
    Messages,
    PlanItems,
    StudyLogs,
    Memories,
    // 本地非同步辅助 5 表：
    AppMeta,
    AssetObjects,
    SyncOutbox,
    ActionReceipts,
    MemoryUsages,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor) {
    openSites[this] = _callSite();
  }

  /// 测试与探针使用；真机由 `NativeDatabase(File)` 打开库文件。
  AppDatabase.memory()
    : super(NativeDatabase.memory(setup: configureZhixinSqliteDatabase)) {
    openSites[this] = _callSite();
  }

  @override
  Future<void> close() async {
    openSites.remove(this);
    await super.close();
    _databaseCloseHooks.remove(this)?.call();
  }

  @override
  int get schemaVersion => zhixinSchemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
    },
    onUpgrade: (m, from, to) => _rebuild(m),
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('PRAGMA journal_mode = WAL');
    },
  );

  Future<void> _rebuild(Migrator m) async {
    await customStatement('PRAGMA defer_foreign_keys = ON');
    final rows = await customSelect(
      "SELECT name FROM sqlite_master "
      "WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    ).get();
    for (final row in rows.reversed) {
      final name = row.data['name']! as String;
      await customStatement('DROP TABLE IF EXISTS "$name"');
    }
    await m.createAll();
  }
}

class SchemaMetadata extends AppDatabase {
  SchemaMetadata()
    : super(LazyDatabase(() => throw StateError('结构元数据不需要打开数据库')));
}

final SchemaMetadata schemaMetadata = SchemaMetadata();

final Map<AppDatabase, String> openSites = {};

QueryExecutor driftExecutorOf(AppDatabase database) => database.executor;

List<AppDatabase> get openDriftDatabases {
  final snapshot = [...openSites.keys];
  return [
    for (final database in snapshot)
      if (!identical(database, schemaMetadata)) database,
  ];
}

String _callSite() {
  for (final frame in StackTrace.current.toString().split('\n')) {
    if (!frame.contains('app/lib/') && !frame.contains('app/test/')) continue;
    final match = RegExp(r'\(([^()]+\.dart:\d+:\d+)\)$').firstMatch(frame);
    if (match != null) return match.group(1)!;
  }
  return '未知位置';
}
