/// 客户端本地数据库的 schema 版本。
///
/// 与 `data/db/app_database.dart` 打开的库文件对应：版本升级时由升级路径把旧
/// 库转换到当前结构，仅对无法提供升级路径的更早版本执行显式兜底重建
/// （ADR-0102）。本地与云端备份的格式兼容按这个版本判断，与同步协议版本分开
/// 演进。
const int zhixinSchemaVersion = 35;

/// 客户端与服务端之间的同步协议版本。
///
/// 用于提交校验与 `/v1/sync/head` 互通判定（ADR-0102）。同步日志投影结构未变
/// 时本地库可以独立升级而不必打断跨端同步，需要重基线时只推进协议版本。
const int zhixinSyncProtocolVersion = 35;

/// 本地库 `app_meta` 里记录建库或升级时同步协议版本的键。
///
/// 库结构版本与协议版本分开演进（ADR-0102）：建库与每次升级都写下当时的协议
/// 版本，下一次结构升级据此判断同步位置要不要按跨协议处理，而不是拿库版本
/// 代替协议版本。
const String syncProtocolVersionMetaKey = 'sync_protocol_version';
