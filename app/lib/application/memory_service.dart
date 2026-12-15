import 'dart:convert';

import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/material_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/memory.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/search_terms.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/uuid_v7.dart';
import 'paged_result.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'user_failure.dart';

/// 生成记忆页与筛选面板共用的范围键；与业务库外键保持一致。
String memoryGoalScopeKey(String goalId) => 'goal:$goalId';
String memoryMaterialScopeKey(String materialId) => 'material:$materialId';

/// 记忆页的一屏：记忆条目与适用范围的名字。
class MemoryPageView {
  const MemoryPageView({required this.memories, required this.scopeLabels});

  final List<Memory> memories;
  final Map<String, String> scopeLabels;

  String? labelFor(Memory memory) {
    final parts = <String>[];
    if (memory.goalId case final goalId?) {
      parts.add(scopeLabels[memoryGoalScopeKey(goalId)] ?? '限定目标');
    }
    if (memory.materialId case final materialId?) {
      parts.add(scopeLabels[memoryMaterialScopeKey(materialId)] ?? '限定材料');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

/// 记忆查找的适用范围条件：全部、仅全局（无目标与材料限制），或某个目标/材料。
class MemoryScopeFilter {
  const MemoryScopeFilter.all() : scope = null, onlyUnscoped = false;

  const MemoryScopeFilter.unscoped() : scope = null, onlyUnscoped = true;

  const MemoryScopeFilter.scoped(String this.scope) : onlyUnscoped = false;

  MemoryScopeFilter.goal(String goalId)
    : scope = memoryGoalScopeKey(goalId),
      onlyUnscoped = false;

  MemoryScopeFilter.material(String materialId)
    : scope = memoryMaterialScopeKey(materialId),
      onlyUnscoped = false;

  final String? scope;
  final bool onlyUnscoped;

  bool get isAll => scope == null && !onlyUnscoped;

  bool matches(Memory memory) {
    if (onlyUnscoped) return memory.goalId == null && memory.materialId == null;
    final key = scope;
    if (key == null) return true;
    if (key.startsWith('goal:')) {
      return memory.goalId == key.substring('goal:'.length);
    }
    if (key.startsWith('material:')) {
      return memory.materialId == key.substring('material:'.length);
    }
    return false;
  }

  @override
  bool operator ==(Object other) =>
      other is MemoryScopeFilter &&
      other.scope == scope &&
      other.onlyUnscoped == onlyUnscoped;

  @override
  int get hashCode => Object.hash(scope, onlyUnscoped);
}

/// 记忆查找条件（ADR-0124）：正文、范围、是否仅置顶常驻与是否已删除。
class MemorySearchQuery {
  const MemorySearchQuery({
    this.text = '',
    this.scope = const MemoryScopeFilter.all(),
    this.onlyPinned = false,
    this.onlyDeleted = false,
  });

  final String text;
  final MemoryScopeFilter scope;
  final bool onlyPinned;
  final bool onlyDeleted;

  bool get isDefault =>
      text.trim().isEmpty && scope.isAll && !onlyPinned && !onlyDeleted;

  @override
  bool operator ==(Object other) =>
      other is MemorySearchQuery &&
      other.text == text &&
      other.scope == scope &&
      other.onlyPinned == onlyPinned &&
      other.onlyDeleted == onlyDeleted;

  @override
  int get hashCode => Object.hash(text, scope, onlyPinned, onlyDeleted);
}

/// 记忆页服务：列出、筛选、相似提醒、新增、编辑、软删除与恢复。
class MemoryService {
  MemoryService(
    this.repository, {
    required this.tasks,
    required this.materials,
    required this.transactions,
    required this.runtime,
    this.receipts,
  });

  final MemoryRepository repository;
  final TaskRepository tasks;
  final MaterialRepository materials;
  final WriteTransactions transactions;
  final ServiceRuntime runtime;
  final ActionReceiptRepository? receipts;

  Stream<MemoryPageView> watchMemories() =>
      runtime.watch(tables: ScreenTables.memoryPage, read: loadPage);

  Future<MemoryPageView> loadPage() async {
    final (memories, goals, materialRows) = await (
      list(),
      tasks.goals(),
      materials.list(),
    ).wait;
    return MemoryPageView(
      memories: memories,
      scopeLabels: {
        for (final goal in goals)
          memoryGoalScopeKey(goal.id): '目标：${goal.title}',
        for (final material in materialRows)
          memoryMaterialScopeKey(material.id): '材料：${material.title}',
      },
    );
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
    if (!query.scope.matches(memory)) return false;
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
    String? goalId,
    String? materialId,
    bool? isPinned,
    DateTime? validUntil,
    bool clearScope = false,
  }) {
    final text = content.trim();
    if (text.isEmpty) throw const UserFailure('记忆内容不能为空');
    final nextGoalId = clearScope ? null : (goalId ?? memory.goalId);
    final nextMaterialId = clearScope
        ? null
        : (materialId ?? memory.materialId);
    final nextPinned = isPinned ?? memory.isPinned;
    return transactions.run((txn) async {
      final current = await repository.byId(memory.id, transaction: txn);
      if (current == null) throw const UserFailure('这条记忆已不存在');
      if (current.content == text &&
          current.goalId == nextGoalId &&
          current.materialId == nextMaterialId &&
          current.isPinned == nextPinned &&
          _sameValidUntil(current.validUntil, validUntil)) {
        return const WriteResult.skipped('这条记忆没有变化');
      }
      await repository.updateContent(
        memory.id,
        content: text,
        goalId: nextGoalId,
        materialId: nextMaterialId,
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
            'goal_id': current.goalId,
            'material_id': current.materialId,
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
    String? goalId,
    String? materialId,
    bool isPinned = false,
    DateTime? validUntil,
  }) {
    final text = content.trim();
    if (text.isEmpty) throw const UserFailure('记忆内容不能为空');
    return transactions.run((txn) async {
      final memoryId = newUuidV7();
      await repository.create(
        id: memoryId,
        goalId: goalId,
        materialId: materialId,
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
