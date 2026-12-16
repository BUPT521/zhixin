import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/question.dart';

import '../support/test_db.dart';

void main() {
  test('主动复习队列按目标与标签交集筛选，先到期再最久未练', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final tags = KnowledgeTagRepository(db);
    final questions = QuestionRepository(db, tags: tags);
    final goal = await tasks.createGoal(title: '概率');
    final other = await tasks.createGoal(title: '线代');
    final tagA = await tags.ensure('条件概率', goalId: goal);
    final tagB = await tags.ensure('贝叶斯', goalId: goal);
    final now = DateTime.utc(2026, 12, 17, 9);

    final due = await questions.create(
      goalId: goal,
      stem: '到期题',
      nextReviewAt: now.subtract(const Duration(hours: 1)),
      lastAttemptedAt: now.subtract(const Duration(days: 4)),
    );
    await questions.setTags(due, ['条件概率', '贝叶斯'], goalId: goal);

    final never = await questions.create(goalId: goal, stem: '没练过');
    await questions.setTags(never, ['条件概率', '贝叶斯'], goalId: goal);

    final old = await questions.create(
      goalId: goal,
      stem: '久未练',
      mastery: QuestionMastery.mastered,
      lastAttemptedAt: now.subtract(const Duration(days: 5)),
    );
    await questions.setTags(old, ['条件概率', '贝叶斯'], goalId: goal);

    final onlyA = await questions.create(goalId: goal, stem: '只有第一个标签');
    await questions.setTags(onlyA, ['条件概率'], goalId: goal);

    final elsewhere = await questions.create(
      goalId: other,
      stem: '别的目标',
      nextReviewAt: now.subtract(const Duration(hours: 1)),
    );
    await questions.setTags(elsewhere, ['条件概率', '贝叶斯'], goalId: other);

    var queue = await questions.reviewQueue(
      goalId: goal,
      tagIds: [tagA, tagB],
      now: now,
    );
    expect(queue.map((question) => question.id).toList(), [
      due,
      never,
      old,
    ], reason: '标签取交集，已掌握题也进队列；到期题排前，其余最久未练优先');

    queue = await questions.reviewQueue(goalId: goal, now: now);
    expect(queue.map((question) => question.id).toList(), [
      due,
      never,
      onlyA,
      old,
    ], reason: '不选标签时列出目标内的全部题；没练过的排在练过之前');

    queue = await questions.reviewQueue(now: now);
    expect(queue.map((question) => question.id).toSet(), {
      due,
      onlyA,
      never,
      old,
      elsewhere,
    });
  });
}
