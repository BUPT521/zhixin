/// 近期目标、知识点标签、待办事项、学习时长记录与专注计时状态（01 第 4 章）。
library;

import 'dart:convert';

import '../rules/coded_enum.dart';
import '../rules/time_format.dart';

enum LearningGoalStatus implements CodedEnum {
  active('active', '进行中'),
  paused('paused', '已暂停'),
  done('done', '已结束'),
  unknown('', '状态未知');

  const LearningGoalStatus(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static LearningGoalStatus fromValue(String? value) =>
      codedValueOr(LearningGoalStatus.values, value, unknown: unknown);
}

/// 近期目标（01 `learning_goal`）。
class LearningGoal {
  const LearningGoal({
    required this.id,
    required this.title,
    this.description = '',
    this.status = LearningGoalStatus.active,
    this.targetDate,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String title;
  final String description;
  final LearningGoalStatus status;
  final String? targetDate;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  bool get active => deletedAt == null && status == LearningGoalStatus.active;
  bool get deleted => deletedAt != null;
}

/// 知识点标签（01 `knowledge_tag`），采用确定性 UUIDv5 主键防重名碎片。
class KnowledgeTag {
  const KnowledgeTag({
    required this.id,
    this.goalId,
    required this.name,
    required this.normalizedName,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String? goalId;
  final String name;
  final String normalizedName;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  bool get deleted => deletedAt != null;
}

/// 题目与知识点多对多关联（01 `question_tag`）。
class QuestionTag {
  const QuestionTag({
    required this.id,
    required this.questionId,
    required this.tagId,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String questionId;
  final String tagId;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;
}

enum PlanItemStatus implements CodedEnum {
  todo('todo', '待办'),
  doing('doing', '进行中'),
  done('done', '已完成'),
  deferred('deferred', '已暂缓'),
  unknown('', '状态未知');

  const PlanItemStatus(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  bool get open => this == todo || this == doing;

  static PlanItemStatus fromValue(String? value) =>
      codedValueOr(PlanItemStatus.values, value, unknown: unknown);
}

/// 轻量待办与复习行动事项（01 `plan_item`）。
class PlanItem {
  const PlanItem({
    required this.id,
    this.goalId,
    this.conversationId,
    this.questionId,
    this.materialId,
    this.pageNo,
    required this.title,
    this.note = '',
    this.status = PlanItemStatus.todo,
    this.priority = 0,
    this.estimatedMinutes,
    this.dueAt,
    this.completedAt,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String? goalId;
  final String? conversationId;
  final String? questionId;
  final String? materialId;
  final int? pageNo;
  final String title;
  final String note;
  final PlanItemStatus status;
  final int priority;
  final int? estimatedMinutes;
  final DateTime? dueAt;
  final DateTime? completedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  bool get open => deletedAt == null && status.open;
  bool get done => status == PlanItemStatus.done;
  bool get deleted => deletedAt != null;
}

/// 学习时长记录轨迹（01 `study_log.mode`）。
enum StudyLogMode implements CodedEnum {
  active('active', '学习活跃'),
  focus('focus', '专注计时'),
  manual('manual', '手动补录'),
  unknown('', '未知');

  const StudyLogMode(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static StudyLogMode fromValue(String? value) =>
      codedValueOr(StudyLogMode.values, value, unknown: unknown);
}

/// 真实学习投入时长记录（01 `study_log`）。
class StudyLog {
  const StudyLog({
    required this.id,
    this.goalId,
    this.materialId,
    this.conversationId,
    this.questionId,
    required this.mode,
    required this.startedAt,
    required this.endedAt,
    required this.durationSeconds,
    this.note = '',
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String? goalId;
  final String? materialId;
  final String? conversationId;
  final String? questionId;
  final StudyLogMode mode;
  final DateTime startedAt;
  final DateTime endedAt;
  final int durationSeconds;
  final String note;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;
}

enum FocusTimerStatus { idle, running, paused }

/// 持久化于 `app_meta['focus_timer_state_json']` 的专注计时器壁钟状态（01 §3.2）。
class FocusTimerState {
  const FocusTimerState({
    this.status = FocusTimerStatus.idle,
    this.startedAtUtc,
    this.accumulatedMillis = 0,
    this.goalId,
    this.materialId,
    this.conversationId,
    this.questionId,
    this.note = '',
  });

  static const String metaKey = 'focus_timer_state_json';

  final FocusTimerStatus status;
  final DateTime? startedAtUtc;
  final int accumulatedMillis;
  final String? goalId;
  final String? materialId;
  final String? conversationId;
  final String? questionId;
  final String note;

  bool get isRunning => status == FocusTimerStatus.running;
  bool get isPaused => status == FocusTimerStatus.paused;
  bool get isActive => status != FocusTimerStatus.idle;

  int elapsedMillisAt(DateTime now) {
    var total = accumulatedMillis;
    if (status == FocusTimerStatus.running && startedAtUtc != null) {
      final delta = now.toUtc().difference(startedAtUtc!).inMilliseconds;
      if (delta > 0) total += delta;
    }
    return total < 0 ? 0 : total;
  }

  Map<String, Object?> toJson() => {
    'status': status.name,
    if (startedAtUtc != null) 'started_at_utc': formatDateTime(startedAtUtc!),
    'accumulated_millis': accumulatedMillis,
    if (goalId != null) 'goal_id': goalId,
    if (materialId != null) 'material_id': materialId,
    if (conversationId != null) 'conversation_id': conversationId,
    if (questionId != null) 'question_id': questionId,
    if (note.isNotEmpty) 'note': note,
  };

  String encode() => jsonEncode(toJson());

  static FocusTimerState decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const FocusTimerState();
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return const FocusTimerState();
      final status = switch (map['status']) {
        'running' => FocusTimerStatus.running,
        'paused' => FocusTimerStatus.paused,
        _ => FocusTimerStatus.idle,
      };
      return FocusTimerState(
        status: status,
        startedAtUtc: map['started_at_utc'] is String
            ? optionalDateTime(map['started_at_utc'] as String)
            : null,
        accumulatedMillis: (map['accumulated_millis'] as num?)?.toInt() ?? 0,
        goalId: map['goal_id'] as String?,
        materialId: map['material_id'] as String?,
        conversationId: map['conversation_id'] as String?,
        questionId: map['question_id'] as String?,
        note: map['note'] as String? ?? '',
      );
    } catch (_) {
      return const FocusTimerState();
    }
  }
}
