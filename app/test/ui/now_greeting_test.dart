import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/continue_service.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/features/now_greeting.dart';

/// 今天页的纯文本口径：问候的优先顺序、相对时间、截止说法与快到期窗口。
void main() {
  final evening = DateTime(2026, 12, 17, 20);

  ContinueEntry conversationEntry({
    String title = '',
    String? lastUserMessage,
    int questionCount = 0,
  }) => ContinueEntry.conversation(
    ConversationRecord(
      id: 'conversation-1',
      title: title,
      lastUserMessage: lastUserMessage,
      questionCount: questionCount,
    ),
  );

  ContinueEntry draftEntry({
    String questionId = 'q-1',
    String title = '求极限',
    DateTime? updatedAt,
  }) => DraftContinueEntry(
    attemptId: 'attempt-1',
    questionId: questionId,
    title: title,
    updatedAt: updatedAt ?? evening.subtract(const Duration(hours: 2)),
  );

  PlanItem item(String id, {DateTime? dueAt, int priority = 0}) =>
      PlanItem(id: id, title: '事项 $id', dueAt: dueAt, priority: priority);

  NowHome home({
    List<ContinueEntry> entries = const [],
    NowActivity activity = const NowActivity(),
    bool libraryEmpty = false,
  }) => NowHome(
    continueEntries: entries,
    activity: activity,
    libraryEmpty: libraryEmpty,
  );

  test('日期戳写月日与星期', () {
    expect(nowDateStamp(evening), '12月17日 周四');
  });

  group('时段边界', () {
    for (final (hour, greeting) in const [
      (4, '这么晚还在学。'),
      (5, '早上好。'),
      (10, '早上好。'),
      (11, '中午好。'),
      (12, '中午好。'),
      (13, '下午好。'),
      (17, '下午好。'),
      (18, '晚上好。'),
      (22, '晚上好。'),
      (23, '这么晚还在学。'),
    ]) {
      test('$hour 点', () {
        expect(nowGreeting(null, DateTime(2026, 12, 12, hour)), greeting);
      });
    }
  });

  test('空库直接说从一道题或一份讲义开始', () {
    expect(
      nowGreeting(home(libraryEmpty: true), evening),
      '晚上好。从一道题或一份讲义开始，之后的复习和统计都会出现在这里。',
    );
  });

  test('只有到期题时不重复到期数，只保留时段问候', () {
    final due = List.generate(7, (index) => Question(id: 'q-$index'));
    expect(
      nowGreeting(home(activity: NowActivity(dueQuestions: due)), evening),
      '晚上好。',
    );
  });

  test('未提交的草稿优先说，并写出它在当前这一轮的第几题', () {
    final home_ = home(
      entries: [draftEntry(questionId: 'q-3')],
      activity: NowActivity(
        dueQuestions: [
          Question(id: 'q-1'),
          Question(id: 'q-3'),
        ],
        upcomingItems: [item('i-1', dueAt: DateTime(2026, 12, 17, 23))],
      ),
    );
    expect(
      nowGreeting(
        home_,
        evening,
        focusing: true,
        focusElapsed: const Duration(seconds: 12),
        roundQuestionIds: const ['q-1', 'q-3'],
      ),
      '晚上好。这一轮的第 2 题还有一份草稿没交。',
    );
  });

  test('草稿不在当前这一轮时只写还有一份草稿', () {
    expect(
      nowGreeting(
        home(entries: [draftEntry(questionId: 'q-9')]),
        evening,
        roundQuestionIds: const ['q-1', 'q-2'],
      ),
      '晚上好。还有一份草稿还没交。',
    );
  });

  test('没有草稿时专注计时排在快到期事项之前', () {
    final home_ = home(
      activity: NowActivity(
        upcomingItems: [item('i-1', dueAt: DateTime(2026, 12, 17, 23))],
      ),
    );
    expect(
      nowGreeting(
        home_,
        evening,
        focusing: true,
        focusElapsed: const Duration(minutes: 5, seconds: 7),
      ),
      '晚上好。专注计时中，已经过去 05:07。',
    );
  });

  test('专注待确认时看得到提醒', () {
    expect(
      nowGreeting(home(), evening, focusPending: true),
      '晚上好。专注计时还在等确认，打开计时面板确认时长。',
    );
  });

  test('一件快到期的事项写标题', () {
    expect(
      nowGreeting(
        home(
          activity: NowActivity(
            upcomingItems: [item('i-1', dueAt: DateTime(2026, 12, 17, 23))],
          ),
        ),
        evening,
      ),
      '晚上好。还有一件事快到期：「事项 i-1」。',
    );
  });

  test('多件快到期的事项写件数并指出最急的一件', () {
    expect(
      nowGreeting(
        home(
          activity: NowActivity(
            upcomingItems: [
              item('i-1', dueAt: DateTime(2026, 12, 16, 9)),
              item('i-2', dueAt: DateTime(2026, 12, 18, 9)),
            ],
          ),
        ),
        evening,
      ),
      '晚上好。还有 2 件事快到期，最急的是「事项 i-1」。',
    );
  });

  test('快到期事项标题超过 14 个字截断加省略号', () {
    expect(
      nowGreeting(
        home(
          activity: NowActivity(
            upcomingItems: [
              const PlanItem(id: 'i-1', title: '一二三四五六七八九十一二三四五六'),
            ],
          ),
        ),
        evening,
      ),
      '晚上好。还有一件事快到期：「一二三四五六七八九十一二三四…」。',
    );
  });

  test('只有讨论或材料时不抢话，只保留时段问候', () {
    expect(
      nowGreeting(home(entries: [conversationEntry(title: '条件概率')]), evening),
      '晚上好。',
    );
  });

  test('首读失败时说明下面可以重试', () {
    expect(
      nowGreeting(home(libraryEmpty: true), evening, failed: true),
      '晚上好。今天页没读出来，下面可以重试；输入框照常能用。',
    );
  });

  group('继续入口标题', () {
    test('讨论用标题，没有标题时取最近一次提问的第一行', () {
      expect(nowEntryTitle(conversationEntry(title: '条件概率')), '条件概率');
      expect(
        nowEntryTitle(conversationEntry(lastUserMessage: '条件概率怎么算\n第二行')),
        '条件概率怎么算',
      );
    });

    test('草稿用题干摘要，材料用书名', () {
      expect(
        nowEntryTitle(draftEntry(title: '求 ∫₀¹ x·eˣ dx')),
        '求 ∫₀¹ x·eˣ dx',
      );
      expect(
        nowEntryTitle(
          MaterialContinueEntry(
            materialId: 'm-1',
            title: '高等数学讲义',
            pageNo: 41,
            totalPages: 120,
            lastReadAt: evening,
          ),
        ),
        '高等数学讲义',
      );
    });
  });

  group('相对时间', () {
    test('刚刚、分钟前、小时前、昨天与月日', () {
      expect(
        nowRelativeTime(evening.subtract(const Duration(seconds: 30)), evening),
        '刚刚',
      );
      expect(
        nowRelativeTime(evening.subtract(const Duration(minutes: 10)), evening),
        '10 分钟前',
      );
      expect(
        nowRelativeTime(evening.subtract(const Duration(hours: 2)), evening),
        '2 小时前',
      );
      expect(nowRelativeTime(DateTime(2026, 12, 16, 22), evening), '昨天');
      expect(nowRelativeTime(DateTime(2026, 12, 10, 9), evening), '12月10日');
      expect(
        nowRelativeTime(DateTime(2025, 12, 10, 9), evening),
        '2025年12月10日',
      );
    });
  });

  group('截止说法', () {
    test('已过期 N 天、今天、明天与日期', () {
      expect(nowDueLabel(DateTime(2026, 12, 15, 9), evening), '已过期 2 天');
      expect(nowDueLabel(DateTime(2026, 12, 17, 8), evening), '今天');
      expect(nowDueLabel(DateTime(2026, 12, 18, 9), evening), '明天');
      expect(nowDueLabel(DateTime(2026, 12, 19, 9), evening), '12月19日');
      expect(nowDueLabel(DateTime(2027, 1, 2, 9), evening), '2027年1月2日');
    });

    test('按本地自然日判断是否逾期', () {
      expect(nowDueOverdue(DateTime(2026, 12, 16, 23), evening), isTrue);
      expect(nowDueOverdue(DateTime(2026, 12, 17, 0, 1), evening), isFalse);
      expect(nowDueOverdue(DateTime(2026, 12, 18, 9), evening), isFalse);
    });
  });

  group('快到期的事项', () {
    test('收今天起三天内与已过期，排除以后、不设截止、已完成与暂缓', () {
      final now = DateTime(2026, 12, 17, 10);
      final items = [
        item('overdue', dueAt: DateTime(2026, 12, 16, 9)),
        item('today', dueAt: DateTime(2026, 12, 17, 23)),
        item('tomorrow', dueAt: DateTime(2026, 12, 18, 9)),
        item('later', dueAt: DateTime(2026, 12, 20, 23, 59)),
        item('too-far', dueAt: DateTime(2026, 12, 21)),
        item('no-due'),
        PlanItem(
          id: 'done',
          title: '已完成',
          dueAt: DateTime(2026, 12, 17, 9),
          status: PlanItemStatus.done,
        ),
        PlanItem(
          id: 'deferred',
          title: '已暂缓',
          dueAt: DateTime(2026, 12, 17, 9),
          status: PlanItemStatus.deferred,
        ),
      ];
      expect(upcomingPlanItems(items, now).map((entry) => entry.id), [
        'overdue',
        'today',
        'tomorrow',
        'later',
      ]);
    });

    test('同一截止时间时优先顺序高的在前', () {
      final now = DateTime(2026, 12, 17, 10);
      final due = DateTime(2026, 12, 18, 9);
      final items = [
        item('low', dueAt: due, priority: 0),
        item('high', dueAt: due, priority: 2),
      ];
      expect(upcomingPlanItems(items, now).map((entry) => entry.id), [
        'high',
        'low',
      ]);
    });
  });
}
