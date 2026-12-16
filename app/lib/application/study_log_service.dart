import 'dart:convert';

import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/settings_repository.dart';
import '../data/repository/study_log_repository.dart';
import '../domain/models/study.dart';
import '../domain/models/write_result.dart';
import 'service_runtime.dart';
import 'user_failure.dart';

/// 学习时长三轨统计与专注计时器服务（ADR-0123 第 5 条）。
///
/// 职责边界：
/// - `active`：工作区或材料阅读页前台活跃时节流累加，并在专注计时器处于运行态时自动跳过，避免双算。
/// - `focus`：专注计时状态持久化在 `app_meta['focus_timer_state_json']`，结束时把累计壁钟秒数结算写入 `study_log`。
/// - `manual`：用户手动补录指定起止或时长，生成可撤销回执。
class StudyLogService {
  StudyLogService({
    required this.studyLogs,
    required this.settings,
    required this.transactions,
    required this.runtime,
    this.receipts,
  });

  final StudyLogRepository studyLogs;
  final SettingsRepository settings;
  final WriteTransactions transactions;
  final ServiceRuntime runtime;
  final ActionReceiptRepository? receipts;

  static const Duration activeBeatGapLimit = Duration(minutes: 5);

  Future<FocusTimerState> focusState({WriteTransaction? transaction}) async {
    final raw = await settings.metadata(
      FocusTimerState.metaKey,
      transaction: transaction,
    );
    return FocusTimerState.decode(raw);
  }

  Future<void> _saveFocusState(
    FocusTimerState state, {
    WriteTransaction? transaction,
  }) => settings.setMetadata(
    FocusTimerState.metaKey,
    state.encode(),
    runtime.policy.now,
    transaction: transaction,
  );

  /// 启动或恢复专注计时器；壁钟起点写入 `app_meta`，切后台不丢时长。
  Future<FocusTimerState> startFocus({
    String? goalId,
    String? materialId,
    String? conversationId,
    String? questionId,
    String note = '',
  }) => transactions.run((txn) async {
    final now = runtime.policy.now.toUtc();
    final current = await focusState(transaction: txn);
    if (current.isRunning) return current;
    final next = FocusTimerState(
      status: FocusTimerStatus.running,
      startedAtUtc: now,
      accumulatedMillis: current.isPaused ? current.accumulatedMillis : 0,
      goalId: goalId ?? current.goalId,
      materialId: materialId ?? current.materialId,
      conversationId: conversationId ?? current.conversationId,
      questionId: questionId ?? current.questionId,
      note: note.trim().isNotEmpty ? note.trim() : current.note,
    );
    await _saveFocusState(next, transaction: txn);
    return next;
  });

  Future<FocusTimerState> pauseFocus() => transactions.run((txn) async {
    final now = runtime.policy.now.toUtc();
    final current = await focusState(transaction: txn);
    if (!current.isRunning) return current;
    final elapsed = current.elapsedMillisAt(now);
    final next = FocusTimerState(
      status: FocusTimerStatus.paused,
      accumulatedMillis: elapsed,
      goalId: current.goalId,
      materialId: current.materialId,
      conversationId: current.conversationId,
      questionId: current.questionId,
      note: current.note,
    );
    await _saveFocusState(next, transaction: txn);
    return next;
  });

  /// 结束专注计时：累计至少 1 秒时写入 `study_log(mode='focus')` 并清空状态。
  Future<WriteResult> finishFocus() => transactions.run((txn) async {
    final now = runtime.policy.now.toUtc();
    final current = await focusState(transaction: txn);
    if (!current.isActive) {
      return const WriteResult.skipped('当前没有进行中的专注计时');
    }
    final totalSeconds = (current.elapsedMillisAt(now) / 1000).floor();
    await _saveFocusState(const FocusTimerState(), transaction: txn);
    if (totalSeconds <= 0) {
      return const WriteResult.skipped('本次专注不足 1 秒，未计入学习时长');
    }
    final endedAt = now;
    final startedAt = endedAt.subtract(Duration(seconds: totalSeconds));
    final id = await studyLogs.insert(
      goalId: current.goalId,
      materialId: current.materialId,
      conversationId: current.conversationId,
      questionId: current.questionId,
      mode: StudyLogMode.focus,
      startedAt: startedAt,
      endedAt: endedAt,
      durationSeconds: totalSeconds,
      note: current.note,
      transaction: txn,
    );
    await receipts?.create(
      actionKind: 'add_focus_study_log',
      summary: '记录专注学习 ${(totalSeconds / 60).ceil()} 分钟',
      undoPayloadJson: jsonEncode({
        'op': 'undo_create',
        'table': 'study_log',
        'row_id': id,
      }),
      conversationId: current.conversationId,
      transaction: txn,
    );
    return txn.result();
  });

  /// 取消当前专注计时，不计入学习时长。
  Future<void> discardFocus() => transactions.run(
    (txn) => _saveFocusState(const FocusTimerState(), transaction: txn),
  );

  /// 记录一次前台活跃心跳；若专注计时器正运行则按防双算原则直接跳过。
  Future<String?> recordActiveBeat({
    String? activeLogId,
    required DateTime beatAt,
    required int incrementSeconds,
    String? goalId,
    String? materialId,
    String? conversationId,
    String? questionId,
  }) => transactions.run((txn) async {
    if (incrementSeconds <= 0) return activeLogId;
    final focus = await focusState(transaction: txn);
    if (focus.isRunning) return activeLogId;
    final utcBeat = beatAt.toUtc();
    if (activeLogId != null) {
      final existing = await studyLogs.byId(activeLogId, transaction: txn);
      if (existing != null &&
          existing.mode == StudyLogMode.active &&
          existing.goalId == goalId &&
          existing.materialId == materialId &&
          existing.conversationId == conversationId &&
          existing.questionId == questionId &&
          utcBeat.difference(existing.endedAt) <= activeBeatGapLimit) {
        await studyLogs.extendActive(
          existing.id,
          transaction: txn,
          endedAt: utcBeat,
          durationSeconds: existing.durationSeconds + incrementSeconds,
        );
        return existing.id;
      }
    }
    return studyLogs.insert(
      goalId: goalId,
      materialId: materialId,
      conversationId: conversationId,
      questionId: questionId,
      mode: StudyLogMode.active,
      transaction: txn,
      startedAt: utcBeat.subtract(Duration(seconds: incrementSeconds)),
      endedAt: utcBeat,
      durationSeconds: incrementSeconds,
    );
  });

  /// 手动补录学习时长（至少 1 分钟，至多 12 小时）。
  Future<WriteResult> addManualLog({
    required DateTime startedAt,
    required int durationMinutes,
    String? goalId,
    String? materialId,
    String? conversationId,
    String? questionId,
    String note = '',
  }) {
    if (durationMinutes < 1 || durationMinutes > 720) {
      throw const UserFailure('补录时长需要在 1 到 720 分钟之间');
    }
    final durationSeconds = durationMinutes * 60;
    final startUtc = startedAt.toUtc();
    final endUtc = startUtc.add(Duration(seconds: durationSeconds));
    return transactions.run((txn) async {
      final id = await studyLogs.insert(
        goalId: goalId,
        materialId: materialId,
        conversationId: conversationId,
        questionId: questionId,
        mode: StudyLogMode.manual,
        startedAt: startUtc,
        endedAt: endUtc,
        durationSeconds: durationSeconds,
        note: note,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'add_manual_study_log',
        summary: '补录学习 $durationMinutes 分钟',
        undoPayloadJson: jsonEncode({
          'op': 'undo_create',
          'table': 'study_log',
          'row_id': id,
        }),
        conversationId: conversationId,
        transaction: txn,
      );
      return txn.result();
    });
  }

  /// 计算指定归属日（遵循每日截止小时）的分模式累计秒数。
  Future<
    ({int totalSeconds, int focusSeconds, int activeSeconds, int manualSeconds})
  >
  summaryForDay(DateTime day, {String? goalId}) async {
    final range = runtime.policy.attributionDayRange(day);
    final logs = await studyLogs.inRange(
      from: range.start,
      to: range.endExclusive,
      goalId: goalId,
    );
    var focus = 0;
    var active = 0;
    var manual = 0;
    for (final log in logs) {
      final seconds = runtime.policy.overlapSeconds(
        startedAt: log.startedAt,
        endedAt: log.endedAt,
        durationSeconds: log.durationSeconds,
        rangeStart: range.start,
        rangeEndExclusive: range.endExclusive,
      );
      switch (log.mode) {
        case StudyLogMode.focus:
          focus += seconds;
        case StudyLogMode.active:
          active += seconds;
        case StudyLogMode.manual:
          manual += seconds;
        case StudyLogMode.unknown:
          active += seconds;
      }
    }
    return (
      totalSeconds: focus + active + manual,
      focusSeconds: focus,
      activeSeconds: active,
      manualSeconds: manual,
    );
  }
}
