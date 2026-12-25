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
  testWidgets('窄屏长操作移到正文下方并保留重试入口', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      pageHost(
        Center(
          child: SizedBox(
            width: 224,
            child: InlineNotice(
              message: '回答未完成，已保留收到的内容。',
              retryLabel: '重试这次回答',
              onRetry: () => calls++,
            ),
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    final retry = find.text('重试这次回答');
    expect(
      tester.getTopLeft(retry).dy,
      greaterThan(tester.getBottomLeft(find.textContaining('回答未完成')).dy),
    );
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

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

  testWidgets('窄屏大字下重试按钮换到下一行，隐藏后提示不再占位', (tester) async {
    const text = '读取材料没有完成，请检查网络后重试。';
    Widget page(String? message) => pageHost(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.8)),
        child: Center(
          child: SizedBox(
            width: 220,
            child: InlineNotice(message: message, onRetry: () {}),
          ),
        ),
      ),
      scaffold: true,
    );
    await tester.pumpWidget(page(null));
    await tester.pumpWidget(page(text));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('重试')).dy,
      greaterThan(tester.getBottomLeft(find.text(text)).dy),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(page(null));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text(text), findsOneWidget, reason: '收起途中保留上一条说明，只由外层收缩');
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(InlineNotice)).height, 0);
    expect(find.text('重试'), findsNothing);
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
