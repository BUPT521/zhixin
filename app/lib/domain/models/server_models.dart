import '../../domain/rules/byte_size.dart' show formatBytes;
import '../../domain/rules/schema_version.dart';
import '../../domain/rules/time_format.dart' show waitText;

/// 聊天、嵌入和 PDF 精细解析共用同一份额度。
String quotaMessage(Object? reason) => switch (reason) {
  'account' => '今日免费额度已经用完，可以在账号页购买积分之后继续，也可以等次日恢复',
  'points' => '购买积分余额不足，可以在账号页购买积分之后继续',
  'provider' => '全站今日模型和文档解析预算已用完，请在额度恢复后重试',
  'consent' => '本次需要确认使用购买积分，可在账号页调整消费授权',
  'policy' => '超出消费授权或限额，可在账号页调整消费设置',
  'syncing' => '积分余额正在同步，请稍后重试',
  _ => '今日额度已经用完，请稍后再试',
};

/// 服务端的一次拒绝：`application/problem+json` 里的 `code` 是分支依据，
/// `detail` 只给开发者看，界面按 [userMessage] 给出说明。
class ServerProblem implements Exception {
  const ServerProblem({
    required this.code,
    required this.status,
    this.detail = '',
    this.extra = const {},
    this.retryAfterSeconds,
  });

  /// 请求没有到达服务端，或连接中途断开。
  const ServerProblem.offline(this.detail)
    : code = 'offline',
      status = 0,
      extra = const {},
      retryAfterSeconds = null;

  // 与断网沿用同一重试策略，但超时不代表设备已经离线。
  const ServerProblem.timeout([this.detail = '请求超时'])
    : code = 'offline',
      status = 0,
      extra = const {'reason': 'timeout'},
      retryAfterSeconds = null;

  /// 请求被调用方主动取消。
  const ServerProblem.cancelled([this.detail = '已取消'])
    : code = 'cancelled',
      status = 0,
      extra = const {},
      retryAfterSeconds = null;

  final String code;
  final int status;
  final String detail;

  /// 409 时的最新 `head`、400 时的 `schema_version` 等附加信息。
  final Map<String, Object?> extra;
  final int? retryAfterSeconds;

  String? get _schemaIssue {
    final version = extra['schema_version'];
    return version is int ? schemaVersionIssue(version) : null;
  }

  bool get isUnauthorized => status == 401;
  bool get isConflict => status == 409;
  bool get isDailyTransferLimit =>
      code == 'rate_limited' && extra['reason'] == 'transfer_daily_limit';
  bool get isTimeout =>
      status == 408 || (code == 'offline' && extra['reason'] == 'timeout');
  bool get isCancelled => code == 'cancelled';

  /// 较长的等待交给同步调度，文件和附件队列都不占用当前同步任务。
  bool get deferTransferRetry => (retryAfterSeconds ?? 0) > 30;

  /// 云端数据世代已重置（如另一台设备执行了备份恢复 rebaseline）：需要拉取对齐新世代。
  bool get isGenerationMismatch =>
      isConflict &&
      (extra['reason'] == 'generation_mismatch' ||
          (extra['reason'] == null && code == 'conflict'));

  bool get isSyncAttachmentMissing =>
      isConflict &&
      code == 'conflict' &&
      extra['resource'] == 'sync' &&
      extra['reason'] == 'attachment_not_ready';

  /// 服务端返回的云端最新同步世代；缺失时为 0。
  int get serverGeneration => (extra['generation'] as num?)?.toInt() ?? 0;

  /// 给界面看的一句说明；未知错误保持笼统，不把 `detail` 带进界面。
  String get userMessage => switch (code) {
    _ when isTimeout => '请求超时，请稍后重试',
    'cancelled' => '已取消',
    'offline' => '无法连接服务端，请检查网络与服务地址',
    'unauthorized' => '登录状态已失效，请重新登录',
    'invalid_credentials' => '邮箱或密码不正确',
    'invalid_code' => '验证码不正确或已经过期，可以重新获取',
    'identifier_taken' => '这个邮箱已经注册过，可以直接登录',
    'email_domain_not_allowed' => _emailDomainMessage,
    'rate_limited' => _rateLimitedMessage,
    'payload_too_large' =>
      extra['resource'] == 'sync' ? '单条同步提交超过服务端允许的大小' : '文件超过服务端允许的大小',
    'contact_unverified' => '请先在账号页验证一种登录方式',
    'storage_full' => _storageFullMessage,
    'conflict' when isSyncAttachmentMissing =>
      '云端缺少这批记录需要的原件，本机记录已保留。请重新同步以补传原件。',
    'conflict' => '云端数据已经变化，请先同步再试',
    'model_not_allowed' => '服务端不允许使用这个模型',
    'quota_exceeded' => _quotaExceededMessage,
    'task_conflict' => '服务端已有本次请求，请在账号页核对积分明细，避免重复发送',
    'not_found' => '云端没有这条记录',
    'invalid_request' => _schemaIssue ?? '服务端没有接受这次请求',
    'redirect_blocked' => '服务地址发生了跨域跳转，已停止这次请求',
    'unavailable' || 'upstream_failed' => '服务端暂时不可用，请稍后再试',
    'not_implemented' => '服务端还没有实现这个操作',
    _ => '服务端没有完成这次请求',
  };

  /// 内测期间注册限定邮箱后缀时，用服务端给出的清单说明；客户端不写死域名，
  /// 公测放开或换学校时不用发版。
  String get _emailDomainMessage {
    final allowed = extra['allowed_domains'];
    final suffixes = allowed is List
        ? allowed.whereType<String>().map((domain) => '@$domain').toList()
        : const <String>[];
    if (suffixes.isEmpty) return '内测期间这个邮箱不能注册，请换一个学校邮箱再试';
    return '内测期间只接受 ${suffixes.join('、')} 的邮箱注册';
  }

  /// 限流说明按时长换单位：验证码的收信预算用完之后要等几个小时，直接写秒数
  /// 用户读不出还剩多久。
  String get _rateLimitedMessage {
    final seconds = retryAfterSeconds;
    if (isDailyTransferLimit) {
      final direction = switch (extra['resource']) {
        'upload' => '上传',
        'download' => '下载',
        _ => '传输',
      };
      final wait = seconds != null && seconds > 0
          ? '约 ${waitText(seconds)}后再试'
          : '额度恢复后再试';
      return '今日$direction流量额度不足，请$wait';
    }
    if (seconds == null || seconds <= 0) return '尝试过于频繁，请稍后再试';
    return '尝试过于频繁，请 ${waitText(seconds)}后再试';
  }

  /// 聊天与嵌入的共享额度用完时，按服务端给出的原因说明怎么继续。
  ///
  /// 原因由服务端在 `extra.reason` 里给出，缺失时按模型额度用完的一般口径说明；
  /// 余额副本正在同步时说明稍后重试即可，不引导购买（ADR-0073）。
  String get _quotaExceededMessage => quotaMessage(extra['reason']);

  bool get canPurchasePoints =>
      code == 'quota_exceeded' &&
      (extra['reason'] == 'account' || extra['reason'] == 'points');

  /// 附件总量超限时把服务端给出的已用与上限写成一句说明；数字缺失时只说明
  /// 空间已满，不编造额度。
  String get _storageFullMessage {
    if (extra['resource'] == 'sync') {
      return '云端同步空间已满，仍可在本机使用和备份学习记录';
    }
    final used = _byteCount(extra['used_bytes']);
    final limit = _byteCount(extra['limit_bytes']);
    if (used == null || limit == null) {
      return '云端附件空间已满，请先清理云端数据或删掉不再需要的附件';
    }
    return '云端附件空间已满：已用 ${formatBytes(used)}，上限 ${formatBytes(limit)}';
  }

  static int? _byteCount(Object? value) => switch (value) {
    num number => number.toInt(),
    String text => int.tryParse(text.trim()),
    _ => null,
  };

  @override
  String toString() => 'ServerProblem($status $code): $detail';
}

/// 服务端返回的一种登录方式。
class ServerIdentity {
  const ServerIdentity({
    required this.id,
    required this.kind,
    required this.identifier,
    this.verified = false,
  });

  factory ServerIdentity.fromJson(Map<String, Object?> json) => ServerIdentity(
    id: json['id'] as String? ?? '',
    kind: json['kind'] as String? ?? '',
    identifier: json['identifier'] as String? ?? '',
    verified: json['verified'] == true,
  );

  final String id;

  /// `email`、`phone` 或 `wechat`，与契约的 `IdentityKind` 一致。
  final String kind;
  final String identifier;

  /// 这种登录方式是否已经用验证码确认。
  final bool verified;
}

/// 登录后的账号信息与它的登录方式。
class ServerAccount {
  const ServerAccount({
    required this.userId,
    this.identities = const [],
    this.createdAt,
  });

  factory ServerAccount.fromJson(Map<String, Object?> json) => ServerAccount(
    userId: json['user_id'] as String? ?? '',
    identities: [
      for (final item in (json['identities'] as List? ?? const []))
        if (item is Map) ServerIdentity.fromJson(item.cast<String, Object?>()),
    ],
    createdAt: _parseTime(json['created_at']),
  );

  final String userId;
  final List<ServerIdentity> identities;
  final DateTime? createdAt;

  /// 至少有一种登录方式已经确认；托管额度与云端写入按它判断。
  bool get contactVerified => identities.any((identity) => identity.verified);

  /// 账号页与提示里显示的一行：优先取已确认的登录方式，没有时取第一条。
  String get displayLabel {
    for (final identity in identities) {
      if (identity.verified) return identity.identifier;
    }
    return identities.isEmpty ? '' : identities.first.identifier;
  }
}

/// 一组访问令牌与刷新令牌；刷新时服务端会同时换掉两枚。
class ServerTokens {
  const ServerTokens({
    required this.userId,
    required this.accessToken,
    required this.refreshToken,
    required this.accessExpiresAt,
    required this.refreshExpiresAt,
  });

  factory ServerTokens.fromJson(Map<String, Object?> json) => ServerTokens(
    userId: json['user_id'] as String? ?? '',
    accessToken: json['access_token'] as String? ?? '',
    refreshToken: json['refresh_token'] as String? ?? '',
    accessExpiresAt: _parseTime(json['access_expires_at']) ?? DateTime.now(),
    refreshExpiresAt:
        _parseTime(json['refresh_expires_at']) ??
        DateTime.now().add(const Duration(days: 30)),
  );

  final String userId;
  final String accessToken;
  final String refreshToken;
  final DateTime accessExpiresAt;
  final DateTime refreshExpiresAt;
}

/// 构建时是否允许 http 服务地址：正式包默认关闭，只在本机联调时用
/// `--dart-define=ZHIXIN_ALLOW_INSECURE_SERVER=true` 显式打开。
const bool allowInsecureServer = bool.fromEnvironment(
  'ZHIXIN_ALLOW_INSECURE_SERVER',
  defaultValue: false,
);

/// AOT 正式构建的标记；debug 构建与 `flutter test` 都不是正式包。
const bool _isReleaseBuild = bool.fromEnvironment('dart.vm.product');

/// 正式构建强制 https；debug 构建与显式打开的联调开关允许 http。
bool get serverRequiresHttps => _isReleaseBuild && !allowInsecureServer;

/// Sync v2 一行远端状态（`GET /v2/sync/pull`）。
class SyncRowData {
  const SyncRowData({
    required this.tableName,
    required this.rowId,
    required this.serverSeq,
    required this.updatedAt,
    this.deletedAt,
    this.payload,
  });

  factory SyncRowData.fromJson(Map<String, Object?> json) => SyncRowData(
    tableName: json['table_name'] as String? ?? '',
    rowId: json['row_id'] as String? ?? '',
    serverSeq: (json['server_seq'] as num?)?.toInt() ?? 0,
    updatedAt: json['updated_at'] as String? ?? '',
    deletedAt: json['deleted_at'] as String?,
    payload: (json['payload'] as Map?)?.cast<String, Object?>(),
  );

  final String tableName;
  final String rowId;
  final int serverSeq;
  final String updatedAt;
  final String? deletedAt;
  final Map<String, Object?>? payload;

  bool get isDeleted => deletedAt != null;
}

/// Sync v2 推送或重基线提交的一行变更（`POST /v2/sync/push`、`POST /v2/sync/rebaseline`）。
class SyncPushRowInput {
  const SyncPushRowInput({
    required this.tableName,
    required this.rowId,
    required this.updatedAt,
    this.deletedAt,
    this.payload,
  });

  final String tableName;
  final String rowId;
  final String updatedAt;
  final String? deletedAt;
  final Map<String, Object?>? payload;

  Map<String, Object?> toJson() => {
    'table_name': tableName,
    'row_id': rowId,
    'updated_at': updatedAt,
    if (deletedAt != null) 'deleted_at': deletedAt,
    if (payload != null) 'payload': payload,
  };
}

/// 服务端游标与世代状态（`GET /v2/sync/state`）。
class ServerSyncState {
  const ServerSyncState({
    required this.head,
    required this.generation,
    required this.schemaVersion,
    required this.protocolVersion,
  });

  factory ServerSyncState.fromJson(Map<String, Object?> json) =>
      ServerSyncState(
        head: json['head'] as int,
        generation: json['generation'] as int,
        schemaVersion:
            _version(json, 'schema_version') ??
            (throw const FormatException('缺少数据库结构版本')),
        protocolVersion:
            _version(json, 'sync_protocol_version') ??
            (throw const FormatException('缺少同步协议版本')),
      );

  Map<String, Object?> rebaselineBody(List<SyncPushRowInput> rows) => {
    'expected_generation': generation,
    'expected_head': head,
    'rows': rows.map((r) => r.toJson()).toList(),
  };
  final int head;
  final int generation;
  final int schemaVersion;
  final int protocolVersion;
}

int? _version(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! int || value <= 0) throw FormatException('无效的版本字段 $key');
  return value;
}

String? schemaVersionIssue(int server) {
  if (server > zhixinSchemaVersion) return '服务端要求数据库版本 v$server，请升级应用';
  if (server < zhixinSchemaVersion) return '服务端待更新，当前使用数据库版本 v$server';
  return null;
}

/// 一次 `POST /v2/sync/push` 响应：推送后水位、世代与逐行服务端序号。
class ServerSyncPushResult {
  const ServerSyncPushResult({
    required this.head,
    required this.generation,
    this.rows = const [],
  });

  factory ServerSyncPushResult.fromJson(Map<String, Object?> json) =>
      ServerSyncPushResult(
        head: json['head'] as int,
        generation: json['generation'] as int,
        rows: [
          for (final item in (json['results'] as List))
            SyncPushAckRow.fromJson((item as Map).cast<String, Object?>()),
        ],
      );

  final int head;
  final int generation;
  final List<SyncPushAckRow> rows;
}

class SyncPushAckRow {
  const SyncPushAckRow({
    required this.tableName,
    required this.rowId,
    required this.serverSeq,
    required this.accepted,
  });

  factory SyncPushAckRow.fromJson(Map<String, Object?> json) => SyncPushAckRow(
    tableName: json['table_name'] as String? ?? '',
    rowId: json['row_id'] as String? ?? '',
    serverSeq: (json['server_seq'] as num?)?.toInt() ?? 0,
    accepted: json['applied'] as bool,
  );

  final String tableName;
  final String rowId;
  final int serverSeq;
  final bool accepted;
}

/// 一页 Sync v2 拉取结果（`GET /v2/sync/pull`）。
class ServerSyncPullResult {
  const ServerSyncPullResult({
    required this.head,
    required this.generation,
    required this.hasMore,
    required this.resetRequired,
    this.rows = const [],
  });

  factory ServerSyncPullResult.fromJson(Map<String, Object?> json) =>
      ServerSyncPullResult(
        head: json['head'] as int,
        generation: json['generation'] as int,
        hasMore: json['has_more'] as bool,
        resetRequired: json['reset_required'] as bool,
        rows: [
          for (final item in (json['rows'] as List))
            SyncRowData.fromJson((item as Map).cast<String, Object?>()),
        ],
      );

  final int head;
  final int generation;
  final bool hasMore;
  final bool resetRequired;
  final List<SyncRowData> rows;
}

/// 整库恢复后重基线结果（`POST /v2/sync/rebaseline`）。
class ServerSyncRebaselineResult {
  const ServerSyncRebaselineResult({
    required this.head,
    required this.generation,
  });

  factory ServerSyncRebaselineResult.fromJson(Map<String, Object?> json) =>
      ServerSyncRebaselineResult(
        head: json['head'] as int,
        generation: json['generation'] as int,
      );

  final int head;
  final int generation;
}

/// 云端 PDF 按页精细解析结果与扣分（`POST /v1/materials/pdf/parse`）。
class ServerPdfParsePage {
  const ServerPdfParsePage({
    required this.pageNo,
    this.label = '',
    this.content = '',
    this.imageHash,
  });

  factory ServerPdfParsePage.fromJson(Map<String, Object?> json) =>
      ServerPdfParsePage(
        pageNo: (json['page_no'] as num?)?.toInt() ?? 0,
        label: json['label'] as String? ?? '',
        content: json['content'] as String? ?? '',
        imageHash: json['image_hash'] as String?,
      );

  final int pageNo;
  final String label;
  final String content;
  final String? imageHash;

  Map<String, Object?> toJson() => {
    'page_no': pageNo,
    'label': label,
    'content': content,
    'image_hash': imageHash,
  };
}

class ServerPdfParseResult {
  const ServerPdfParseResult({required this.pages, required this.costPoints});

  factory ServerPdfParseResult.fromJson(Map<String, Object?> json) =>
      ServerPdfParseResult(
        pages: [
          for (final item in (json['pages'] as List? ?? const []))
            if (item is Map)
              ServerPdfParsePage.fromJson(item.cast<String, Object?>()),
        ],
        costPoints: (json['cost_points'] as num?)?.toDouble() ?? 0,
      );

  final List<ServerPdfParsePage> pages;
  final double costPoints;

  Map<String, Object?> toJson() => {
    'pages': [for (final page in pages) page.toJson()],
    'cost_points': costPoints,
  };
}

/// 服务端的就绪状态与它接受的客户端协议与结构版本。
class ServerReady {
  const ServerReady({
    required this.ready,
    required this.schemaVersion,
    required this.protocolVersion,
  });

  factory ServerReady.fromJson(Map<String, Object?> json) => ServerReady(
    ready: json['status'] == 'ready',
    schemaVersion:
        _version(json, 'schema_version') ??
        (throw const FormatException('缺少数据库结构版本')),
    protocolVersion:
        _version(json, 'sync_protocol_version') ??
        (throw const FormatException('缺少同步协议版本')),
  );

  final bool ready;
  final int schemaVersion;
  final int protocolVersion;
}

/// 账号设备名册里的一台设备（已移除 `snapshot_capable`）。
class ServerDevice {
  const ServerDevice({
    required this.deviceId,
    this.alias = '',
    this.syncedSeq = 0,
    this.lastSeen,
  });

  factory ServerDevice.fromJson(Map<String, Object?> json) => ServerDevice(
    deviceId: json['device_id'] as String? ?? '',
    alias: json['alias'] as String? ?? '',
    syncedSeq: (json['synced_seq'] as num?)?.toInt() ?? 0,
    lastSeen: _parseTime(json['last_seen']),
  );

  final String deviceId;
  final String alias;
  final int syncedSeq;
  final DateTime? lastSeen;
}

/// 云端一份整库备份的元数据。
class ServerBackup {
  const ServerBackup({
    required this.id,
    required this.sha256,
    required this.size,
    required this.schemaVersion,
    required this.deviceName,
    this.createdAt,
  });

  factory ServerBackup.fromJson(Map<String, Object?> json) => ServerBackup(
    id: json['id'] as String? ?? '',
    sha256: json['sha256'] as String? ?? '',
    size: (json['size'] as num?)?.toInt() ?? 0,
    schemaVersion: (json['schema_version'] as num?)?.toInt() ?? 0,
    deviceName: json['device_name'] as String? ?? '',
    createdAt: _parseTime(json['created_at']),
  );

  final String id;
  final String sha256;
  final int size;
  final int schemaVersion;
  final String deviceName;
  final DateTime? createdAt;
}

/// 一次备份下载的结果：写入的字节数、实际哈希与服务端声明的哈希。
///
/// 文件已经落在调用方给的路径上，字节只经过一次拷贝；声明值与实际值不一致时
/// 由下载方法直接失败并删掉文件，不会返回半个包。
class BackupDownload {
  const BackupDownload({
    required this.length,
    required this.sha256,
    this.declaredSha256,
  });

  final int length;
  final String sha256;
  final String? declaredSha256;
}

/// 今天的共享额度和已结算用量，一律按积分表示：服务端已经按面值折好，客户端不再
/// 换算（docs/积分规则.md 第 10 条）。
class ServerQuota {
  const ServerQuota({
    required this.day,
    required this.usedPoints,
    required this.freePoints,
    this.chatUsedPoints = 0,
    this.embeddingUsedPoints = 0,
    this.pdfUsedPoints = 0,
    this.chargedPoints,
    this.remainingPoints,
    this.freeRemaining,
    this.reservedPoints,
    this.paidUsedPoints,
  });

  final double? freeRemaining, reservedPoints, paidUsedPoints;

  factory ServerQuota.fromJson(Map<String, Object?> json) => ServerQuota(
    day: json['day'] as String? ?? '',
    usedPoints: (json['used_points'] as num?)?.toInt() ?? 0,
    freePoints: (json['free_points'] as num?)?.toInt() ?? 0,
    chatUsedPoints: (json['chat_used_points'] as num?)?.toDouble() ?? 0,
    embeddingUsedPoints:
        (json['embedding_used_points'] as num?)?.toDouble() ?? 0,
    pdfUsedPoints: (json['pdf_used_points'] as num?)?.toDouble() ?? 0,
    // 没有开通收款时服务端不回这两项，界面不显示积分那一行。
    chargedPoints: _points(json['charged_points']),
    remainingPoints: _points(json['remaining_points']),
    freeRemaining: (json['free_remaining'] as num?)?.toDouble(),
    reservedPoints: (json['reserved_points'] as num?)?.toDouble(),
    paidUsedPoints: (json['paid_used_points'] as num?)?.toDouble(),
  );

  /// 积分字段缺失或为 null 时按未开通收款处理；0 是有效值。
  static int? _points(Object? value) => (value as num?)?.toInt();

  final String day;

  /// 聊天、嵌入与云端 PDF 解析当天已结算用量的合计，向上取整到整积分；不含还在途的请求。
  final int usedPoints;

  /// 聊天、嵌入与云端 PDF 解析共用的每日免费积分；0 表示不限。
  final int freePoints;

  /// 三类用量各自折成的积分，保留一位小数，用来看出哪类请求占用了额度。
  final double chatUsedPoints;
  final double embeddingUsedPoints;
  final double pdfUsedPoints;

  /// 当天已经核销成功的积分与余额副本里还可以使用的积分；没有开通收款时为 null。
  final int? chargedPoints;
  final int? remainingPoints;
}

/// 服务端模型的用途：聊天模型给回答用，嵌入模型给语义索引用。
enum ServerModelKind {
  chat('chat'),
  embedding('embedding');

  const ServerModelKind(this.value);

  final String value;

  static ServerModelKind? fromValue(Object? value) {
    for (final kind in values) {
      if (kind.value == value) return kind;
    }
    return null;
  }
}

/// 服务端代理允许的一个模型。
class ServerModel {
  const ServerModel(
    this.id, {
    this.kind = ServerModelKind.chat,
    this.dimensions,
  });

  final String id;
  final ServerModelKind kind;

  /// 嵌入模型的向量维度；后台没有配置时为空，由用户在本机填写。
  final int? dimensions;

  bool get isChat => kind == ServerModelKind.chat;

  bool get isEmbedding => kind == ServerModelKind.embedding;
}

/// 发布清单里的一项；是否需要更新由界面比较 [version] 与 [build] 决定，
/// 服务端只给数据（ADR-0025）。
class ServerRelease {
  const ServerRelease({
    required this.platform,
    required this.version,
    required this.build,
    required this.url,
    this.publishedAt = '',
    this.sha256 = '',
    this.signature = '',
    this.mlDsaSignature = '',
    this.size = 0,
    this.minVersion = '',
    this.notes = '',
    this.keyId = '',
  });

  factory ServerRelease.fromJson(Map<String, Object?> json) => ServerRelease(
    platform: json['platform'] as String? ?? '',
    version: json['version'] as String? ?? '',
    build: (json['build'] as num?)?.toInt() ?? 0,
    url: json['url'] as String? ?? '',
    publishedAt: json['published_at'] as String? ?? '',
    sha256: json['sha256'] as String? ?? '',
    signature: json['signature'] as String? ?? '',
    mlDsaSignature: json['ml_dsa_signature'] as String? ?? '',
    size: (json['size'] as num?)?.toInt() ?? 0,
    minVersion: json['min_version'] as String? ?? '',
    notes: json['notes'] as String? ?? '',
    keyId: json['key_id'] as String? ?? '',
  );

  final String platform;
  final String version;
  final int build;
  final String url;
  final String publishedAt;

  /// 安装包的 SHA-256，契约要求 64 位小写十六进制。
  final String sha256;

  /// 对 [sha256] 十六进制字符串的 Ed25519 签名（base64）。
  final String signature;

  /// 服务端仍按双签写入的 ML-DSA-65 签名；客户端 1.0.0 起不参与验签，
  /// 读到也忽略（ADR-0154 决定 6）。
  final String mlDsaSignature;
  final int size;
  final String minVersion;
  final String notes;

  /// 清单条目对应的可信密钥编号。
  final String keyId;
}

/// 提交反馈之后的回执。
class ServerFeedbackReceipt {
  const ServerFeedbackReceipt({required this.id, this.createdAt});

  factory ServerFeedbackReceipt.fromJson(Map<String, Object?> json) =>
      ServerFeedbackReceipt(
        id: json['id'] as String? ?? '',
        createdAt: _parseTime(json['created_at']),
      );

  final String id;
  final DateTime? createdAt;
}

DateTime? _parseTime(Object? value) {
  if (value is! String || value.isEmpty) return null;
  return DateTime.tryParse(value)?.toLocal();
}
