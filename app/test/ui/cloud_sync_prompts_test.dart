import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/ui/features/cloud_sync_prompts.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';

void main() {
  bool? autoSyncResult;
  String? aliasResult;

  setUp(() {
    autoSyncResult = null;
    aliasResult = null;
  });

  Widget app() => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      home: Builder(
        builder: (context) => Column(
          children: [
            TextButton(
              onPressed: () async {
                autoSyncResult = await confirmEnableAutoSync(
                  context,
                  accountLabel: 'a@example.com',
                );
              },
              child: const Text('开启自动同步'),
            ),
            TextButton(
              onPressed: () async {
                aliasResult = await promptDeviceAlias(
                  context,
                  currentAlias: '旧设备名',
                );
              },
              child: const Text('设备改名'),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> open(WidgetTester tester, String label) async {
    await tester.pumpWidget(app());
    await tester.tap(find.widgetWithText(TextButton, label));
    await tester.pumpAndSettle();
  }

  testWidgets('开启自动同步确认点名账号，取消保持暂停', (tester) async {
    await open(tester, '开启自动同步');
    expect(find.byType(ZhixinDialogLayout), findsOneWidget);
    expect(find.textContaining('自动向 a@example.com 同步改动'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await tester.pumpAndSettle();
    expect(autoSyncResult, isFalse);
  });

  testWidgets('开启自动同步确认点开启返回 true', (tester) async {
    await open(tester, '开启自动同步');
    await tester.tap(find.widgetWithText(forui.FButton, '开启'));
    await tester.pumpAndSettle();
    expect(autoSyncResult, isTrue);
  });

  testWidgets('设备改名弹窗预填当前名称并返回修改结果', (tester) async {
    await open(tester, '设备改名');
    expect(find.byType(ZhixinDialogLayout), findsOneWidget);
    final field = find.descendant(
      of: find.byType(ZhixinDialogLayout),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '主力手机');
    await tester.tap(find.widgetWithText(forui.FButton, '保存'));
    await tester.pumpAndSettle();
    expect(aliasResult, '主力手机');
  });

  test('同步结束之后的说明按结论给出', () {
    expect(syncResultNotice(null), '已取消同步');
    expect(syncResultNotice(const SyncResult()), '没有需要同步的更改。');
    expect(
      syncResultNotice(const SyncResult(pushedCommits: 1)),
      '同步完成，上传 1 条记录',
    );
    expect(
      syncResultNotice(
        const SyncResult(
          pulledCommits: 2,
          pushedCommits: 3,
          uploadedAssets: 1,
          downloadedAssets: 4,
        ),
      ),
      '同步完成，收到 2 条记录，上传 3 条记录，上传 1 个附件，下载 4 个附件',
    );
  });
}
