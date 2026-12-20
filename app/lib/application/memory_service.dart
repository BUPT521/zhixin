import 'dart:convert';

import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/memory_repository.dart';
import '../domain/models/memory.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/search_terms.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/uuid_v7.dart';
import 'paged_result.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'user_failure.dart';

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
    for (final memory in memories) {
      if (!memory.isValidAt(now)) continue;
      final score = bigrams(memory.content).toSet().intersection(wanted).length;
      if (score >= 2) scored.add((score, memory));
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
    final nextPinned = isPinned ?? memory.isPinned;
    return transactions.run((txn) async {
      final current = await repository.byId(memory.id, transaction: txn);
      if (current == null) throw const UserFailure('这条记忆已不存在');
      if (current.content == text &&
          current.isPinned == nextPinned &&
          _sameValidUntil(current.validUntil, validUntil)) {
        return const WriteResult.skipped('这条记忆没有变化');
      }
      await repository.updateContent(
        memory.id,
        content: text,
        isPinned: nextPinned,
        validUntil: validUntil,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'edit_memory',
        summary: '编辑记忆：$text',
        undoPayloadJson: jsonEncode({
          'op': 'restore_values',
          'table': 'memory',
          'row_id': current.id,
          'values': {
            'content': current.content,
            'is_pinned': current.isPinned ? 1 : 0,
            'valid_until': current.validUntil == null
                ? null
                : formatDateTime(current.validUntil!),
          },
        }),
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
      await repository.create(
        id: memoryId,
        content: text,
        isPinned: isPinned,
        validUntil: validUntil,
        sourceKind: MemorySourceKind.user,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'add_memory',
        summary: '记下记忆：$text',
        undoPayloadJson: jsonEncode({
          'op': 'undo_create',
          'table': 'memory',
          'row_id': memoryId,
        }),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> delete(String id) {
    return transactions.run((txn) async {
      final current = await repository.byId(id, transaction: txn);
      if (current == null || current.deleted) {
        return const WriteResult.skipped('这条记忆已不存在');
      }
      await repository.delete(id, transaction: txn);
      await receipts?.create(
        actionKind: 'delete_memory',
        summary: '删除记忆：${current.content}',
        undoPayloadJson: jsonEncode({
          'op': 'soft_delete',
          'table': 'memory',
          'row_id': id,
        }),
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
