import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import '../../../domain/rules/schema_version.dart';
import '../../../domain/rules/time_format.dart';
import '../../../domain/rules/time_policy.dart';
import '../sqlite_settings.dart';
import 'tables.dart';

part 'app_database.g.dart';

final Map<Object, void Function()> _databaseCloseHooks = {};

/// 为打开的库实例登记关闭清理回调（目前仅用于释放内存库隔离的临时附件目录）。
void registerDatabaseCloseHook(Object key, void Function() hook) {
  _databaseCloseHooks[key] = hook;
}

/// drift 版的本地库（Schema 43，14 张表与 12 个索引）。
@DriftDatabase(
  include: {
    'queries/attempts.drift',
    'queries/links.drift',
    'queries/evidence.drift',
    'queries/trash.drift',
    'queries/conversations.drift',
    'queries/goals.drift',
    'queries/material_pages.drift',
    'queries/materials.drift',
    'queries/memories.drift',
    'queries/messages.drift',
    'queries/plan_items.drift',
    'queries/questions.drift',
    'queries/settings.drift',
  },
  tables: [
    // Sync v2 同步表（按无环外键拓扑依赖顺序排列）：
    Settings,
    Tags,
    Materials,
    MaterialPages,
    Questions,
    Attempts,
    Conversations,
    Messages,
    PlanItems,
    Memories,
    Links,
    // 本地非同步辅助 3 表：
    AppMeta,
    SyncOutbox,
    ActionReceipts,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor, {this.clock = systemClock}) {
    openSites[this] = _callSite();
  }

  /// 测试与探针使用；真机由 `NativeDatabase(File)` 打开库文件。
  AppDatabase.memory({Clock clock = systemClock})
    : this(
        NativeDatabase.memory(setup: configureZhixinSqliteDatabase),
        clock: clock,
      );

  final Clock clock;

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
      // SQLite 用 0 表示未设版本；只有真正的空库才可以初始化。
      final objects = await customSelect(
        "SELECT 1 FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' LIMIT 1",
      ).get();
      if (objects.isNotEmpty) {
        throw StateError('本地数据库没有版本信息，已停止打开并保留原库');
      }
      await m.createAll();
      final now = formatDateTime(clock());
      await saveAppMetadata('schema_version', '$zhixinSchemaVersion', now);
      await saveAppMetadata(
        syncProtocolVersionMetaKey,
        '$zhixinSyncProtocolVersion',
        now,
      );
    },
    onUpgrade: (m, from, to) async {
      throw StateError('本地数据库是 v$from，当前只接受 v$to，已停止打开并保留原库');
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('PRAGMA journal_mode = WAL');
    },
  );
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
