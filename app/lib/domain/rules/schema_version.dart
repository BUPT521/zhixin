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
