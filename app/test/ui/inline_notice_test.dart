import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/workspace_widgets.dart';

void main() {
  testWidgets('失败说明可以同时带重试与动作，两者都能触发', (tester) async {
    var retried = 0;
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        builder: (context, child) =>
            forui.FTheme(data: zhixinForuiTheme, child: child!),
        home: Scaffold(
          body: InlineNotice(
            message: '回答没有保存',
            onRetry: () => retried++,
            actions: [
              TextButton(onPressed: () => opened++, child: const Text('查看原因')),
            ],
          ),
        ),
      ),
    );

    expect(find.text('回答没有保存'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('查看原因'), findsOneWidget);

    // 说明出现时按高度展开并淡入，等它展开再点里面的动作。
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.tap(find.text('查看原因'));
    await tester.pumpAndSettle();
    expect(retried, 1);
    expect(opened, 1);
    expect(tester.takeException(), isNull);
  });
}
