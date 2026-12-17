import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/features/settings_page.dart';

import 'workspace_support.dart';

/// 设置页的每日截止时间：点选之后字段先换新值，保存成功之后库里也是新值。
///
/// 截止小时写在 `app_meta` 里，写入不形成提交、也没有表通知，页面靠保存之后换
/// 一条新流重读；只重读不先换值的话，浮层收起之后字段会停在旧的小时上。
void main() {
  registerWorkspaceTests();

  testWidgets('设置页点选每日截止时间之后，字段换成新值并写进库', (tester) async {
    await openApp(tester);
    await openMineEntry(tester, '设置');
    expect(find.byType(SettingsPage), findsOneWidget);

    final field = selectField<int>('每天的截止时间');
    String shown() => tester.widget<EditableText>(field).controller.text;
    expect(shown(), '4 点', reason: '首读落下之后是库里的值');

    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.tap(find.text('6 点').last);
    await tester.pumpAndSettle();

    // 写入还在进行（假时间推不动数据库），字段已经是刚点的小时。
    expect(shown(), '6 点');

    await settle(tester);
    expect(shown(), '6 点', reason: '重读之后仍是新值');
    final stored = await tester.runAsync(
      () => scope!.settings.edit.cutoffHour(),
    );
    expect(stored, 6);
    expect(tester.takeException(), isNull);
  });
}
