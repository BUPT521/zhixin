import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/buddy_fallback.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';

BuddyContext _context({
  String? question,
  Attempt? attempt,
  List<PlanItem> openItems = const [],
  List<AttemptWithQuestion> recentAttempts = const [],
  List<Memory> memories = const [],
}) {
  return BuddyContext(
    now: DateTime(2026, 11, 10, 20),
    question: question == null ? null : Question(id: 'conv-1', stem: question),
    attempt: attempt,
    openItems: openItems,
    recentAttempts: recentAttempts,
    memories: memories,
  );
}

void main() {
  test('问的是具体问题时不给下一步，不把话题转到已有的学习事项', () {
    final step = localNextStep(
      _context(
        openItems: [const PlanItem(id: 'item-1', title: '第三章作业')],
      ),
      text: '为什么这里需要独立性？',
    );

    expect(step, isEmpty);
  });

  test('明确问安排时优先建议待办，带上说明与预计时间', () {
    final step = localNextStep(
      _context(
        openItems: [
          const PlanItem(
            id: 'item-1',
            title: '第三章作业',
            note: '先做前两题',
            estMinutes: 30,
          ),
        ],
      ),
      text: '接下来复习什么？',
    );

    expect(step.single.title, '第三章作业');
    expect(step.single.action, '先做前两题');
    expect(step.single.minutes, 30);
  });

  test('没有待办时建议重做最近一道没做对的题', () {
    final step = localNextStep(
      _context(
        recentAttempts: [
          AttemptWithQuestion(
            attempt: Attempt(
              id: 'attempt-2',
              conversationId: 'conv-9',
              isCorrect: false,
              helps: [
                HelpEntry(
                  kind: 'hint',
                  content: '先写条件',
                  at: DateTime(2026, 11, 8),
                ),
              ],
              submittedAt: DateTime(2026, 11, 9),
            ),
            question: const Question(id: 'conv-9', stem: '第 8 题求条件概率'),
          ),
        ],
      ),
      text: '接下来做什么？',
    );

    expect(step.single.title, '重做：第 8 题求条件概率');
    expect(step.single.action, '独立重做一遍，写下关键步骤');
  });

  test('没有当次文字问题时，按待办给建议', () {
    final step = localNextStep(
      _context(
        openItems: [const PlanItem(id: 'item-5', title: '第三章作业')],
      ),
    );

    expect(step.single.title, '第三章作业');
  });

  test('只贴图片时不推荐无关的待办', () {
    final step = localNextStep(
      _context(
        openItems: [const PlanItem(id: 'item-1', title: '第三章作业')],
      ),
      hasImages: true,
    );

    expect(step, isEmpty);
  });
}
