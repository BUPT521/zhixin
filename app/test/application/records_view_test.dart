import 'package:drift/drift.dart' show DatabaseConnectionUser;
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/result.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 记录页读取不调用模型；这里只需要一个能通过装配的替身。
class _UnusedAi implements BuddyAi {
  @override
  Future<Result<LlmConfig?>> config() async => const Success(null);

  @override
  Future<BuddyReply> ask({
    required BuddyContext context,
    required List<ChatMessage> history,
    required String text,
    String? inputMessageId,
    List<LlmImage> images = const [],
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
    LlmConfigSnapshot? configSnapshot,
  }) => throw UnsupportedError('记录页读取不调用模型');
}

/// 统计一次记录页读取发出了多少条生成查询，用来给“记录列表与仓库”留基线。
class _CountingDatabase implements RawDatabase {
  _CountingDatabase(this._inner);

  final RawDatabase _inner;
  int selects = 0;

  @override
  DatabaseConnectionUser? get driftConnection => _inner.driftConnection;

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) =>
      _inner.execute(sql, arguments);

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => _inner.rawQuery(sql, arguments);

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) {
    selects++;
    return _inner.selectGenerated(query);
  }

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _inner.writeGenerated(query);

  @override
  Future<T> transaction<T>(Future<T> Function(RawExecutor txn) action) =>
      _inner.transaction(action);

  @override
  Future<T> withoutForeignKeys<T>(Future<T> Function() action) =>
      _inner.withoutForeignKeys(action);

  @override
  Future<void> close() => _inner.close();
}

void main() {
  test('记录页的语句数不随一页题目增加：每页固定七条生成查询', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final counted = _CountingDatabase(rig.db);
    final tags = KnowledgeTagRepository(counted);
    final questions = QuestionRepository(counted, tags: tags);
    final attempts = AttemptRepository(counted);
    final conversations = ConversationRepository(counted);
    final memories = MemoryRepository(counted);
    final receipts = ActionReceiptRepository(counted);
    final tasks = TaskRepository(counted);
    final learning = LearningService(
      questions: questions,
      attempts: attempts,
      conversations: conversations,
      tags: tags,
      memories: memories,
      receipts: receipts,
      tasks: tasks,
      ai: _UnusedAi(),
      context: ContextService(
        tasks: tasks,
        attempts: attempts,
        memories: memories,
        conversations: conversations,
        materials: MaterialRepository(counted),
        runtime: testRuntime(),
      ),
      runtime: testRuntime(),
      transactions: rig.transactions,
    );

    Future<String> seed(int index) async {
      final id = await questions.create(stem: '第 $index 题');
      await attempts.ensureOpen(id);
      await questions.setTags(id, ['知识点 $index']);
      return id;
    }

    for (var index = 0; index < 2; index++) {
      await seed(index);
    }
    counted.selects = 0;
    var view = await learning.recordsView(limit: 30);
    final twoQuestions = counted.selects;
    expect(twoQuestions, 7, reason: '目标、记录、题目、标签各一条，页内作答两条');

    for (var index = 2; index < 24; index++) {
      await seed(index);
    }
    counted.selects = 0;
    view = await learning.recordsView(limit: 30);
    expect(counted.selects, twoQuestions, reason: '一页题目共用固定条数的语句');
    expect(counted.selects, lessThanOrEqualTo(8));

    expect(view.questions, hasLength(24));
    final first = view.questions.firstWhere((q) => q.stem == '第 0 题');
    expect(first.tags.single.name, '知识点 0');
    expect(first.openDraft, isNotNull);
    expect(first.lastAttempt, isNull);
  });
}
