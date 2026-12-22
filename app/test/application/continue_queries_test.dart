import 'package:flutter_test/flutter_test.dart';

import 'package:zhixin/data/repository/continue_queries.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/data/db/raw_executor.dart';

import '../support/test_db.dart';

void main() {
  late RawDatabase db;
  late DateTime now;

  Future<void> open() async {
    db = await openTestDb();
    addTearDown(db.close);
    now = DateTime.utc(2026, 12, 17, 9);
  }

  DateTime clock() => now;

  group('空库判断', () {
    test('完全没有内容时为空库，任何一类内容出现之后就不再是空库', () async {
      await open();
      final queries = ContinueQueries(db);
      expect(await queries.isLibraryEmpty(), isTrue);

      await QuestionRepository(db, clock: clock).create(stem: '有题了');
      expect(await queries.isLibraryEmpty(), isFalse);
    });

    test('只有材料、讨论、事项或目标也不是空库', () async {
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
    });
  });
}
