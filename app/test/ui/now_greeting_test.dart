import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/continue_service.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/now_greeting.dart';

/// 首页问候的纯函数：时段边界与六种第二句各一条，不起 widget 测试。
void main() {
  final evening = DateTime(2026, 12, 12, 20);

  ContinueEntry conversationEntry({
    String title = '',
    String? lastUserMessage,
  }) => ContinueEntry.conversation(
    ConversationRecord(
      id: 'conversation-1',
      title: title,
      lastUserMessage: lastUserMessage,
    ),
  );

  NowHome home({List<ContinueEntry> entries = const [], PlanItem? pending}) =>
      NowHome(
        continueEntries: entries,
        activity: NowActivity(pending: pending),
      );

  const pendingItem = PlanItem(id: 'item-1', title: '整理错题');

  test('日期戳写月日与星期', () {
    expect(nowDateStamp(evening), '12月12日 周六');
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

  test('空库直接给一件现在就能做的事', () {
    expect(nowGreeting(home(), evening), '晚上好。拍一道题、导入一份材料，或者直接问我。');
  });

  test('只有待办时第二句只写待办', () {
    expect(
      nowGreeting(home(pending: pendingItem), evening),
      '晚上好。今天还有一件事等你开始。',
    );
  });

  test('有待办也有继续入口时两句并成一句', () {
    final home_ = home(
      pending: pendingItem,
      entries: [conversationEntry(title: '概率论讲义')],
    );
    expect(nowGreeting(home_, evening), '晚上好。今天还有一件事等你开始，做完再接着看《概率论讲义》吧。');
  });

  test('有待复习题目时优先提示今日待复习', () {
    final home_ = NowHome(
      continueEntries: [
        const ContinueEntry.reviewQuestion(Question(id: 'q-1', stem: '条件概率')),
      ],
      activity: const NowActivity(
        dueQuestions: [
          Question(id: 'q-1'),
          Question(id: 'q-2'),
        ],
        pending: pendingItem,
      ),
    );
    expect(nowGreeting(home_, evening), '晚上好。今天有 2 道题等你复习。');
  });

  test('第一条继续入口是题目时接题目题干', () {
    final home_ = home(
      entries: [
        const ContinueEntry.reviewQuestion(Question(id: 'q-1', stem: '条件概率')),
      ],
    );
    expect(nowGreeting(home_, evening), '晚上好。上次停在《条件概率》，想接着来，还是问点新的？');
  });

  test('有继续入口时接上一条', () {
    final home_ = home(entries: [conversationEntry(title: '条件概率')]);
    expect(nowGreeting(home_, evening), '晚上好。上次停在《条件概率》，想接着来，还是问点新的？');
  });

  test('首读失败时说明下面可以重试', () {
    expect(
      nowGreeting(home(pending: pendingItem), evening, failed: true),
      '晚上好。首页没读出来，下面可以重试；输入框照常能用。',
    );
  });

  test('没有标题的讨论取最近一次提问的第一行', () {
    final home_ = home(
      entries: [conversationEntry(lastUserMessage: '条件概率怎么算\n第二行')],
    );
    expect(nowGreeting(home_, evening), '晚上好。上次停在《条件概率怎么算》，想接着来，还是问点新的？');
  });

  test('标题超过 14 个字截断加省略号', () {
    final home_ = home(entries: [conversationEntry(title: '一二三四五六七八九十一二三四五六')]);
    expect(
      nowGreeting(home_, evening),
      '晚上好。上次停在《一二三四五六七八九十一二三四…》，想接着来，还是问点新的？',
    );
  });
}
