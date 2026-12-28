import 'dart:convert' show jsonEncode;

import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import 'link_repository.dart' as links;
import '../../domain/models/material.dart'
    show MaterialPageUnavailable, MaterialSourceKind;
import '../../domain/models/question.dart';
import '../../domain/models/study.dart' show Tag;
import '../../domain/models/zhixin_link.dart';
import '../../domain/rules/attachments.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 独立题目（01 `question`）：题干、参考解法、掌握度、间隔复习调度，以及与
/// 标签、来源、材料页的关联。
///
/// 归属用列、关联用 `link`（B4）：题目的标签、来源与材料页都写在关联表里，
/// 读取时按整页对象批量取回，写入与 `sync_outbox` 同一次提交。
class QuestionRepository {
  QuestionRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  /// 只还原题目自身的列；标签、来源与材料页由 [relationsFor] 批量补齐。
  static Question fromRow(QuestionRow row) {
    final body = QuestionText.decode(row.stem);
    return Question(
      id: row.id,
      title: body.title,
      stem: body.stem,
      imageHashes: decodeStoredAttachmentPaths(row.imageHashesJson),
      referenceSolution: row.referenceSolution,
      mastery: QuestionMastery.fromValue(row.mastery),
      intervalDays: row.intervalDays,
      nextReviewAt: optionalDateTime(row.nextReviewAt),
      createdAt: optionalDateTime(row.createdAt),
      updatedAt: optionalDateTime(row.updatedAt),
      deletedAt: optionalDateTime(row.deletedAt),
    );
  }

  /// 给一批题目补上标签、来源与材料页关联。
  Future<List<Question>> relationsFor(
    List<Question> items, {
    WriteTransaction? transaction,
  }) async {
    if (items.isEmpty) return items;
    final executor = writeExecutor(transaction, _db);
    final related = await links.relations(
      executor,
      'question',
      items.map((question) => question.id),
    );
    return [
      for (final question in items) _apply(question, related[question.id]),
    ];
  }

  static Question _apply(Question question, links.Relations? related) {
    if (related == null || related.isEmpty) return question;
    final material = related.materials.firstOrNull;
    return question.copyWith(
      goalId: related.pinned.firstOrNull,
      tags: related.tagItems,
      materialId: material?.$1,
      pageNo: material?.$2,
      originLink: related.origin,
    );
  }

  /// 今日待复习的到期队列：已到建议复习时间且未标记为已掌握，按到期时间升序。
  Future<List<Question>> due(DateTime now) async {
    final rows = await _db.selectGenerated(
      (db) => db.dueQuestionsQueue(formatDateTime(now)).get(),
    );
    return relationsFor(rows.map(fromRow).toList(growable: false));
  }

  Future<int> dueCount(DateTime now) => _db.selectGenerated(
    (db) => db.dueQuestionCount(formatDateTime(now)).getSingle(),
  );

  Future<Map<String, Map<QuestionMastery, int>>> masteryByTag() async {
    final rows = await _db.selectGenerated(
      (db) => db.questionMasteryByTag().get(),
    );
    final counts = <String, Map<QuestionMastery, int>>{};
    for (final row in rows) {
      final levels = counts[row.tagId] ??= {};
      final level = QuestionMastery.fromValue(row.mastery);
      levels[level] = (levels[level] ?? 0) + row.total;
    }
    return counts;
  }

  /// 题库列表：按常用标签、材料、掌握度或标签名称筛选，按最近练习时间倒序。
  Future<List<Question>> list({
    String? goalId,
    String? materialId,
    QuestionMastery? mastery,
    String? tagName,
    RecordsDueFilter? dueFilter,
    DateTime? now,
    int? limit,
  }) async {
    final at = now ?? _clock();
    final local = at.toLocal();
    final days = switch (dueFilter) {
      RecordsDueFilter.today => 1,
      RecordsDueFilter.threeDays => 4,
      _ => 0,
    };
    final rows = await _db.selectGenerated(
      (db) => db
          .questionsList(
            days == 0
                ? null
                : formatDateTime(DateTime(local.year, local.month, local.day)),
            days == 0
                ? null
                : formatDateTime(
                    DateTime(local.year, local.month, local.day + days),
                  ),
            dueFilter == RecordsDueFilter.overdue ? formatDateTime(at) : null,
            dueFilter == RecordsDueFilter.unscheduled,
            goalId,
            materialId,
            mastery?.value,
            tagName,
            limit,
          )
          .get(),
    );
    return relationsFor(rows.map(fromRow).toList(growable: false));
  }

  /// 按结果页的顺序读取这一批题目和关联，省略已删除的题目。
  Future<List<Question>> byIds(Set<String> ids) async {
    if (ids.isEmpty) return const [];
    final rows = await _db.selectGenerated(
      (db) => db.questionsByCandidateIds(jsonEncode(ids.toList())).get(),
    );
    return relationsFor(rows.map(fromRow).toList(growable: false));
  }

  /// 只为实际命中的题目读取参考解法、标签与来源。两步查询共用同一段读锁。
  Future<List<Question>> duplicateCandidates({
    required bool Function(String)? matchesStem,
    required Set<String> imageHashes,
  }) async {
    final rows = await _db.selectGenerated((db) async {
      final both = <String>[], sameText = <String>[], sameImage = <String>[];
      for (final row in await db.questionDuplicateKeys().get()) {
        final text =
            matchesStem?.call(QuestionText.decode(row.stem).stem) ?? false;
        final image =
            imageHashes.isNotEmpty &&
            decodeStoredAttachmentPaths(row.imageHashesJson)
                .any(imageHashes.contains);
        if (text && image) {
          both.add(row.id);
        } else if (text) {
          sameText.add(row.id);
        } else if (image) {
          sameImage.add(row.id);
        }
      }
      final ids = [...both, ...sameText, ...sameImage];
      if (ids.isEmpty) return const <QuestionRow>[];
      return db.questionsByCandidateIds(jsonEncode(ids)).get();
    });
    return relationsFor(rows.map(fromRow).toList(growable: false));
  }

  Future<List<Question>> ofConversation(String conversationId) async {
    final rows = await _db.selectGenerated(
      (db) => db.questionsOfConversation(conversationId).get(),
    );
    return relationsFor(rows.map(fromRow).toList(growable: false));
  }

  Future<Question?> byId(String id, {WriteTransaction? transaction}) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.questionById(id).getSingleOrNull(),
    );
    if (row == null) return null;
    final items = await relationsFor([fromRow(row)], transaction: transaction);
    return items.first;
  }

  Future<Question?> load(String id, {WriteTransaction? transaction}) =>
      byId(id, transaction: transaction);

  Future<List<Question>> forMaterialPage(String pageId) async {
    final rows = await _db.selectGenerated(
      (db) => db.questionsForMaterialPage(pageId).get(),
    );
    return relationsFor(rows.map(fromRow).toList(growable: false));
  }

  /// 与题目的默认材料保持相同顺序。只供详情页读取，无需加载各页的正文。
  Future<QuestionMaterialSources> materialSources(
    String id, {
    WriteTransaction? transaction,
  }) async {
    final rows = await writeExecutor(
      transaction,
      _db,
    ).selectGenerated((db) => db.questionMaterialSources(id).get());
    final available = <QuestionMaterialSource>[];
    var deleted = false;
    var unavailable = false;
    for (final row in rows) {
      if (row.materialDeletedAt != null || row.pageDeletedAt != null) {
        deleted = true;
      } else if (row.materialId == null) {
        unavailable = true;
      } else {
        available.add((
          linkId: row.linkId,
          linkUpdatedAt: row.linkUpdatedAt,
          materialId: row.materialId!,
          title: row.title!,
          sourceKind: MaterialSourceKind.fromValue(row.sourceKind),
          pageId: row.pageId,
          pageNo: row.pageNo,
          label: row.label ?? '',
        ));
      }
    }
    return QuestionMaterialSources(
      available: available,
      hasDeleted: deleted,
      hasUnavailable: unavailable,
    );
  }

  /// 只关联用户选中的那一页。同一页码已换成另一页时不能改挂新页或整份材料。
  Future<void> addMaterialPage(
    String id, {
    required String materialId,
    required int pageNo,
    required String? pageId,
    required WriteTransaction transaction,
  }) async {
    final active = await transaction.executor.selectGenerated(
      (db) => db.activePageId(materialId, pageNo).getSingleOrNull(),
    );
    if (active == null || (pageId != null && active != pageId)) {
      throw const MaterialPageUnavailable();
    }
    await links.putLink(
      transaction,
      'about',
      'question',
      id,
      'material_page',
      active,
    );
  }

  Future<bool> sourceCurrent(
    String id,
    QuestionMaterialSource source, {
    WriteTransaction? transaction,
  }) async {
    final current = await materialSources(id, transaction: transaction);
    return current.available.any(
      (item) =>
          item.linkId == source.linkId &&
          item.materialId == source.materialId &&
          item.pageNo == source.pageNo &&
          item.pageId == source.pageId &&
          sameStoredInstant(item.linkUpdatedAt, source.linkUpdatedAt),
    );
  }

  /// 不用整组替换，避免抹掉并发新增或暂在回收站中的其他出处。
  Future<bool> removeMaterialSource(
    String id,
    QuestionMaterialSource source, {
    required WriteTransaction transaction,
  }) async {
    if (!await sourceCurrent(id, source, transaction: transaction)) {
      return false;
    }
    await transaction.writeSynced(
      'link',
      source.linkId,
      (db) => db.softDeleteLink(transaction.stamp, source.linkId),
    );
    return true;
  }

  /// 新建一道题；主键由写入方生成，图片以内容哈希保存。
  ///
  /// 来源讨论既可以传 [originLink]，也可以传会话与消息标识；标签按规范化名称
  /// 复用或新建，材料页按 `(materialId, pageNo)` 指向本机那一页。
  Future<String> create({
    String? id,
    String? goalId,
    String? materialId,
    int? pageNo,
    ZhixinLink? originLink,
    String? conversationId,
    String? originMessageId,
    String title = '',
    String stem = '',
    List<String> imageHashes = const [],
    String referenceSolution = '',
    List<String> tags = const [],
    QuestionMastery mastery = QuestionMastery.unrated,
    int intervalDays = 0,
    DateTime? nextReviewAt,
    WriteTransaction? transaction,
  }) async {
    final questionId = id ?? newUuidV7();
    final images = _cleanHashes(imageHashes);
    final link =
        originLink ??
        (conversationId == null
            ? null
            : ZhixinLink.of(
                ZhixinLinkKind.conversation,
                conversationId,
                messageId: originMessageId,
              ));
    await _scope(transaction, (txn) async {
      await txn.writeSynced(
        'question',
        questionId,
        (db) => db.insertQuestion(
          questionId,
          QuestionText.encode(title, stem.trim()),
          jsonEncode(images),
          referenceSolution,
          mastery == QuestionMastery.unknown
              ? QuestionMastery.unrated.value
              : mastery.value,
          intervalDays,
          nextReviewAt == null ? null : formatDateTime(nextReviewAt),
          txn.stamp,
        ),
      );
      await links.setPinned(txn, 'question', questionId, goalId);
      await links.setMaterial(txn, 'question', questionId, materialId, pageNo);
      await links.setTagNames(txn, 'question', questionId, tags);
      await links.setOrigin(txn, 'question', questionId, link);
    });
    return questionId;
  }

  /// 改写题干、题图与参考解法。没有指定要更换的关联时，保留所有关联，
  /// 包括暂时因材料在回收站里而不可见的出处。
  Future<void> updateContent(
    String id, {
    String title = '',
    required String stem,
    String? goalId,
    String? materialId,
    int? pageNo,
    ZhixinLink? originLink,
    List<String> imageHashes = const [],
    String referenceSolution = '',
    List<String>? tags,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.writeSynced(
      'question',
      id,
      (db) => db.updateQuestionContent(
        QuestionText.encode(title, stem.trim()),
        jsonEncode(_cleanHashes(imageHashes)),
        referenceSolution,
        txn.stamp,
        id,
      ),
    );
    if (goalId != null) await links.setPinned(txn, 'question', id, goalId);
    if (materialId != null) {
      await links.setMaterial(txn, 'question', id, materialId, pageNo);
    }
    if (tags != null) {
      await links.setTagNames(txn, 'question', id, tags);
    }
    if (originLink != null) {
      await links.setOrigin(txn, 'question', id, originLink);
    }
  });

  /// 一次提交结算之后的掌握度、间隔与到期时间；[MasteryTransition] 已保证
  /// 已掌握时到期时间为空。次数只在本机按作答回放，不再落列（B7）。
  Future<void> applySchedule(
    String id,
    MasteryTransition transition, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.writeSynced(
      'question',
      id,
      (db) => db.scheduleQuestion(
        transition.mastery.value,
        transition.intervalDays,
        transition.nextReviewAt == null
            ? null
            : formatDateTime(transition.nextReviewAt!),
        txn.stamp,
        id,
      ),
    ),
  );

  /// 覆盖细标签；名称未存在时新建，已有标签复用（B5）。
  Future<void> setTags(
    String questionId,
    Iterable<String> names, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.setTagNames(txn, 'question', questionId, names);
    await txn.writeSynced(
      'question',
      questionId,
      (db) => db.touchQuestion(txn.stamp, questionId),
    );
  });

  Future<List<String>> tagsFor(String questionId) async {
    final question = await byId(questionId);
    return question?.tagNames ?? const [];
  }

  /// 整体替换题目的标签列表（清单 B5）；常用与非常用标签一起写。
  Future<void> setTagList(
    String questionId,
    List<Tag> tags, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.replaceTagLinks(txn, 'question', questionId, tags);
    await txn.writeSynced(
      'question',
      questionId,
      (db) => db.touchQuestion(txn.stamp, questionId),
    );
  });

  /// 给题目补一个标签；已有同一标签时不重复写入。
  Future<void> addTag(
    String questionId,
    Tag tag, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.addTagLink(txn, 'question', questionId, tag);
    await txn.writeSynced(
      'question',
      questionId,
      (db) => db.touchQuestion(txn.stamp, questionId),
    );
  });

  /// 解除题目与一个标签的关联；标签本身与其它标签保持不变。
  Future<void> removeTag(
    String questionId,
    String tagId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.removeTagLink(txn, 'question', questionId, tagId);
    await txn.writeSynced(
      'question',
      questionId,
      (db) => db.touchQuestion(txn.stamp, questionId),
    );
  });

  /// 把题目移到另一个常用标签（原“标签”）或移出；只改关联，不动题干与调度。
  Future<void> setGoal(
    String id,
    String? tagId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.setPinned(txn, 'question', id, tagId);
    await txn.writeSynced(
      'question',
      id,
      (db) => db.touchQuestion(txn.stamp, id),
    );
  });

  /// 软删除题目，同时按同一删除时间级联作答与求助线程（B3）。
  Future<void> delete(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await links.cascade(txn, 'question', id, restore: false);
      });

  Future<void> restore(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await links.cascade(txn, 'question', id, restore: true);
      });

  /// 去掉空白与重复的附件哈希，保持出现顺序。
  static List<String> _cleanHashes(Iterable<String> hashes) => [
    for (final hash in {for (final hash in hashes) hash.trim()})
      if (hash.isNotEmpty) hash,
  ];
}

/// 标签名称的写入规范化：去首尾空白、丢弃空名、去重并稳定排序。
List<String> normalizeQuestionTags(Iterable<String> names) {
  final unique = <String>{
    for (final name in names)
      if (name.trim().isNotEmpty) name.trim(),
  }.toList(growable: false);
  unique.sort();
  return unique;
}
