import '../data/db/write_transactions.dart';
import '../data/repository/memory_repository.dart';
import '../domain/models/memory.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/revision_actions.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/uuid_v5.dart';
import 'memory_usage_service.dart';
import 'service_runtime.dart';

/// 一条“很久没用到”的整理建议：目标记忆、隔了多少天与依据。
///
/// 打开页面时现算，不另存；接受时在事务里再核对一次 `updated_at`，期间被另一
/// 台设备或模型改过就跳过，避免把旧内容写回去（长期记忆整理方案第 4 节）。
class MemoryTidySuggestion {
  const MemoryTidySuggestion({
    required this.memory,
    required this.idleDays,
    required this.basis,
  });

  final Memory memory;
  final int idleDays;

  /// 给人看的一句依据，例如“62 天没有进入回答”。
  final String basis;
}

/// 用户对一条整理建议的动作：保留、设置有效期或删除。
enum MemoryTidyAction { keep, expire, delete }

/// 记忆建议页下半块“整理建议”：列出很久没进入回答的条目，由用户决定去留。
///
/// 规则全在本机、不调用模型：常驻条目不提出，新写入的记忆在保护期内不提出，
/// 计时从最近使用、最近确认保留、创建与本机开始记录统计四个时刻里最晚的一个
/// 算起。保留只写 `reviewed_at`，设置有效期与删除走记忆页同一套提交与撤销。
class MemoryTidyService {
  MemoryTidyService({
    required this.memories,
    required this.transactions,
    required this.runtime,
    this.statsStartedAtSource,
    this.usageTotalsSource,
    this.idleDays = memoryIdleDays,
    this.protectionDays = memoryProtectionDays,
  });

  final MemoryRepository memories;
  final WriteTransactions transactions;
  final ServiceRuntime runtime;

  /// 本机开始记录统计的时刻；为空时无法区分“从来没用过”与“刚开始记录”。
  final Future<DateTime?> Function()? statsStartedAtSource;

  /// 全部设备的使用合计；为空时按没有使用统计处理。
  final Future<Map<String, MemoryUsage>> Function()? usageTotalsSource;

  /// “很久”的天数。
  final int idleDays;

  /// 新写入记忆的保护期：这段时间内不提出整理建议。
  final int protectionDays;

  /// 现算当前需要整理的条目，按空闲天数从多到少排。
  Future<List<MemoryTidySuggestion>> suggestions({DateTime? now}) async {
    final at = now ?? runtime.policy.now;
    final started = await statsStartedAtSource?.call();
    // 没有统计起点时无法区分“从来没用过”和“这台设备刚开始记录”，不提出。
    if (started == null) return const [];
    final rows = await memories.list();
    final stats =
        await usageTotalsSource?.call() ?? const <String, MemoryUsage>{};
    final result = <MemoryTidySuggestion>[];
    for (final memory in rows) {
      if (memory.resident || !memory.isValidAt(at)) continue;
      final created = memory.createdAt;
      if (created != null && at.difference(created).inDays < protectionDays) {
        continue;
      }
      final last = _latest([
        memory.reviewedAt,
        stats[memory.id]?.lastUsedAt,
        created,
        started,
      ]);
      if (last == null) continue;
      final idle = at.difference(last).inDays;
      if (idle < idleDays) continue;
      result.add(
        MemoryTidySuggestion(
          memory: memory,
          idleDays: idle,
          basis: '$idle 天没有进入回答',
        ),
      );
    }
    result.sort((left, right) => right.idleDays.compareTo(left.idleDays));
    return result;
  }

  /// 用户选“保留”：只写 `reviewed_at`，计时从现在重新开始。
  Future<WriteResult> keep(MemoryTidySuggestion suggestion, {String? uid}) =>
      _run(
        suggestion,
        keepMemoryAction,
        (txn, current) => memories.markReviewed(
          current.id,
          at: runtime.policy.now,
          transaction: txn,
        ),
        uid: uid,
      );

  /// 用户选“设置有效期”：写新的有效期，其余字段保持不变。
  Future<WriteResult> expire(
    MemoryTidySuggestion suggestion,
    DateTime until, {
    String? uid,
  }) {
    final now = runtime.policy.now;
    if (!until.isAfter(now)) {
      return Future.value(const WriteResult.skipped('有效期要晚于当前时间'));
    }
    if (until.isAfter(DateTime(now.year + 10, now.month, now.day))) {
      return Future.value(const WriteResult.skipped('有效期最多到十年后'));
    }
    return _run(
      suggestion,
      editMemoryAction,
      (txn, current) => memories.updateContent(
        current.id,
        content: current.content,
        kind: current.kind,
        scope: current.scope,
        searchTerms: current.searchTerms,
        validUntil: until,
        transaction: txn,
      ),
      uid: uid,
    );
  }

  /// 用户选“删除”：软删除，撤销时恢复为有效。
  Future<WriteResult> delete(MemoryTidySuggestion suggestion, {String? uid}) =>
      _run(
        suggestion,
        deleteMemoryAction,
        (txn, current) => memories.delete(current.id, transaction: txn),
        uid: uid,
      );

  /// 在一个事务里核对版本并写入；版本变了就跳过并说明。
  Future<WriteResult> _run(
    MemoryTidySuggestion suggestion,
    String label,
    Future<void> Function(WriteTransaction txn, Memory current) write, {
    String? uid,
  }) {
    final expected = suggestion.memory.updatedAt;
    return transactions.run(
      (txn) async {
        final current = await memories.byId(
          suggestion.memory.id,
          transaction: txn,
        );
        if (current == null ||
            !_sameTime(current.updatedAt, expected) ||
            !current.active) {
          return WriteResult.skipped('这条记忆已经改过或删除，按最新的内容处理。');
        }
        await write(txn, current);
        return txn.result();
      },
      label: label,
      uid:
          uid ??
          uuidV5(
            '${suggestion.memory.id}\n'
            '${expected == null ? '' : formatDateTime(expected)}\n$label',
          ),
      onDuplicate: (commit) => WriteResult.committed(commit.id),
    );
  }

  static bool _sameTime(DateTime? left, DateTime? right) {
    if (left == null || right == null) return left == right;
    return formatDateTime(left) == formatDateTime(right);
  }

  static DateTime? _latest(List<DateTime?> times) {
    DateTime? latest;
    for (final time in times) {
      if (time == null) continue;
      if (latest == null || time.isAfter(latest)) latest = time;
    }
    return latest;
  }
}
