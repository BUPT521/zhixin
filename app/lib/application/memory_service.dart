import '../data/db/write_transactions.dart';
import '../data/db/undo_changes.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/memory_repository.dart';
import '../domain/models/chat_message.dart' show MessageRole;
import '../domain/models/memory.dart';
import '../domain/models/memory_draft.dart' show MemoryDraftSnapshot;
import '../domain/models/question.dart' show QuestionText;
import '../domain/models/write_result.dart';
import '../domain/models/zhixin_link.dart';
import '../domain/rules/search_terms.dart';
import '../domain/rules/text.dart' show truncateCodePoints;
import '../domain/rules/time_format.dart';
import '../domain/rules/uuid_v7.dart';
import 'paged_result.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'user_failure.dart';

/// 只供回看用的出处。失效时保留关联标识和说明，不提供旧正文或跳转目标。
typedef MemoryOrigin = ({
  String id,
  String label,
  ZhixinLink? target,
  int? pageNo,
  String? attemptId,
});
typedef MemoryOrigins = Map<String, List<MemoryOrigin>>;

/// 同一字段在别处也改过。编辑框用最新记录和当前输入供用户核对。
final class MemoryEditConflict implements Exception {
  const MemoryEditConflict(this.current);
  final Memory current;
}

/// 记忆查找条件（ADR-0153）：正文关键词、是否仅置顶常驻与是否已删除。
class MemorySearchQuery {
  const MemorySearchQuery({
    this.text = '',
    this.onlyPinned = false,
    this.onlyDeleted = false,
  });

  final String text;
  final bool onlyPinned;
  final bool onlyDeleted;

  bool get isDefault => text.trim().isEmpty && !onlyPinned && !onlyDeleted;

  @override
  bool operator ==(Object other) =>
      other is MemorySearchQuery &&
      other.text == text &&
      other.onlyPinned == onlyPinned &&
      other.onlyDeleted == onlyDeleted;

  @override
  int get hashCode => Object.hash(text, onlyPinned, onlyDeleted);
}

/// 记忆页服务：列出、筛选、相似提醒、新增、编辑、软删除与恢复。
class MemoryService {
  MemoryService(
    this.repository, {
    required this.transactions,
    required this.runtime,
    this.receipts,
  });

  final MemoryRepository repository;
  final WriteTransactions transactions;
  final ServiceRuntime runtime;
  final ActionReceiptRepository? receipts;

  Stream<List<Memory>> watchMemories() =>
      runtime.watch(tables: ScreenTables.memoryPage, read: list);

  Stream<MemoryOrigins> watchOrigins(Set<String> ids) => runtime.watch(
    tables: ScreenTables.memoryOrigins,
    read: () => origins(ids),
  );

  Future<MemoryOrigins> origins(Set<String> ids) async {
    final result = <String, List<MemoryOrigin>>{};
    if (ids.isEmpty) return result;
    final rows = await repository.origins(ids);
    final now = runtime.policy.now;
    String brief(String? value) => truncateCodePoints(
      (value ?? '').replaceAll(RegExp(r'\s+'), ' ').trim(),
      36,
    );
    for (final row in rows) {
      ZhixinLink? target;
      String? attemptId;
      var label = '来源已删除';
      switch (row.targetTable) {
        case 'message':
        case 'conversation':
          final id = row.conversationId;
          if (id == null) break;
          final title = brief(row.conversationTitle);
          final isMessage = row.targetTable == 'message';
          target = ZhixinLink.conversation(
            id,
            messageId: isMessage ? row.targetId : null,
          );
          if (!isMessage) {
            label = title.isEmpty ? '未命名讨论' : '讨论 · $title';
            break;
          }
          final role = MessageRole.fromValue(row.messageRole);
          final at = optionalDateTime(row.messageCreatedAt);
          final excerpt = brief(row.messageExcerpt);
          label = [
            role == MessageRole.user ? '你的原话' : '搭子的回答',
            if (at != null) sourceTime(at, now: now),
            if (title.isNotEmpty) title,
            if (excerpt.isNotEmpty && excerpt != title) excerpt,
          ].join(' · ');
        case 'question':
        case 'attempt':
          final id = row.questionId;
          if (id == null) break;
          final body = QuestionText.decode(row.questionStem ?? '');
          final title = brief(body.title.isEmpty ? body.stem : body.title);
          if (row.targetTable == 'attempt') {
            final at = optionalDateTime(row.submittedAt);
            if (at == null) {
              label = '这次作答尚未提交';
              break;
            }
            attemptId = row.targetId;
            label = '作答 · ${sourceTime(at, now: now)}';
          } else {
            label = '题目';
          }
          if (title.isNotEmpty) label = '$label · $title';
          target = ZhixinLink(kind: ZhixinLinkKind.question, id: id);
        case 'material_page':
        case 'material':
          final id = row.materialId;
          if (id == null) break;
          final title = brief(row.materialTitle);
          label = title.isEmpty ? '未命名材料' : title;
          if (row.pageNo != null) label = '$label · 第 ${row.pageNo} 页';
          target = ZhixinLink(kind: ZhixinLinkKind.material, id: id);
        default:
          label = '来源暂时无法打开';
      }
      (result[row.sourceId] ??= []).add((
        id: row.linkId,
        label: label,
        target: target,
        pageNo: target == null ? null : row.pageNo,
        attemptId: attemptId,
      ));
    }
    return result;
  }

  Future<List<Memory>> list({bool includeDeleted = false}) =>
      repository.list(includeDeleted: includeDeleted);

  Future<PagedResult<Memory>> search(
    MemorySearchQuery query, {
    int offset = 0,
    int pageSize = kSearchPageSize,
  }) async {
    final memories = await list(includeDeleted: query.onlyDeleted);
    final matched = memories
        .where((memory) => _matches(memory, query))
        .toList(growable: false);
    final page = matched.skip(offset).take(pageSize).toList(growable: false);
    return PagedResult(
      items: page,
      hasMore: offset + page.length < matched.length,
      nextOffset: offset + page.length,
      total: matched.length,
    );
  }

  bool _matches(Memory memory, MemorySearchQuery query) {
    if (query.onlyDeleted != memory.deleted) return false;
    if (query.onlyPinned && !memory.isPinned) return false;
    final text = query.text.trim().toLowerCase();
    if (text.isEmpty) return true;
    return memory.content.toLowerCase().contains(text);
  }

  /// 用户手写一条记忆时，列出可能重复的已有有效条目，不拦截保存。
  Future<List<Memory>> similar(String content, {int limit = 3}) async {
    final text = content.trim();
    if (text.runes.length < 2 || limit <= 0) return const [];
    final wanted = bigrams(text).toSet();
    if (wanted.isEmpty) return const [];
    final now = runtime.policy.now;
    final memories = await repository.list();
    final scored = <(int, Memory)>[];
    final minScore = wanted.length <= 1 ? 1 : 2;
    for (final memory in memories) {
      if (!memory.isValidAt(now)) continue;
      final score = bigrams(memory.content).toSet().intersection(wanted).length;
      if (score >= minScore) scored.add((score, memory));
    }
    scored.sort((left, right) => right.$1.compareTo(left.$1));
    return [for (final entry in scored.take(limit)) entry.$2];
  }

  Future<WriteResult> save(
    Memory memory, {
    required String content,
    bool? isPinned,
    DateTime? validUntil,
  }) {
    final text = content.trim();
    if (text.isEmpty) throw const UserFailure('记忆内容不能为空');
    final editsText = text != memory.content;
    final editsExpiry = !_sameValidUntil(memory.validUntil, validUntil);
    return transactions.run((txn) async {
      final current = await repository.byId(memory.id, transaction: txn);
      if (current == null) throw const UserFailure('这条记忆已不存在');
      // 查找结果或编辑弹窗可能早于最近一次同步，未编辑的字段沿用库中现值。
      if ((editsText &&
              current.content != memory.content &&
              current.content != text) ||
          (editsExpiry &&
              !_sameValidUntil(current.validUntil, memory.validUntil) &&
              !_sameValidUntil(current.validUntil, validUntil))) {
        throw MemoryEditConflict(current);
      }
      final nextText = editsText ? text : current.content;
      final nextPinned = isPinned != null && isPinned != memory.isPinned
          ? isPinned
          : current.isPinned;
      final nextExpiry = editsExpiry ? validUntil : current.validUntil;
      final changed = {
        if (current.content != nextText) 'content',
        if (current.isPinned != nextPinned) 'is_pinned',
        if (!_sameValidUntil(current.validUntil, nextExpiry)) 'valid_until',
      };
      if (changed.isEmpty) {
        return const WriteResult.skipped('这条记忆没有变化');
      }
      final undo = UndoChanges(txn);
      await undo.capture('memory', memory.id, only: changed);
      await repository.updateContent(
        memory.id,
        content: nextText,
        isPinned: nextPinned,
        validUntil: nextExpiry,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'edit_memory',
        summary: '编辑记忆：$nextText',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> add({
    required String content,
    bool isPinned = false,
    DateTime? validUntil,
  }) {
    final text = content.trim();
    if (text.isEmpty) throw const UserFailure('记忆内容不能为空');
    return transactions.run((txn) async {
      final memoryId = newUuidV7();
      final undo = UndoChanges(txn);
      undo.created('memory', memoryId);
      await repository.create(
        id: memoryId,
        content: text,
        isPinned: isPinned,
        validUntil: validUntil,
        link: null,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'add_memory',
        summary: '记下记忆：$text',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> delete(Memory memory) {
    return transactions.run((txn) async {
      final id = memory.id;
      final current = await repository.byId(id, transaction: txn);
      if (current == null || current.deleted) {
        return const WriteResult.skipped('这条记忆已不存在');
      }
      if (!MemoryDraftSnapshot.of(memory).matches(current)) {
        return const WriteResult.skipped('这条记忆已在别处修改，未删除。请核对最新内容。');
      }
      final undo = UndoChanges(txn);
      await undo.capture('memory', id, only: {'deleted_at'});
      await repository.delete(id, transaction: txn);
      await receipts?.create(
        actionKind: 'delete_memory',
        summary: '删除记忆：${current.content}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> restore(String id) {
    return transactions.run((txn) async {
      await repository.restore(id, transaction: txn);
      return txn.result();
    });
  }

  bool _sameValidUntil(DateTime? left, DateTime? right) {
    if (left == null || right == null) return left == right;
    return formatDateTime(left) == formatDateTime(right);
  }
}
