import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/link_repository.dart' as links;
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/study.dart';

import '../support/counting_database.dart';
import '../support/test_db.dart';

void main() {
  test('确认作答只批量读取单题待办，跳过多题、材料、已完成和已删待办', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final questions = QuestionRepository(rig.db);
    final question = await questions.create(stem: '求导');
    final other = await questions.create(stem: '求积分');
    final material = await MaterialRepository(rig.db).create(title: '讲义');
    final tasks = TaskRepository(rig.db);
    final singles = [
      for (var i = 0; i < 5; i++)
        await tasks.createItem(title: '复习 $i', questionId: question),
    ];
    await tasks.createItem(title: '其他', questionId: other);
    await tasks.createItem(
      title: '已完成',
      questionId: question,
      status: PlanItemStatus.done,
    );
    await tasks.deleteItem(
      await tasks.createItem(title: '删除', questionId: question),
    );
    final multi = await tasks.createItem(title: '两题', questionId: question);
    final mixed = await tasks.createItem(title: '题目和材料', questionId: question);
    await rig.transactions.run((txn) async {
      await links.putLink(txn, 'about', 'plan_item', multi, 'question', other);
      await links.putLink(
        txn,
        'about',
        'plan_item',
        mixed,
        'material',
        material,
      );
    });
    final counted = CountingDatabase(rig.db);
    final reader = TaskRepository(counted);
    expect(
      await reader.todosForSingleQuestion(question),
      unorderedEquals(singles),
    );
    expect(counted.selects, 2);
    expect(await reader.todosForSingleQuestion('missing'), isEmpty);
    expect(counted.selects, 3, reason: '无候选时无需查询关联');
  });

  test('同一事务重复改动同一行只写一次待推队列，未命中更新不入队', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final db = rig.db;
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
    final goal = await tasks.createGoal(title: '数学');
    final id = await questions.create(stem: '练习');
    await db.execute('CREATE TEMP TABLE pushes (tbl TEXT)');
    for (final op in ['INSERT', 'UPDATE']) {
      await db.execute(
        'CREATE TEMP TRIGGER count_$op AFTER $op ON sync_outbox '
        'BEGIN INSERT INTO pushes VALUES(NEW.table_name); END',
      );
    }
    await rig.transactions.run((txn) async {
      await questions.setGoal(id, goal, transaction: txn);
      await questions.setGoal(id, goal, transaction: txn);
      await tasks.setPinned('missing', true, transaction: txn);
    });
    final rows = await db.rawQuery('SELECT tbl FROM pushes');
    expect(
      rows.map((row) => row['tbl']),
      unorderedEquals(['question', 'link']),
    );
    await questions.setGoal(id, null);
    expect(await db.rawQuery('SELECT tbl FROM pushes'), hasLength(4));
  });

  test('分别替换常用标签与细标签时保留另一组关联，重新添加能恢复原关联', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
    final goal = await tasks.createGoal(title: '数学');
    final id = await questions.create(stem: '练习', goalId: goal, tags: ['导数']);

    await questions.setTags(id, ['积分']);
    final changed = (await questions.byId(id))!;
    expect(changed.goalId, goal);
    expect(changed.tagNames, unorderedEquals(['数学', '积分']));

    await questions.setGoal(id, null);
    expect((await questions.byId(id))!.tagNames, ['积分']);
    await questions.setGoal(id, goal);
    await questions.setTags(id, ['导数']);
    expect((await questions.byId(id))!.tagNames, unorderedEquals(['数学', '导数']));
  });
}
