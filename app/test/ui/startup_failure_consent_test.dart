import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/startup_failure_page.dart';
import 'package:zhixin/ui/design/theme.dart';

Widget _host({required bool networkAllowed}) => MaterialApp(
  theme: zhixinTheme,
  builder: (context, home) =>
      forui.FTheme(data: zhixinForuiTheme, child: home!),
  home: StartupFailurePage(
    error: StateError('disk full'),
    stack: StackTrace.current,
    retrying: false,
    onRetry: () async {},
    diagnostics: 'diag',
    networkAllowed: networkAllowed,
  ),
);

void main() {
  testWidgets('同意须知之后启动失败页才提供发送诊断反馈', (tester) async {
    await tester.pumpWidget(_host(networkAllowed: false));
    expect(find.text('发送诊断反馈'), findsNothing);
    expect(find.text('复制诊断信息'), findsOneWidget);
    expect(find.textContaining('同意《用户须知》'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(_host(networkAllowed: true));
    expect(find.text('发送诊断反馈'), findsOneWidget);
    expect(find.textContaining('同意《用户须知》'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
