import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';

ShapeDecoration _noticeDecoration(WidgetTester tester) =>
    tester
            .widget<DecoratedBox>(
              find
                  .descendant(
                    of: find.byType(InlineNotice),
                    matching: find.byType(DecoratedBox),
                  )
                  .first,
            )
            .decoration
        as ShapeDecoration;

void main() {
  testWidgets('失败说明保留错误色描边，中性说明不画边', (tester) async {
    final colors = zhixinForuiTheme.extension<ZhixinTheme>().colors;

    await tester.pumpWidget(
      pageHost(const InlineNotice(message: '没有保存'), scaffold: true),
    );
    expect(
      (_noticeDecoration(tester).shape as RoundedSuperellipseBorder).side.color,
      colors.error.withValues(alpha: 0.4),
    );

    await tester.pumpWidget(
      pageHost(
        const InlineNotice(message: '正在校验云端备份…', tone: NoticeTone.info),
        scaffold: true,
      ),
    );
    expect(
      (_noticeDecoration(tester).shape as RoundedSuperellipseBorder).side,
      BorderSide.none,
    );
  });

  testWidgets('失败说明可以同时带重试与动作，两者都能触发', (tester) async {
    var retried = 0;
    var opened = 0;
    await tester.pumpWidget(
      pageHost(
        InlineNotice(
          message: '回答没有保存',
          onRetry: () => retried++,
          actions: [
            TextButton(onPressed: () => opened++, child: const Text('查看原因')),
          ],
        ),
        scaffold: true,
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
