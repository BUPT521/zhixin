import 'dart:convert';

import '../../domain/models/study.dart';
import '../../domain/models/zhixin_link.dart';
import '../../domain/rules/uuid_v5.dart';
import '../../domain/rules/uuid_v7.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

/// 一条关联的两端：目标表名与目标主键。
typedef Target = (String, String);

/// 写入一条关联；同一五元组已有活跃行时不重复写。
///
/// 关联主键由 `(kind, source_table, source_id, target_table, target_id)` 推出
/// （01 第 1 章、B2），两台设备离线各自建立同一条关联会得到同一行。
Future<void> putLink(
  WriteTransaction txn,
  String kind,
  String sourceTable,
  String sourceId,
  String targetTable,
  String targetId,
) async {
  final id = uuidV5('link|$kind|$sourceTable|$sourceId|$targetTable|$targetId');
  final row = (await txn.executor.selectGenerated(
    (db) => db.linkState(id).get(),
  )).firstOrNull;

  if (row != null && row.deletedAt == null) return;
  final fields = {
    'kind': kind,
    'source_table': sourceTable,
    'source_id': sourceId,
    'target_table': targetTable,
    'target_id': targetId,
    'deleted_at': null,
  };
  if (row == null) {
    await txn.insertValues('link', {'id': id, ...fields});
  } else {
    await txn.updateValues('link', id, fields);
  }
  await txn.enqueueOutbox('link', id);
}

/// 用 [targets] 替换主体在 [kind] 关联上的全部活跃行；未列出的旧关联被软删。
///
/// [pinned] 非空时只处理指向常用标签或非常用标签的那一部分，让“常用标签”
/// 与“细标签”两组关联各自替换，互不覆盖。
Future<void> replaceLinks(
  WriteTransaction txn,
  String table,
  String id,
  String kind,
  Set<Target> targets, {
  bool? pinned,
}) async {
  final rows = await txn.executor.selectGenerated(
    (db) => db.replacementLinks(table, id, kind, pinned).get(),
  );

  final pending = targets.toSet();
  for (final row in rows) {
    final target = (row.targetTable, row.targetId);
    if (pending.remove(target)) continue;
    final linkId = row.id;
    await txn.softDeleteValues('link', linkId);
    await txn.enqueueOutbox('link', linkId);
  }
  for (final (targetTable, targetId) in pending) {
    await putLink(txn, kind, table, id, targetTable, targetId);
  }
}

/// 用 [tags] 整体替换主体的标签关联（清单 B5）。
///
/// 已有的标签按主键复用，只有名称的新标签按规范化名称新建；常用与非常用标签
/// 一起替换，不再分两组写入。标签本身不软删，撤销时只回退本次关联。
Future<void> replaceTagLinks(
  WriteTransaction txn,
  String table,
  String id,
  Iterable<Tag> tags,
) async {
  final targets = <Target>{};
  for (final tag in tags) {
    targets.add(('tag', await _resolveTag(txn, tag)));
  }
  await replaceLinks(txn, table, id, 'tag', targets);
}

/// 给主体补一个标签；已有同一标签时直接返回，不重复写关联。
Future<String> addTagLink(
  WriteTransaction txn,
  String table,
  String id,
  Tag tag,
) async {
  final tagId = await _resolveTag(txn, tag);
  await putLink(txn, 'tag', table, id, 'tag', tagId);
  return tagId;
}

/// 解除主体与一个标签的关联；标签行保持不动。
Future<void> removeTagLink(
  WriteTransaction txn,
  String table,
  String id,
  String tagId,
) async {
  final linkId = uuidV5('link|tag|$table|$id|tag|$tagId');
  final row = (await txn.executor.selectGenerated(
    (db) => db.linkState(linkId).get(),
  )).firstOrNull;

  if (row == null || row.deletedAt != null) return;
  await txn.softDeleteValues('link', linkId);
  await txn.enqueueOutbox('link', linkId);
}

/// 标签主键：已有主键直接沿用，否则按规范化名称复用或新建。
Future<String> _resolveTag(WriteTransaction txn, Tag tag) async {
  final id = tag.id;
  if (id.isNotEmpty) {
    final rows = await txn.executor.selectGenerated(
      (db) => db.activeTagId(id).get(),
    );

    if (rows.isNotEmpty) return id;
  }
  return ensureTag(
    txn,
    tag.title,
    pinned: tag.isPinned,
    targetDate: tag.targetDate,
  );
}

/// 把来源对象上的（非常用）标签复制到结果对象；只复制，不联动。
Future<void> copyTags(
  WriteTransaction txn,
  String sourceTable,
  String sourceId,
  String destTable,
  String destId,
) async {
  final rows = await txn.executor.selectGenerated(
    (db) => db.regularTagIds(sourceTable, sourceId).get(),
  );

  for (final row in rows) {
    await putLink(txn, 'tag', destTable, destId, 'tag', row);
  }
}

/// 按规范化名称取标签，没有就新建；返回标签主键（01“标签的身份”）。
///
/// 先复用任意活跃同名标签，再用 `tag|<名称>` 推出主键；该主键已被改名或删除
/// 的标签占用时改用 UUIDv7，避免覆盖旧名称或复活旧关联。
Future<String> ensureTag(
  WriteTransaction txn,
  String name, {
  bool pinned = false,
  String? targetDate,
  String? id,
}) async {
  final normalized = normalizeKnowledgeTagName(name);
  if (normalized.isEmpty) throw ArgumentError('标签名称不能为空');
  final key = uuidV5('tag|$normalized');
  final rows = await txn.executor.selectGenerated(
    (db) => db.tagCandidates(key).get(),
  );

  for (final row in rows) {
    if (row.deletedAt != null) continue;
    if (normalizeKnowledgeTagName(row.name) != normalized) {
      continue;
    }
    final existing = row.id;
    if ((pinned && !row.isPinned) ||
        (targetDate != null && row.targetDate != targetDate)) {
      await txn.updateValues('tag', existing, {
        if (pinned) 'is_pinned': 1,
        'target_date': ?targetDate,
      });
      await txn.enqueueOutbox('tag', existing);
    }
    return existing;
  }
  final actual = id ?? (rows.any((row) => row.id == key) ? newUuidV7() : key);
  await txn.insertValues('tag', {
    'id': actual,
    'name': name.trim(),
    'target_date': targetDate,
    'is_pinned': pinned ? 1 : 0,
  });
  await txn.enqueueOutbox('tag', actual);
  return actual;
}

/// 设置主体的常用标签（原课程），同一时刻只保留一个。
Future<void> setPinned(
  WriteTransaction txn,
  String table,
  String id,
  String? tagId,
) => replaceLinks(txn, table, id, 'tag', {
  if (tagId != null) ('tag', tagId),
}, pinned: true);

/// 替换主体的细标签；[names] 是显示名，未存在的标签按规范化名称新建。
Future<void> setTagNames(
  WriteTransaction txn,
  String table,
  String id,
  Iterable<String> names,
) async {
  final targets = <Target>{};
  for (final name in names) {
    if (name.trim().isEmpty) continue;
    targets.add(('tag', await ensureTag(txn, name)));
  }
  await replaceLinks(txn, table, id, 'tag', targets, pinned: false);
}

/// 设置主体的来源（`origin` 关联）；同一主体只保留一个来源。
Future<void> setOrigin(
  WriteTransaction txn,
  String table,
  String id,
  ZhixinLink? origin,
) => replaceLinks(txn, table, id, 'origin', {
  if (origin != null)
    if (origin.messageId != null)
      ('message', origin.messageId!)
    else
      (
        origin.kind == ZhixinLinkKind.learningGoal ? 'tag' : origin.kind.value,
        origin.id,
      ),
});

/// 设置主体关联的材料或材料页（`about` 关联）。
///
/// 给了页码且本机有这一页时指向材料页，否则指向整份材料；两者都给空表示解除。
Future<void> setMaterial(
  WriteTransaction txn,
  String table,
  String id,
  String? materialId,
  int? pageNo,
) async {
  final page = materialId == null || pageNo == null
      ? null
      : (await txn.executor.selectGenerated(
          (db) => db.activePageId(materialId, pageNo).get(),
        )).firstOrNull;

  await replaceLinks(txn, table, id, 'about', {
    if (page != null)
      ('material_page', page)
    else if (materialId != null)
      ('material', materialId),
  });
}

/// 一个主体的关联汇总，供题目、讨论、材料、待办与记忆共用。
class Relations {
  /// 对象上的全部标签，按关联建立时间倒序；常用与非常用混在同一份列表里。
  final tagItems = <Tag>[];

  /// 常用标签主键，按关联建立时间倒序。
  List<String> get pinned => [
    for (final tag in tagItems)
      if (tag.isPinned) tag.id,
  ];

  /// 非常用标签名称，按关联建立时间倒序。
  List<String> get tags => [
    for (final tag in tagItems)
      if (!tag.isPinned) tag.title,
  ];

  /// `about` 指向的题目主键。
  final questions = <String>[];

  /// `about` 指向的材料与材料页；整份材料的页码为空。
  final materials = <(String, int?)>[];

  /// `origin` 指向的来源。
  ZhixinLink? origin;

  bool get isEmpty =>
      tagItems.isEmpty &&
      questions.isEmpty &&
      materials.isEmpty &&
      origin == null;
}

/// 按整批对象读取关联，避免列表按行发起数据库请求。
Future<Map<String, Relations>> relations(
  RawExecutor db,
  String table,
  Iterable<String> ids,
) async {
  final result = <String, Relations>{};
  final keys = ids.toSet().toList(growable: false);
  if (keys.isEmpty) return result;
  final rows = await db.selectGenerated(
    (db) => db.relationsForIds(table, jsonEncode(keys)).get(),
  );

  for (final row in rows) {
    final item = result.putIfAbsent(row.sourceId, Relations.new);
    final target = row.targetId;
    switch (row.kind) {
      case 'tag':
        final name = row.tagName;
        if (name == null) continue;
        item.tagItems.add(
          Tag(
            id: target,
            title: name,
            targetDate: row.tagTargetDate,
            isPinned: row.tagPinned == true,
            createdAt: DateTime.tryParse(row.tagCreatedAt ?? ''),
          ),
        );
      case 'about':
        if (row.questionId != null) {
          item.questions.add(target);
          continue;
        }
        final material = row.materialId;
        if (material == null) continue;
        item.materials.add((material, row.pageNo));
      case 'origin':
        if (item.origin != null) continue;
        final kind = row.targetTable == 'tag'
            ? ZhixinLinkKind.learningGoal
            : ZhixinLinkKind.fromValue(row.targetTable);
        if (kind == null) continue;
        final conversation = row.messageConversationId;
        item.origin = conversation == null
            ? ZhixinLink(kind: kind, id: target)
            : ZhixinLink.conversation(conversation, messageId: target);
    }
  }
  return result;
}

/// 归属链共用一个删除时间；恢复时只接纳同次级联标记的行（B3）。
Future<bool> cascade(
  WriteTransaction txn,
  String table,
  String id, {
  required bool restore,
  String? expected,
}) async {
  final parent = (await txn.executor.rawQuery(
    'SELECT deleted_at FROM "$table" WHERE id = ?',
    [id],
  )).firstOrNull;
  if (parent == null) return false;
  final stamp = parent['deleted_at'] as String?;
  if (restore != (stamp != null)) return false;
  if (expected != null && stamp != expected) return false;

  Future<void> visit(String name, String key) async {
    final child = switch (name) {
      'question' => ('attempt', 'question_id'),
      'attempt' => ('conversation', 'attempt_id'),
      'conversation' => ('message', 'conversation_id'),
      'material' => ('material_page', 'material_id'),
      _ => null,
    };
    if (child != null) {
      final rows = await txn.executor.rawQuery(
        'SELECT id FROM "${child.$1}" WHERE "${child.$2}" = ? AND deleted_at IS ?',
        [key, stamp],
      );
      for (final row in rows) {
        await visit(child.$1, row['id'] as String);
      }
    }
    if (restore) {
      await txn.restoreValues(name, key);
    } else {
      await txn.softDeleteValues(name, key);
    }
    await txn.enqueueOutbox(name, key);
  }

  await visit(table, id);
  return true;
}
