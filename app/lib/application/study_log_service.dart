import 'dart:convert';

import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/settings_repository.dart';
import '../data/repository/study_log_repository.dart';
import '../domain/models/study.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/uuid_v7.dart';
import 'service_runtime.dart';
import 'user_failure.dart';

/// 学习时长统计与专注计时器服务（ADR-0153）。
///
/// 职责边界：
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

  /// 上一次手动选择的专注时长；`0` 表示正计时。桌面小组件的“开始专注”
  /// 用它复用上次设置，不影响正在进行或暂停中的一轮。
  static const String focusCountdownMetaKey = 'focus_countdown_seconds';

  /// 上一次专注设置的倒计时秒数；没有记录或选择正计时时返回 null。
  Future<int?> focusCountdownSeconds() async {
    final raw = await settings.metadata(focusCountdownMetaKey);
    final seconds = int.tryParse(raw ?? '');
    return seconds == null || seconds <= 0 ? null : seconds;
  }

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

  /// 读取计时状态，并把超过上限或时钟异常的记录落成本机状态。
  Future<FocusTimerState> _readFocus(WriteTransaction txn, DateTime now) async {
    final current = await focusState(transaction: txn);
    if (!current.isActive || current.needsConfirmation) return current;
    if (current.clockWentBackwardsAt(now)) {
      final capped = current.cappedElapsedMillisAt(now);
      final flagged = FocusTimerState(
        status: FocusTimerStatus.paused,
        instanceId: current.instanceId,
        accumulatedMillis: capped,
        needsConfirmation: true,
        suggestedSeconds: (capped / 1000).floor(),
        countdownSeconds: current.countdownSeconds,
        goalId: current.goalId,
        materialId: current.materialId,
        conversationId: current.conversationId,
        questionId: current.questionId,
        note: current.note,
      );
      await _saveFocusState(flagged, transaction: txn);
      return flagged;
    }
    final target =
        current.countdownMillis ?? FocusTimerState.maxDuration.inMilliseconds;
    if (current.isRunning && current.elapsedMillisAt(now) >= target) {
      final paused = FocusTimerState(
        status: FocusTimerStatus.paused,
        instanceId: current.instanceId,
        accumulatedMillis: target,
        countdownSeconds: current.countdownSeconds,
        goalId: current.goalId,
        materialId: current.materialId,
        conversationId: current.conversationId,
        questionId: current.questionId,
        note: current.note,
      );
      await _saveFocusState(paused, transaction: txn);
      return paused;
    }
    return current;
  }

  /// 启动或恢复专注计时器；壁钟起点写入 `app_meta`，切后台不丢时长。
  Future<FocusTimerState> startFocus({
    String? goalId,
    String? materialId,
    String? conversationId,
    String? questionId,
    String note = '',
    int? countdownSeconds,
  }) => transactions.run((txn) async {
    final now = runtime.policy.now.toUtc();
    final current = await _readFocus(txn, now);
    if (current.isRunning || current.needsConfirmation) return current;
    final reachedLimit =
        current.isPaused &&
        current.accumulatedMillis >=
            (current.countdownMillis ??
                FocusTimerState.maxDuration.inMilliseconds);
    final carrying = current.isPaused && !reachedLimit;
    if (!carrying) {
      await settings.setMetadata(
        focusCountdownMetaKey,
        '${countdownSeconds ?? 0}',
        now,
        transaction: txn,
      );
    }
    final next = FocusTimerState(
      status: FocusTimerStatus.running,
      instanceId: carrying ? current.instanceId : newUuidV7(),
      startedAtUtc: now,
      accumulatedMillis: carrying ? current.accumulatedMillis : 0,
      countdownSeconds: carrying ? current.countdownSeconds : countdownSeconds,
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
    final current = await _readFocus(txn, now);
    if (!current.isRunning) return current;
    final elapsed = current.cappedElapsedMillisAt(now);
    final next = FocusTimerState(
      status: FocusTimerStatus.paused,
      instanceId: current.instanceId,
      accumulatedMillis: elapsed,
      countdownSeconds: current.countdownSeconds,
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
  Future<WriteResult> finishFocus({String? instanceId}) =>
      transactions.run((txn) async {
        final now = runtime.policy.now.toUtc();
        final current = await _readFocus(txn, now);
        if (!current.isActive) {
          return const WriteResult.skipped('当前没有进行中的专注计时');
        }
        if (instanceId != null && current.instanceId != instanceId) {
          return const WriteResult.skipped('这次专注计时已经结束或换成了新的一轮，本次没有写入学习时长');
        }
        if (current.needsConfirmation) {
          return const WriteResult.skipped('专注计时的起止时间异常，确认时长后再计入学习时长');
        }
        return _settle(txn, current, now, current.cappedElapsedMillisAt(now));
      });

  /// 确认待核对的专注记录：按用户选定或建议的时长结算，最长 120 分钟。
  Future<WriteResult> confirmFocus({
    required int seconds,
    String? instanceId,
  }) => transactions.run((txn) async {
    final now = runtime.policy.now.toUtc();
    final current = await _readFocus(txn, now);
    if (!current.isActive || !current.needsConfirmation) {
      return const WriteResult.skipped('没有等待确认的专注记录');
    }
    if (instanceId != null && current.instanceId != instanceId) {
      return const WriteResult.skipped('这次专注记录已经换成了新的一轮，没有写入学习时长');
    }
    if (seconds < 1 || seconds > FocusTimerState.maxSeconds) {
      return const WriteResult.skipped('确认的专注时长要在 1 秒到 120 分钟之间');
    }
    return _settle(txn, current, now, seconds * 1000);
  });

  Future<WriteResult> _settle(
    WriteTransaction txn,
    FocusTimerState current,
    DateTime now,
    int elapsedMillis,
  ) async {
    final totalSeconds = (elapsedMillis / 1000).floor();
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
  }

  /// 取消当前专注计时，不计入学习时长。
  Future<void> discardFocus() => transactions.run(
    (txn) => _saveFocusState(const FocusTimerState(), transaction: txn),
  );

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
  Future<({int totalSeconds, int focusSeconds, int manualSeconds})>
  summaryForDay(DateTime day, {String? goalId}) async {
    final range = runtime.policy.attributionDayRange(day);
    final logs = await studyLogs.inRange(
      from: range.start,
      to: range.endExclusive,
      goalId: goalId,
    );
    var focus = 0;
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
        case StudyLogMode.manual:
          manual += seconds;
        case StudyLogMode.unknown:
          manual += seconds;
      }
    }
    return (
      totalSeconds: focus + manual,
      focusSeconds: focus,
      manualSeconds: manual,
    );
  }
}
