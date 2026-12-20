import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/continue_service.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/continue_queries.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/study_log_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 今天页“接着来”的只读查询：未提交草稿、材料续读、空库判断与三类合并顺序。
void main() {
  late RawDatabase db;
  late DateTime now;

  Future<void> open() async {
    db = await openTestDb();
    addTearDown(db.close);
    now = DateTime.utc(2026, 12, 17, 9);
  }

  DateTime clock() => now;

  group('未提交草稿', () {
    test('只取有内容的未提交草稿，按最近保存倒序，修改时间跟着最新', () async {
      await open();
      final queries = ContinueQueries(db);
      final tags = KnowledgeTagRepository(db, clock: clock);
      final questions = QuestionRepository(db, tags: tags, clock: clock);
      final attempts = AttemptRepository(db, clock: clock);

      final first = await questions.create(stem: '第一题');
      final second = await questions.create(stem: '第二题');
      final empty = await questions.create(stem: '没写字的题');
      final submitted = await questions.create(stem: '已提交的题');
      final imageOnly = await questions.create(imageHashes: ['hash-1']);

      now = DateTime.utc(2026, 12, 17, 9, 5);
      final firstAttempt = await attempts.ensureOpen(first, draftText: '先写到这里');
      now = DateTime.utc(2026, 12, 17, 9, 10);
      await attempts.ensureOpen(second, draftText: '第二题草稿');
      now = DateTime.utc(2026, 12, 17, 9, 15);
      await attempts.ensureOpen(empty);
      now = DateTime.utc(2026, 12, 17, 9, 20);
      final submittedAttempt = await attempts.ensureOpen(submitted);
      await attempts.saveDraft(submittedAttempt.id, draftText: '准备提交');
      await attempts.submit(submittedAttempt.id, answerText: '答案');
      now = DateTime.utc(2026, 12, 17, 9, 25);
      await attempts.ensureOpen(imageOnly, draftText: '');
      await attempts.saveDraft(
        (await attempts.openFor(imageOnly))!.id,
        draftText: '',
        solutionNote: '只写了思路',
      );

      var drafts = await queries.drafts();
      expect(drafts.map((draft) => draft.questionId), [
        imageOnly,
        second,
        first,
      ], reason: '没写字的、已经提交的都不算草稿');
      expect(drafts.first.title, '图片题目');
      expect(drafts[1].title, '第二题');

      // 把第一题的草稿重新写一次，它应该回到最前；清空的草稿不再出现。
      now = DateTime.utc(2026, 12, 17, 9, 30);
      await attempts.saveDraft(firstAttempt.id, draftText: '重新写的第一题');
      drafts = await queries.drafts(limit: 3);
      expect(drafts.map((draft) => draft.questionId), [
        first,
        imageOnly,
        second,
      ]);
      expect(drafts.first.updatedAt, DateTime.utc(2026, 12, 17, 9, 30));
      expect(await queries.drafts(limit: 1), hasLength(1));
      expect(await queries.drafts(limit: 0), isEmpty);

      now = DateTime.utc(2026, 12, 17, 9, 35);
      await attempts.saveDraft(firstAttempt.id, draftText: '');
      await attempts.saveDraft(
        firstAttempt.id,
        draftText: '',
        solutionNote: '',
      );
      drafts = await queries.drafts();
      expect(drafts.map((draft) => draft.questionId), [imageOnly, second]);
      expect(submittedAttempt.id, isNotEmpty);
      expect((await attempts.openFor(empty))!.answerText, isEmpty);
    });

    test('没有草稿时返回空', () async {
      await open();
      expect(await ContinueQueries(db).drafts(), isEmpty);
    });
  });

  group('材料续读', () {
    test('只读过或首次打开过的材料出现，按最近阅读倒序并带出有效总页数', () async {
      await open();
      final queries = ContinueQueries(db);
      final materials = MaterialRepository(db, clock: clock);

      final unread = await materials.create(title: '还没读的讲义', totalPages: 10);
      await materials.addPage(materialId: unread, pageNo: 1, content: '第一页');
      expect(
        await queries.continuedMaterials(),
        isEmpty,
        reason: '只导入没读过的材料不出现',
      );

      now = DateTime.utc(2026, 12, 17, 9, 10);
      final first = await materials.create(title: '高等数学讲义', totalPages: 120);
      await materials.addPage(materialId: first, pageNo: 1, content: '第一页');
      now = DateTime.utc(2026, 12, 17, 9, 20);
      await materials.setLastReadPage(first, 41);

      var continued = await queries.continuedMaterials();
      expect(continued.map((material) => material.materialId), [first]);
      expect(continued.single.title, '高等数学讲义');
      expect(continued.single.pageNo, 41);
      expect(continued.single.totalPages, 120);
      expect(continued.single.updatedAt, DateTime.utc(2026, 12, 17, 9, 20));

      // 首次打开停在第 1 页也要推进 updated_at，之后同页重复打开不再改时间。
      now = DateTime.utc(2026, 12, 17, 9, 25);
      final onepage = await materials.create(title: '一页速记', totalPages: 1);
      await materials.addPage(materialId: onepage, pageNo: 1, content: '只有这一页');
      now = DateTime.utc(2026, 12, 17, 9, 26);
      await materials.setLastReadPage(onepage, 1);
      continued = await queries.continuedMaterials();
      expect(continued.map((material) => material.materialId), [
        onepage,
        first,
      ]);
      expect(continued.first.pageNo, 1);
      expect(continued.first.totalPages, 1);

      now = DateTime.utc(2026, 12, 17, 9, 40);
      await materials.setLastReadPage(onepage, 1);
      now = DateTime.utc(2026, 12, 17, 9, 45);
      await materials.setLastReadPage(first, 42);
      continued = await queries.continuedMaterials();
      expect(continued.map((material) => material.materialId), [
        first,
        onepage,
      ]);
      expect(continued.first.pageNo, 42);
      expect(continued.first.updatedAt, DateTime.utc(2026, 12, 17, 9, 45));

      // 没有记录总页数时取已录入的页数。
      now = DateTime.utc(2026, 12, 17, 10);
      final counted = await materials.create(title: '没有总页数的讲义');
      await materials.addPage(materialId: counted, pageNo: 1, content: '一');
      await materials.addPage(materialId: counted, pageNo: 2, content: '二');
      await materials.addPage(materialId: counted, pageNo: 3, content: '三');
      now = DateTime.utc(2026, 12, 17, 10, 5);
      await materials.setLastReadPage(counted, 2);
      final loaded = await queries.continuedMaterials(limit: 1);
      expect(loaded.single.materialId, counted);
      expect(loaded.single.totalPages, 3);
      expect(await queries.continuedMaterials(limit: 0), isEmpty);
    });

    test('没有读过的材料时返回空', () async {
      await open();
      final materials = MaterialRepository(db, clock: clock);
      await materials.create(title: '刚导入的讲义', totalPages: 5);
      expect(await ContinueQueries(db).continuedMaterials(), isEmpty);
    });
  });

  group('空库判断', () {
    test('完全没有内容时为空库，任何一类内容出现之后就不再是空库', () async {
      await open();
      final queries = ContinueQueries(db);
      expect(await queries.isLibraryEmpty(), isTrue);

      await QuestionRepository(
        db,
        tags: KnowledgeTagRepository(db, clock: clock),
        clock: clock,
      ).create(stem: '有题了');
      expect(await queries.isLibraryEmpty(), isFalse);
    });

    test('只有材料、讨论、事项、目标或学习记录也不是空库', () async {
      Future<bool> after(Future<void> Function() seed) async {
        await open();
        await seed();
        return ContinueQueries(db).isLibraryEmpty();
      }

      expect(
        await after(
          () => MaterialRepository(db, clock: clock).create(title: '讲义'),
        ),
        isFalse,
      );
      expect(
        await after(
          () => ConversationRepository(db, clock: clock).create(title: '讨论'),
        ),
        isFalse,
      );
      expect(
        await after(
          () => TaskRepository(db, clock: clock).createItem(title: '事项'),
        ),
        isFalse,
      );
      expect(
        await after(
          () => TaskRepository(db, clock: clock).createGoal(title: '目标'),
        ),
        isFalse,
      );
      expect(
        await after(
          () => StudyLogRepository(db, clock: clock).insert(
            mode: StudyLogMode.manual,
            startedAt: now.subtract(const Duration(minutes: 30)),
            endedAt: now,
            durationSeconds: 30 * 60,
          ),
        ),
        isFalse,
      );
    });
  });

  group('继续入口合并', () {
    test('草稿、材料与讨论按最近时间混排并只取前三条', () async {
      await open();
      final tags = KnowledgeTagRepository(db, clock: clock);
      final questions = QuestionRepository(db, tags: tags, clock: clock);
      final attempts = AttemptRepository(db, clock: clock);
      final materials = MaterialRepository(db, clock: clock);
      final conversations = ConversationRepository(db, clock: clock);

      final questionId = await questions.create(stem: '最早保存的题');
      now = DateTime.utc(2026, 12, 17, 9, 5);
      final draft = await attempts.ensureOpen(questionId, draftText: '草稿');
      now = DateTime.utc(2026, 12, 17, 9, 10);
      final materialId = await materials.create(
        title: '中午读的讲义',
        totalPages: 30,
      );
      await materials.setLastReadPage(materialId, 12);
      now = DateTime.utc(2026, 12, 17, 9, 20);
      final conversationId = await conversations.create(title: '最新的讨论');

      final service = ContinueService(
        conversations: conversations,
        queries: ContinueQueries(db),
        activity: () async => const NowActivity(),
        runtime: testRuntime(policy: () => TimePolicy(clock: clock)),
      );
      final entries = await service.load();
      expect(entries.map((entry) => entry.key), [
        'conversation:$conversationId',
        'material:$materialId',
        'draft:$questionId',
      ]);
      expect(entries.first, isA<ConversationContinueEntry>());
      expect(entries[1], isA<MaterialContinueEntry>());
      expect(entries.last, isA<DraftContinueEntry>());
      expect(draft.id, isNotEmpty);

      final home = await service.loadHome();
      expect(home.continueEntries, hasLength(3));
      expect(home.libraryEmpty, isFalse);
      expect(await service.load(limit: 0), isEmpty);
    });

    test('同一时刻草稿排在材料前，材料排在讨论前', () async {
      await open();
      final tags = KnowledgeTagRepository(db, clock: clock);
      final questions = QuestionRepository(db, tags: tags, clock: clock);
      final attempts = AttemptRepository(db, clock: clock);
      final materials = MaterialRepository(db, clock: clock);
      final conversations = ConversationRepository(db, clock: clock);
      now = DateTime.utc(2026, 12, 17, 10);
      final questionId = await questions.create(stem: '题');
      await attempts.ensureOpen(questionId, draftText: '草稿');
      final materialId = await materials.create(title: '讲义', totalPages: 3);
      await materials.setLastReadPage(materialId, 2);
      await conversations.create(title: '讨论');
      final service = ContinueService(
        conversations: conversations,
        queries: ContinueQueries(db),
        activity: () async => const NowActivity(),
        runtime: testRuntime(policy: () => TimePolicy(clock: clock)),
      );
      final entries = await service.load();
      expect(entries.map((entry) => entry.runtimeType), [
        DraftContinueEntry,
        MaterialContinueEntry,
        ConversationContinueEntry,
      ]);
    });
  });
}
