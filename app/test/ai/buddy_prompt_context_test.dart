import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/time_format.dart';

/// 提示词里随上下文变化的段落：标签截止日期、较早记录、题目的标签与参考解法、
/// 本次作答与批改反馈、记忆有效期，以及同题提交的求助记录。
void main() {
  BuddyPrompt promptFor(BuddyContext context) => buildBuddyPrompt(context);

  test('当前标签与其他可用标签各自带上截止日期', () {
    final prompt = promptFor(
      BuddyContext(
        now: DateTime(2026, 11, 6, 9),
        goal: const Tag(id: 'tag-1', title: '概率论期中', targetDate: '2026-11-20'),
        goals: const [
          Tag(id: 'tag-2', title: '线性代数', targetDate: '2026-12-01'),
          Tag(id: 'tag-3', title: '日常练习'),
          Tag(id: 'tag-3', title: '日常练习'),
        ],
      ),
    );
    expect(prompt.instructions, contains('本次标签：概率论期中，标签截止日期 2026-11-20'));
    expect(prompt.instructions, contains('- 线性代数，标签截止日期 2026-12-01'));
    expect(prompt.instructions, contains('- 日常练习\n'));
    expect(
      '- 日常练习\n'.allMatches(prompt.instructions).length,
      1,
      reason: '同一个标签重复出现时只写一次',
    );
    expect(prompt.instructions, contains('其他同时可用的标签：'));
    expect(
      '概率论期中'.allMatches(prompt.instructions).length,
      1,
      reason: '当前标签不进“其他同时可用”这一组',
    );
  });

  test('较早的相关记录按讨论去重，没有标题时写一次讨论', () {
    final prompt = promptFor(
      BuddyContext(
        now: DateTime(2026, 11, 6, 9),
        relatedRecords: const [
          RelatedRecord(
            conversationId: 'c-1',
            content: '求极限那道题',
            title: '极限与连续',
            snippetText: '上次讲到等价无穷小',
          ),
          RelatedRecord(
            conversationId: 'c-1',
            content: '求极限那道题',
            title: '极限与连续',
            snippetText: '上次讲到等价无穷小',
          ),
          RelatedRecord(
            conversationId: 'c-2',
            content: '矩阵秩的讨论',
            snippetText: '秩等于非零子式的最高阶数',
          ),
        ],
      ),
    );
    expect(prompt.turn, contains('较早的相关记录（只读）：'));
    expect(prompt.turn, contains('- 极限与连续：上次讲到等价无穷小'));
    expect(prompt.turn, contains('- 一次讨论：秩等于非零子式的最高阶数'));
    expect(
      '- 极限与连续：上次讲到等价无穷小'.allMatches(prompt.turn).length,
      1,
      reason: '同一条讨论命中多次时只列一次',
    );
  });

  test('题目带标签与参考解法时一并写进提示词', () {
    final prompt = promptFor(
      BuddyContext(
        now: DateTime(2026, 11, 6, 9),
        question: Question(
          id: 'q-1',
          stem: '求 lim(x->0) sin(x)/x',
          mastery: QuestionMastery.vague,
          referenceSolution: '  用等价无穷小，sin(x) 与 x 等价  ',
          tags: const [
            Tag(id: 'tag-1', title: '极限'),
            Tag(id: 'tag-2', title: '期中复习'),
          ],
        ),
      ),
    );
    expect(prompt.turn, contains('当前题目（question_id=q-1，掌握度：模糊）'));
    expect(
      prompt.turn,
      contains('题目已关联标签：期中复习、极限'),
      reason: '标签按名称排序，不按关联建立时间',
    );
    expect(prompt.turn, contains('：用等价无穷小，sin(x) 与 x 等价'));
    expect(prompt.turn, isNot(contains('  用等价无穷小')));
  });

  test('本次作答合并旧思路，分开标明用户判定和搭子反馈', () {
    final prompt = promptFor(
      BuddyContext(
        now: DateTime(2026, 11, 6, 9),
        question: const Question(id: 'q-1', stem: '求极限'),
        attempt: Attempt(
          id: 'attempt-1',
          questionId: 'q-1',
          answerText: '  x = 1  ',
          approach: '  先通分再求极限  ',
          feedback: '  第一步符号写反  ',
          isCorrect: false,
          submittedAt: DateTime(2026, 11, 5, 20, 30),
        ),
      ),
    );
    expect(prompt.turn, contains('本次作答（attempt_id=attempt-1，已提交）'));
    expect(prompt.turn, contains('，用户作答内容：x = 1\n先通分再求极限'));
    expect(prompt.turn, isNot(contains('作答图')));
    expect(prompt.turn, contains('，用户判定：有误'));
    expect(prompt.turn, contains('，当时的搭子批改反馈：第一步符号写反'));
  });

  test('已删除或属于其他题目的作答不能进入本题提示词和批改工具', () {
    final now = DateTime(2026, 11, 6);
    for (final attempt in [
      const Attempt(id: 'other', questionId: 'q2', answerText: '邻题作答'),
      Attempt(id: 'old', questionId: 'q', answerText: '原作答', deletedAt: now),
    ]) {
      final context = BuddyContext(
        now: now,
        mode: BuddyMode.grade,
        question: const Question(id: 'q', stem: '求极限'),
        attempt: attempt,
      );
      expect(context.attempt, isNull);
      expect(promptFor(context).turn, isNot(contains(attempt.answerText)));
    }
  });

  test('旧思路单独存在或已并入作答时都只读一次', () {
    const attempt = Attempt(id: 'a', questionId: 'q', approach: '  先通分  ');
    expect(attempt.fullAnswerText, '先通分');
    expect(attempt.copyWith(answerText: '先通分').fullAnswerText, '先通分');
    const merged = 'x = 1\n先通分';
    expect(attempt.copyWith(answerText: merged).fullAnswerText, merged);
  });

  test('图文作答按实际发送顺序注明题图与作答图，同一张图可以兼有两种用途', () {
    final prompt = buildBuddyPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        mode: BuddyMode.grade,
        question: const Question(id: 'q', imageHashes: ['shared', 'stem']),
        attempt: const Attempt(
          id: 'a',
          questionId: 'q',
          imageHashes: ['shared', 'work'],
          answerText: '第二问选 B',
        ),
      ),
      attachedImageHashes: const ['shared', 'stem', 'work'],
    );
    expect(prompt.turn, contains('第 1、2 张图片是题图'));
    expect(prompt.turn, contains('第 1、3 张图片是作答图'));
    expect(prompt.turn, contains('作答内容：第二问选 B'));
    expect(prompt.turn, isNot(contains('shared')));
    expect(prompt.turn, isNot(contains('草稿')));
    expect(prompt.instructions, contains('无法查看图片'));
    expect(prompt.instructions, contains('uncertain'));
  });

  test('只有明确的四档掌握度进入题目信息，其他状态不当成用户评价', () {
    for (final level in QuestionMastery.values) {
      final prompt = promptFor(
        BuddyContext(
          now: DateTime(2026, 11, 6),
          question: Question(id: 'q', stem: '题干', mastery: level),
        ),
      );
      if (QuestionMastery.rated.contains(level)) {
        expect(prompt.turn, contains('，掌握度：${level.label}'));
      } else {
        expect(prompt.turn, contains('当前题目（question_id=q）：题干'));
        expect(prompt.turn, isNot(contains('，掌握度：')));
      }
    }
  });

  test('有期限的记忆写明具体时刻，未设置期限时不添加截止日期', () {
    final prompt = promptFor(
      BuddyContext(
        now: DateTime(2026, 11, 6, 9),
        memories: [
          Memory(
            id: 'memory-1',
            content: '目前只练选择题',
            validUntil: DateTime(2026, 11, 20),
          ),
          const Memory(id: 'memory-2', content: '习惯先看例子', isPinned: true),
        ],
      ),
    );
    final until = formatDateTime(DateTime(2026, 11, 20));
    expect(prompt.turn, contains('- [m1]（普通）目前只练选择题（有效至 $until）'));
    expect(prompt.turn, endsWith('- [m2]（常驻）习惯先看例子'));
  });

  test('同题作答分别列出结果和应用内求助，不推断独立性', () {
    final prompt = promptFor(
      BuddyContext(
        now: DateTime(2026, 11, 6, 9),
        recentAttempts: [
          AttemptWithQuestion(
            attempt: Attempt(
              id: 'attempt-1',
              questionId: 'q-1',
              isCorrect: true,
              usedHint: true,
              feedback: '  符号  ',
              submittedAt: DateTime(2026, 11, 5, 8),
            ),
            question: const Question(id: 'q-1', stem: '求极限'),
            helpKinds: const [
              MessageHelpKind.hint,
              MessageHelpKind.hint,
              MessageHelpKind.explain,
            ],
          ),
          AttemptWithQuestion(
            attempt: Attempt(
              id: 'attempt-2',
              questionId: 'q-2',
              usedHint: true,
              submittedAt: DateTime(2026, 11, 5, 9),
            ),
            question: const Question(id: 'q-2', stem: '求逆矩阵'),
          ),
          AttemptWithQuestion(
            attempt: Attempt(
              id: 'attempt-3',
              questionId: 'q-3',
              isCorrect: true,
              submittedAt: DateTime(2026, 11, 5, 10),
            ),
            question: const Question(id: 'q-3', stem: '判断收敛'),
          ),
        ],
      ),
    );
    expect(prompt.turn, contains('同题近期提交记录（只读）：'));
    expect(prompt.turn, contains('答对；应用内求助记录：提示 2 次、分步讲解 1 次'));
    expect(prompt.turn, contains('，当时的搭子批改反馈：符号'));
    expect(prompt.turn, contains('；应用内有提示或讲解记录（类型未记录）'));
    expect(prompt.turn, contains('判断收敛，用户判定：答对；应用内无提示或讲解记录'));
    expect(prompt.turn, isNot(contains('独立做对')));
    expect(prompt.turn, isNot(contains('提示下做对')));
  });

  test('同一讨论里用户的原话和搭子的纠正各保留说话人、时间和出处', () {
    final first = RelatedRecord(
      conversationId: 'c',
      messageId: 'u',
      messageRole: MessageRole.user,
      content: '我当时认为两边总能同除。',
      createdAt: DateTime.utc(2026, 12, 1, 9),
    );
    final later = RelatedRecord(
      conversationId: 'c',
      messageId: 'a',
      messageRole: MessageRole.assistant,
      content: '要先排除除数为零的情形。',
      createdAt: DateTime.utc(2026, 12, 3, 11),
    );
    final prompt = promptFor(
      BuddyContext(
        now: DateTime.utc(2026, 12, 20),
        relatedRecords: [first, later, first],
      ),
    );
    expect(
      prompt.turn,
      contains('用户，2026-12-01T09:00:00.000Z，message/u）：${first.content}'),
    );
    expect(
      prompt.turn,
      contains('搭子，2026-12-03T11:00:00.000Z，message/a）：${later.content}'),
    );
    expect(first.content.allMatches(prompt.turn), hasLength(1));
  });

  test('仅可见的同题已提交记录出现在往次作答段落', () {
    final now = DateTime.utc(2026, 12, 20);
    const question = Question(id: 'q', stem: '求极限');
    final prompt = promptFor(
      BuddyContext(
        now: now,
        question: question,
        recentAttempts: [
          AttemptWithQuestion(
            attempt: Attempt(
              id: 'a',
              questionId: 'q',
              submittedAt: now,
              feedback: '本题记录',
            ),
            question: question,
          ),
          const AttemptWithQuestion(
            attempt: Attempt(id: 'draft', questionId: 'q', feedback: '草稿记录'),
            question: question,
          ),
          AttemptWithQuestion(
            attempt: Attempt(
              id: 'deleted',
              questionId: 'q',
              submittedAt: now,
              deletedAt: now,
              feedback: '删除记录',
            ),
            question: question,
          ),
          AttemptWithQuestion(
            attempt: Attempt(
              id: 'other',
              questionId: 'q2',
              submittedAt: now,
              feedback: '其他题记录',
            ),
            question: const Question(id: 'q2', stem: '邻题'),
          ),
        ],
      ),
    );
    expect(prompt.turn, contains('本题记录'));
    for (final hidden in ['草稿记录', '删除记录', '其他题记录']) {
      expect(prompt.turn, isNot(contains(hidden)));
    }
  });
}
