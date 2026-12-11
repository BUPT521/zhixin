import '../ai/llm_client.dart';
import '../ai/llm_config.dart';
import '../domain/models/server_models.dart';
import '../data/revisions/revision_engine.dart';
import '../domain/models/backup_error.dart';
import '../domain/models/material.dart';
import 'account_service.dart';
import 'sync_service.dart';
import 'user_failure.dart';

/// 失败之后可以重试时统一接的那一句。
///
/// 页面、控制器与服务端的失败说明都从这里取；同一句“可以再试一次”原先在
/// 二十多个文件里各写一份，改说法时容易漏掉几处。
const retryNext = '可以再试一次';

/// 页面上有一枚“重试”按钮时的下一步：说明与按钮在同一张卡片里，用户不必再找。
const retryInline = '可以点重试再读一次';

/// 失败说明固定在页面顶部时的下一步：按钮就在说明旁边，指出位置即可。
const retryAtTop = '可以在页面顶部重试';

/// 需要重新点一次同一个动作时的下一步。
const retryAgain = '可以再点一次';

/// 选了一项但这次没有写成功时的下一步：让用户重新选一次。
const retryReselect = '可以重新选择一次';

/// 关掉之后再打开一次这个面板或页面。
const retryReopen = '可以再打开一次';

/// 网络故障时的下一步：恢复连接之后重试。
const retryNetwork = '可以检查网络后重试';

/// 数据包内容有问题时的下一步：检查之后重试。
const retryPackage = '可以检查数据包后重试';

/// 暂时没有可点的重试入口时的下一步：稍后再来，不再指出具体按钮。
const retryLater = '可以稍后再试';

/// 翻页失败时的下一步：底部那枚按钮仍然在，再点一次即可。
const retryLoadMore = '可以再点一次“加载更多结果”';

/// 本地读写失败时给界面看的一句说明。
///
/// 说明只回答三件事：哪一步没有完成、已经有的内容是否还在、接下来可以做什么。
/// 异常原文不进入界面，由本机诊断记录保存排障所需的类型、消息与调用栈。已经是
/// 给人看的领域错误保留原说明，再补上保留状态与下一步，避免把“已有原文”或
/// “时段冲突”退化成一句笼统的失败；模型调用只取按类型归类的一句，不把配置、
/// 响应体或密钥带出来。
String failureNotice(
  Object error, {
  required String action,
  String? kept,
  String? next,
}) {
  final known = _knownMessage(error)?.replaceFirst(RegExp(r'。$'), '');
  final suffix = [
    if (kept != null && kept.trim().isNotEmpty) kept.trim(),
    if (next != null && next.trim().isNotEmpty) next.trim(),
  ].join('。');
  if (known != null) {
    return suffix.isEmpty ? known : '$known，$suffix。';
  }
  final head = '$action没有完成';
  return suffix.isEmpty ? '$head。' : '$head，$suffix。';
}

/// 已经是给人看的错误，直接保留它的说法；其余异常由调用方按动作改写。
String? _knownMessage(Object error) => switch (error) {
  // 可预期失败带着写给人看的说明，界面原样显示并补上保留状态与下一步。
  UserFailure(:final message) => message,
  BackupException(:final message) => message,
  PageNumberTaken() => error.toString(),
  RevisionStaleHead() => error.toString(),
  LlmException(:final shortText) => '模型调用失败（$shortText）',
  LlmConfigReadFailure() => '读取模型配置失败',
  ServerProblem(:final userMessage) => userMessage,
  AccountSignedOut(:final userMessage) => userMessage,
  AccountConfigException(:final message) => message,
  SyncSchemaMismatch() => error.toString(),
  SyncLogRebaselineRequired() => error.toString(),
  SyncIdentityChanged() => error.toString(),
  // 同步侧这几类都带着已经写给人看的说明：快照重建要确认、历史压缩缺快照、
  // 快照字节对不上、首次基线要确认；落到通用兜底会把“接下来能做什么”丢掉
  // （ADR-0046）。
  BaselineConfirmationRequired(:final message) => message,
  SyncHistoryCompacted(:final userMessage) => userMessage,
  SyncSnapshotProblem(:final message) => message,
  // 回放预检发现云端序列里有一条提交本机落不下去：这不是网络问题，重试也
  // 不会通过，必须按它自己的说明显示（Issue #24）。
  SyncReplayProblem(:final message) => message,
  _ => null,
};
