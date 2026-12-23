/// 本机数据库与备份包只接受此结构版本。
const int zhixinSchemaVersion = 43;

/// 客户端与服务端之间的同步协议版本。
const int zhixinSyncProtocolVersion = 2;

/// 本机库记录同步协议版本的键。
const String syncProtocolVersionMetaKey = 'sync_protocol_version';
