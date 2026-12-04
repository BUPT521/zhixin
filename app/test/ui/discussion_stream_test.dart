import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/discussion_stream.dart';

void main() {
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
}
