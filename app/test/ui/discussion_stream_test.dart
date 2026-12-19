import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ui/features/discussion_stream.dart';

void main() {
  testWidgets('旧计时器先于帧回调到期时仍交付迟到分片，重复正文不延长窗口', (tester) async {
    var calls = 0;
    final stream = DiscussionStream(onSettled: () => calls++);
    addTearDown(stream.dispose);
    stream.begin(retrying: false, afterMessageId: null);
    stream.showPartial('开头');
    stream.settle();
    await tester.pump(const Duration(milliseconds: 219));
    stream.showPartial('开头和结尾');
    await tester.pump(const Duration(milliseconds: 2));
    expect(stream.text.value, '开头和结尾');
    expect(calls, 0);
    stream.showPartial('开头和结尾');
    await tester.pump(const Duration(milliseconds: 218));
    expect(stream.streaming, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(calls, 1);
    expect(stream.streaming, isFalse);
  });

  testWidgets('末片已经显示超过收尾窗口时同步结束', (tester) async {
    final stream = DiscussionStream();
    addTearDown(stream.dispose);
    stream.begin(retrying: false, afterMessageId: null);
    stream.showPartial('已显示');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 230));
    stream.settle();
    expect(stream.streaming, isFalse);
  });

  testWidgets('页面释放之后的流式正文不再写已经销毁的通知器', (tester) async {
    final stream = DiscussionStream();
    stream.begin(retrying: false, afterMessageId: null);
    stream.dispose();

    // 离开讨论页之后请求仍在继续，分片回调迟到时不能碰已经销毁的通知器。
    stream.showPartial('迟到的正文');
    await tester.pump();

    expect(tester.takeException(), isNull);
  });

  testWidgets('流式正文仍然按帧交给界面', (tester) async {
    final stream = DiscussionStream();
    addTearDown(stream.dispose);
    stream.begin(retrying: false, afterMessageId: null);

    stream.showPartial('第一段');
    stream.showPartial('第一段与第二段');
    await tester.pump();

    expect(stream.text.value, '第一段与第二段');
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式状态转发回答阶段，出错与收尾后正确复位', (tester) async {
    final stream = DiscussionStream();
    addTearDown(stream.dispose);
    final cancel = stream.begin(retrying: false, afterMessageId: 'msg-0');
    final progress = cancel.progress!;

    expect(stream.phase.value, AnswerPhase.preparing);
    progress.report(AnswerPhase.thinking);
    expect(stream.phase.value, AnswerPhase.thinking);
    progress.report(AnswerPhase.reading);
    expect(stream.phase.value, AnswerPhase.reading);

    stream.fail();
    expect(stream.streaming, isFalse);
    expect(stream.settling.value, isFalse);
    expect(stream.phase.value, AnswerPhase.preparing);

    progress.report(AnswerPhase.writing);
    expect(stream.phase.value, AnswerPhase.preparing);
  });

  testWidgets('有最近流式分片时收尾先等待排空，停止与立即模式同步落定', (tester) async {
    var settledCalls = 0;
    final stream = DiscussionStream(onSettled: () => settledCalls++);
    addTearDown(stream.dispose);

    stream.begin(retrying: false, afterMessageId: 'msg-0');
    stream.showPartial('正在生成末尾文字');
    await tester.pump();
    expect(stream.text.value, '正在生成末尾文字');

    stream.receivedAnswer();
    expect(stream.streaming, isTrue);
    expect(stream.settling.value, isTrue);
    expect(settledCalls, 0);

    await tester.pump(const Duration(milliseconds: 240));
    expect(settledCalls, 1);
    expect(stream.streaming, isFalse);
    expect(stream.settling.value, isFalse);
    expect(stream.text.value, isEmpty);

    stream.begin(retrying: false, afterMessageId: 'msg-1');
    stream.showPartial('用户点停止的正文');
    await tester.pump();
    stream.stop();
    stream.settle();
    expect(stream.streaming, isFalse);
    expect(stream.settling.value, isFalse);
    expect(settledCalls, 1);

    stream.begin(retrying: false, afterMessageId: 'msg-2');
    stream.showPartial('关闭动效时直接落定');
    await tester.pump();
    stream.settle(immediate: true);
    expect(stream.streaming, isFalse);
    expect(stream.settling.value, isFalse);
    expect(settledCalls, 1);
  });

  testWidgets('收尾等待期间迟到的分片重新计时，末尾不会被提前截断', (tester) async {
    var settledCalls = 0;
    final stream = DiscussionStream(onSettled: () => settledCalls++);
    addTearDown(stream.dispose);

    stream.begin(retrying: false, afterMessageId: 'msg-0');
    stream.showPartial('第一段');
    await tester.pump();
    stream.receivedAnswer();
    expect(stream.settling.value, isTrue);

    await tester.pump(const Duration(milliseconds: 200));
    expect(stream.streaming, isTrue);
    stream.showPartial('第一段与迟到的末尾');
    await tester.pump();
    expect(stream.text.value, '第一段与迟到的末尾');

    await tester.pump(const Duration(milliseconds: 200));
    expect(stream.streaming, isTrue);
    expect(settledCalls, 0);
    await tester.pump(const Duration(milliseconds: 40));
    expect(stream.streaming, isFalse);
    expect(settledCalls, 1);
  });

  testWidgets('重复请求收尾不会提前结束刚发出的最后一片', (tester) async {
    var settledCalls = 0;
    final stream = DiscussionStream(onSettled: () => settledCalls++);
    addTearDown(stream.dispose);

    stream.begin(retrying: false, afterMessageId: 'msg-0');
    stream.showPartial('一条被重复通知收尾的回答');
    await tester.pump();
    stream.receivedAnswer();
    await tester.pump(const Duration(milliseconds: 120));
    stream.receivedAnswer();

    await tester.pump(const Duration(milliseconds: 80));
    expect(stream.streaming, isTrue);
    expect(settledCalls, 0);
    await tester.pump(const Duration(milliseconds: 40));
    expect(stream.streaming, isFalse);
    expect(settledCalls, 1);
  });
}
