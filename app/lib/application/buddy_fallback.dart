import '../domain/models/buddy_protocol.dart';

/// 本地可给的一步：用户当次问的是具体问题时不另给建议，避免把话题转到
/// 已有的待办上；明确在问安排，或者没有当次问题时，才看待办。
///
/// 模型失败时不再写一条本地规则回答，说明与重试入口由界面给出；这里只留下
/// 不读模型也能给出的下一步建议，用户接受之后照常形成学习事项。
List<NextStepDraft> localNextStep(
  BuddyContext context, {
  String text = '',
  bool hasImages = false,
}) {
  final asked = _askedText(context, text);
  if (asked.isEmpty ? hasImages : !_asksForPlan(asked)) {
    return const [];
  }
  return _planStep(context);
}

/// 优先建议待办，其次是最近一道没做对的题。
List<NextStepDraft> _planStep(BuddyContext context) {
  if (context.openItems.isNotEmpty) {
    final item = context.openItems.first;
    return [
      NextStepDraft(
        title: item.title,
        action: item.note,
        minutes: item.estMinutes,
      ),
    ];
  }
  for (final entry in context.recentAttempts) {
    if (entry.attempt.isCorrect == false) {
      return [
        NextStepDraft(
          title: '重做：${entry.question.displayStem}',
          action: entry.attempt.hintUsed ? '独立重做一遍，写下关键步骤' : '再次作答，并说明这次与上次的不同',
          endCondition: '独立写出完整过程',
          minutes: 20,
        ),
      ];
    }
  }
  return const [];
}

const List<String> _planningMarkers = [
  '下一步',
  '接下来',
  '做什么',
  '怎么安排',
  '计划',
  '复习',
  '先学',
  '学什么',
  '从哪开始',
  '安排',
];

/// 这次问的是不是安排：只看有没有安排类说法，不再按题目类型分档。
bool _asksForPlan(String text) {
  final lower = text.toLowerCase();
  return _planningMarkers.any(lower.contains);
}

/// 这次的问题：讨论里用用户刚写下的话，学习中用题目原文。
String _askedText(BuddyContext context, String text) {
  final typed = text.trim();
  if (typed.isNotEmpty) return typed;
  return context.question?.stem.trim() ?? '';
}
