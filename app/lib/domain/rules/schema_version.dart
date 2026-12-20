/// 客户端本地数据库的 schema 版本。
///
/// 与 `data/db/app_database.dart` 打开的库文件对应：版本升级时由升级路径把旧
/// 库转换到当前结构，无法升级的非空旧库保留原文件并报错，不再删表重建
/// （ADR-0102）。本地与云端备份的格式兼容按这个版本判断，与同步协议版本分开
/// 演进。
const int zhixinSchemaVersion = 40;

/// 客户端与服务端之间的同步协议版本。
///
/// 用于 Sync v2 游标协议（`/v2/sync/*`）互通判定（ADR-0102、ADR-0125）。
const int zhixinSyncProtocolVersion = 2;

/// 本地库 `app_meta` 里记录建库或升级时同步协议版本的键。
///
/// 库结构版本与协议版本分开演进（ADR-0102）：建库与每次升级都写下当时的协议
/// 版本，下一次结构升级据此判断同步位置要不要按跨协议处理，而不是拿库版本
/// 代替协议版本。
const String syncProtocolVersionMetaKey = 'sync_protocol_version';
