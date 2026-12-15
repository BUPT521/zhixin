import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';

import '../../domain/models/chat_message.dart';
import '../../domain/models/chat_message_payload.dart';
import '../../domain/models/question.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/text.dart';
import '../../domain/rules/uuid_v7.dart';
import '../db/write_transactions.dart';
import 'attempt_mapping.dart';

/// 作答记录（01 `attempt`）：直接挂在一条学习记录上。
///
/// 题目状态不落库：列表按最近一条已提交尝试判断，错题是派生的筛选结果。
/// 一行未提交的尝试用来挂本次的草稿，提交时才写答案与自评；提示、讲解与检查
/// 存成带 `attempt_id` 的消息，不再写回尝试行。
class AttemptRepository {
  AttemptRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  Future<List<Attempt>> attemptsFor(String conversationId) async {
    final rows = await _db.selectGenerated(
      (db) => db.attemptsForConversation(conversationId).get(),
    );
    return Future.wait(rows.map((row) => _withHelps(_attemptOf(row))));
  }

  /// 表行直接还原成模型；字段映射与另外四处查询共用 [attemptFromFields]。
  static Attempt _attemptOf(AttemptRow row) => attemptFromFields(
    id: row.id,
    conversationId: row.conversationId,
    questionMessageId: row.questionMessageId,
    sessionId: row.sessionId,
    redoOfAttemptId: row.redoOfAttemptId,
    userAnswer: row.userAnswer,
    solution: row.solution,
    sourceMessageId: row.sourceMessageId,
    isCorrect: row.isCorrect,
    independent: row.independent,
    feedback: row.feedback,
    modelResult: row.modelResult,
    modelBasis: row.modelBasis,
    modelAt: row.modelAt,
    userBasis: row.userBasis,
    delayed: row.delayed,
    submittedAt: row.submittedAt,
    createdAt: row.createdAt,
  );

  static ChatMessage _messageOf(MessageRow row) => ChatMessage(
    id: row.id,
    conversationId: row.conversationId,
    role: MessageRole.fromValue(row.role),
    content: row.content,
    createdAt: optionalDateTime(row.createdAt),
    payload: ChatMessagePayload.decode(row.structuredJson),
  );

  /// 这次作答的帮助消息，按时间正序还原成视图。
  Future<List<HelpEntry>> helpsOf(
    String attemptId, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final rows = await executor.selectGenerated(
      (db) => db.messagesForAttempt(attemptId).get(),
    );
    return [
      for (final row in rows)
        if (row.role == MessageRole.assistant.value &&
            (row.content.trim().isNotEmpty ||
                row.structuredJson != null))
          HelpEntry.fromMessage(_messageOf(row)),
    ];
  }

  Future<Attempt> _withHelps(Attempt attempt) async =>
      attempt.copyWith(helps: await helpsOf(attempt.id));

  /// 这条记录最近一次学习场次的目标。
  ///
  /// 讨论与作答原先按尝试逐条读场次，一条记录答过几次就多几次读取；这里
  /// 一次联表取最近一个有目标的场次。
  Future<String?> recentSessionGoal(String conversationId) async {
    final rows = await _db.selectGenerated(
      (db) => db.sessionGoalOfConversation(conversationId).get(),
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 同一道题以前写下的困难，按提交时间倒序，最多 [limit] 条。
  ///
  /// 只取这道题自己的作答记录，避免其他课程的卡点进入本次上下文；当前这次
  /// 尝试不重复带入。
  Future<List<Attempt>> priorFeedback(
    String conversationId, {
    String? excludeAttemptId,
    int limit = 3,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db.priorFeedback(conversationId, limit + 1).get(),
    );
    return rows
        .map(_attemptOf)
        .where((attempt) => attempt.id != excludeAttemptId)
        .take(limit)
        .toList(growable: false);
  }

  Future<Attempt?> latestSubmitted(String conversationId) async {
    final row = await _db.selectGenerated(
      (db) => db.latestSubmittedAttempt(conversationId).getSingleOrNull(),
    );
    return row == null ? null : _withHelps(_attemptOf(row));
  }

  Future<Attempt?> attemptById(
    String id, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.attemptById(id).getSingleOrNull(),
    );
    if (row == null) return null;
    return _withHelps(_attemptOf(row));
  }

  /// 取这条学习记录里未提交的尝试，没有就建一条。
  ///
  /// 插入与查询在同一个语句里完成：两个“开始作答”同时到达时，后一个的
  /// `WHERE NOT EXISTS` 已经能看到前一个写入的草稿，因此只会留下一条。
  /// 调用方仍应把这段放进一次写入事务里，让场次与草稿属于同一条业务命令。
  Future<Attempt> ensureOpenAttempt(
    String conversationId, {
    String? questionMessageId,
    String? sessionId,
    String? redoOfAttemptId,
    bool delayed = false,
    WriteTransaction? transaction,
  }) async {
    final writer = writeExecutor(transaction, _db);
    Future<Attempt?> find() async {
      final row = await writer.selectGenerated(
        (db) => db.openAttempt(conversationId).getSingleOrNull(),
      );
      return row == null ? null : _withHelps(_attemptOf(row));
    }

    var attempt = await find();
    if (attempt == null) {
      final now = formatDateTime(_clock());
      await writer.writeGenerated(
        (db) => db.insertOpenAttempt(
          newUuidV7(),
          conversationId,
          questionMessageId,
          sessionId,
          redoOfAttemptId,
          delayed,
          now,
          now,
        ),
      );
      attempt = await find();
      if (attempt == null) {
        throw StateError('这次作答没有建立草稿，请重新打开题目');
      }
    }
    final sessionChanged = sessionId != null && attempt.sessionId != sessionId;
    final redoChanged =
        redoOfAttemptId != null && attempt.redoOfAttemptId != redoOfAttemptId;
    final questionChanged =
        questionMessageId != null &&
        attempt.questionMessageId != questionMessageId;
    final delayedChanged = delayed && !attempt.delayed;
    if (!sessionChanged &&
        !redoChanged &&
        !questionChanged &&
        !delayedChanged) {
      return attempt;
    }
    final attemptId = attempt.id;
    final stamp = formatDateTime(_clock());
    if (questionChanged) {
      await writer.writeGenerated(
        (db) => db.setAttemptQuestion(questionMessageId, stamp, attemptId),
      );
    }
    await writer.writeGenerated(
      (db) => db.updateOpenAttemptContext(
        sessionChanged ? sessionId : null,
        redoChanged ? redoOfAttemptId : null,
        delayedChanged ? true : null,
        stamp,
        attemptId,
      ),
    );
    return await find() ?? attempt;
  }

  /// 把整份作答草稿留在未提交尝试里：答案、自评与依据一起保存。
  ///
  /// 草稿可以只有自评或依据而没有答案；空字段写回空值，下一次打开时不会
  /// 留下上一次已经清掉的内容。核对依据不属于尝试本身，另行写入。
  Future<void> saveDraft(
    String attemptId, {
    required String answer,
    String? solution,
    bool? isCorrect,
    bool? independent,
    bool delayed = false,
    String? feedback,
    WriteTransaction? transaction,
  }) async {
    final text = answer.trim();
    final stamp = formatDateTime(_clock());
    await writeExecutor(transaction, _db).writeGenerated(
      (db) => db.saveOpenAttemptDraft(
        nullableText(text),
        nullableText(solution),
        isCorrect,
        independent,
        delayed,
        nullableText(feedback),
        stamp,
        attemptId,
      ),
    );
  }

  /// 把一条帮助写成消息；`attempt_id` 指向这次作答，讨论回答留空。
  Future<void> appendHelp(
    String attemptId,
    HelpEntry help, {
    WriteTransaction? transaction,
  }) async {
    final writer = writeExecutor(transaction, _db);
    final row = await writer.selectGenerated(
      (db) => db.attemptById(attemptId).getSingleOrNull(),
    );
    if (row == null) return;
    final stamp = formatDateTime(_clock());
    await writer.writeGenerated(
      (db) => db.insertConversationMessage(
        newUuidV7(),
        row.conversationId,
        MessageRole.assistant.value,
        help.content,
        attemptId,
        null,
        _payloadOf(help).encode(),
        stamp,
      ),
    );
  }

  /// 改写一条帮助上的记忆建议；按消息编号更新，记忆列表整体写回。
  Future<HelpEntry> updateHelp(
    String attemptId,
    int helpIndex,
    HelpEntry Function(HelpEntry help) change, {
    WriteTransaction? transaction,
  }) async {
    final helps = await helpsOf(attemptId, transaction: transaction);
    if (helpIndex < 0 || helpIndex >= helps.length) {
      throw StateError('未找到这条帮助');
    }
    final messageId = helps[helpIndex].messageId;
    if (messageId == null) throw StateError('这条帮助没有对应的消息');
    final updated = change(helps[helpIndex]);
    await writeExecutor(transaction, _db).writeGenerated(
      (db) => db.setMessageStructuredState(
        _payloadOf(updated).encode(),
        messageId,
      ),
    );
    return updated;
  }

  /// 提交一次作答；对错与独立性都可以留空，未提交尝试才补齐字段。
  Future<void> setModelAssessment(
    String attemptId, {
    required String result,
    String? basis,
    WriteTransaction? transaction,
  }) async {
    final stamp = formatDateTime(_clock());
    await writeExecutor(transaction, _db).writeGenerated(
      (db) => db.setAttemptModelAssessment(
        result,
        nullableText(basis),
        stamp,
        attemptId,
      ),
    );
  }

  /// 用户提供的核对依据；提交之后不再改动。
  Future<void> setUserBasis(
    String attemptId,
    String? basis, {
    WriteTransaction? transaction,
  }) async {
    final stamp = formatDateTime(_clock());
    await writeExecutor(transaction, _db).writeGenerated(
      (db) => db.setAttemptUserBasis(nullableText(basis), stamp, attemptId),
    );
  }

  Future<int> submit(
    String attemptId, {
    required String answer,
    String? solution,
    required bool? isCorrect,
    required bool? independent,
    bool delayed = false,
    String? feedback,
    WriteTransaction? transaction,
  }) async {
    final now = formatDateTime(_clock());
    return writeExecutor(transaction, _db).writeGenerated(
      (db) => db.submitOpenAttempt(
        answer.trim(),
        nullableText(solution),
        isCorrect,
        independent,
        delayed,
        nullableText(feedback),
        now,
        attemptId,
      ),
    );
  }

  /// 帮助视图写回消息时的结构化补充；讨论回答不带 `help_kind`。
  static ChatMessagePayload _payloadOf(HelpEntry help) => ChatMessagePayload(
    helpKind: help.kind == 'discuss' ? null : help.kind,
    fromModel: help.fromModel,
    modelFailed: help.failureName != null,
    failureName: help.failureName,
    quotaReason: help.quotaReason,
    notices: help.notices,
    memoryItems: help.memories,
    usedPages: help.usedPages,
  );
}
