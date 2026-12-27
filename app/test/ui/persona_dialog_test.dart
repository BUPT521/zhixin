import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/persona.dart';
import 'package:zhixin/domain/rules/builtin_personas.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';
import 'package:zhixin/platform/system_share_channel.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 人格设置存在同步表 `setting` 里：读不出来的自定义人格行只跳过这一行并
/// 说明原因，界面提供重置入口；内置人格与默认值不预写。
void main() {
  registerWorkspaceTests();

  /// 写入一行坏掉的自定义人格设置。
  Future<void> corruptPersonaSetting(WidgetTester tester) async {
    await tester.runAsync(() async {
      await scope!.testing.db.execute(
        'INSERT OR REPLACE INTO setting '
        '(id, "key", value_json, created_at, updated_at, deleted_at) '
        'VALUES (?, ?, ?, ?, ?, NULL)',
        [
          uuidV5('setting|persona.item.broken'),
          'persona.item.broken',
          '不是 JSON',
          '2026-12-01T00:00:00.000Z',
          '2026-12-01T00:00:00.000Z',
        ],
      );
    });
  }

  Future<List<Map<String, Object?>>> settingRows(WidgetTester tester) async {
    late List<Map<String, Object?>> rows;
    await tester.runAsync(() async {
      rows = await scope!.testing.db.rawQuery(
        'SELECT * FROM setting ORDER BY "key"',
      );
    });
    return rows;
  }

  testWidgets('人格设置读不出来时说明原因并可重置为内置人格', (tester) async {
    await openApp(tester);
    // 启动本身不写人格设置：内置人格与默认值只在代码里。
    expect(await settingRows(tester), isEmpty, reason: '启动不预写任何人格设置行');

    await corruptPersonaSetting(tester);
    await openMineEntry(tester, '对话与学习风格');
    await waitFor(tester, find.textContaining('条自定义人格设置读不出来'));

    expect(find.textContaining('内置人格不受影响'), findsOneWidget);
    expect(find.textContaining('可以重新导入'), findsOneWidget);
    expect(find.text('恢复内置风格'), findsOneWidget);

    await tester.tap(find.text('恢复内置风格'));
    await settle(tester);
    expect(find.textContaining('所有自定义风格都会删除'), findsOneWidget);
    await tester.tap(find.text('删除并恢复'));
    await settle(tester);

    expect(find.textContaining('条自定义人格设置读不出来'), findsNothing);
    expect(find.text('恢复内置风格'), findsNothing);
    expect(scope!.settings.personas.problem, isNull);
    expect(
      scope!.settings.personas.items.map((persona) => persona.id),
      builtinPersonas.map((persona) => persona.id),
    );
    expect(scope!.settings.personas.active, isNull);
    final rows = await settingRows(tester);
    for (final row in rows.where(
      (row) => (row['key']! as String).startsWith('persona.item.'),
    )) {
      expect(row['deleted_at'], isNotNull, reason: '自定义人格行全部软删');
    }
    final active = rows.singleWhere((row) => row['key'] == 'persona.active');
    expect(active['value_json'], '{"id":null}');
    expect(tester.takeException(), isNull);
  });

  testWidgets('人格设置读不出来时设置入口标出异常', (tester) async {
    await openApp(tester);
    await corruptPersonaSetting(tester);

    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text(tabMine),
      ),
    );
    await settle(tester);
    await waitFor(tester, find.text('暂时无法读取风格'));

    expect(
      find.descendant(
        of: find.widgetWithText(GroupRow, '对话与学习风格'),
        matching: find.text('暂时无法读取风格'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('已写进 setting 的自定义人格能在风格列表读到', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.testing.db.execute(
        'INSERT OR REPLACE INTO setting '
        '(id, "key", value_json, created_at, updated_at, deleted_at) '
        'VALUES (?, ?, ?, ?, ?, NULL)',
        [
          uuidV5('setting|persona.item.accept-captain'),
          'persona.item.accept-captain',
          jsonEncode({
            'id': 'accept-captain',
            'name': '验收船长',
            'description': '语气沉稳，结尾带固定称呼',
            'author': '验收样例',
            'text': '称呼用户为船员，每次回答最后单独一行写验收船长。',
          }),
          '2026-12-01T00:00:00.000Z',
          '2026-12-01T00:00:00.000Z',
        ],
      );
      await scope!.testing.db.execute(
        'INSERT OR REPLACE INTO setting '
        '(id, "key", value_json, created_at, updated_at, deleted_at) '
        'VALUES (?, ?, ?, ?, ?, NULL)',
        [
          uuidV5('setting|persona.active'),
          'persona.active',
          '{"id":"accept-captain"}',
          '2026-12-01T00:00:00.000Z',
          '2026-12-01T00:00:00.000Z',
        ],
      );
    });

    await openMineEntry(tester, '对话与学习风格');
    final sheetCaptain = find.descendant(
      of: find.byType(DetailScaffold),
      matching: find.text('验收船长'),
    );
    await waitFor(tester, sheetCaptain);

    final options = find.widgetWithText(GroupCard, '默认语气');
    final divider = find
        .descendant(of: options, matching: find.byType(HairlineDivider))
        .first;
    final title = find.descendant(of: options, matching: find.text('默认语气'));
    expect(
      tester.widget<HairlineDivider>(divider).indent,
      closeTo(tester.getTopLeft(title).dx - tester.getTopLeft(options).dx, 0.5),
      reason: '无图标的风格列表分隔线从标题起排',
    );
    expect(sheetCaptain, findsOneWidget);
    expect(scope!.settings.personas.problem, isNull);
    expect(scope!.settings.personas.activeId, 'accept-captain');
    expect(scope!.settings.personas.active!.name, '验收船长');
    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义人格可从风格列表经系统分享发送完整纯文本', (tester) async {
    const persona = Persona(
      id: 'accept-captain',
      name: '验收船长',
      description: '语气沉稳，结尾带固定称呼',
      author: '验收样例',
      text: '称呼用户为船员，每次回答最后单独一行写验收船长。',
    );
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.settings.personas.save(persona);
      await scope!.settings.personas.setActive(persona.id);
    });
    // 自定义人格与启用项各写一行同步表；旧的 app_meta 人格项不再出现。
    final rows = await settingRows(tester);
    expect(rows.map((row) => row['key']), [
      'persona.active',
      'persona.item.accept-captain',
    ]);
    expect(
      rows.singleWhere((row) => row['key'] == 'persona.active')['value_json'],
      '{"id":"accept-captain"}',
    );
    late int legacyRows;
    await tester.runAsync(() async {
      legacyRows =
          (await scope!.testing.db.rawQuery(
                "SELECT COUNT(*) AS n FROM app_meta "
                "WHERE \"key\" IN ('persona.items', 'persona.active')",
              )).single['n']!
              as int;
    });
    expect(legacyRows, 0, reason: '人格不再写 app_meta');

    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel(SystemShareChannel.channelName),
      (call) async {
        calls.add(call);
        return true;
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel(SystemShareChannel.channelName),
        null,
      ),
    );

    await openMineEntry(tester, '对话与学习风格');
    await waitFor(tester, find.text('验收船长'));
    expect(find.text('默认语气'), findsOneWidget);
    expect(find.text('使用默认语气'), findsNothing);
    expect(find.textContaining('当前未启用人格'), findsNothing);
    final more = find.byType(ZhixinRowMenuButton);
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享风格'));
    await tester.pumpAndSettle();

    expect(calls, hasLength(1));
    expect(calls.single.method, 'shareText');
    final arguments = (calls.single.arguments as Map).cast<String, Object?>();
    expect(arguments['subject'], '知新人格：验收船长');
    expect(arguments['text'], encodePersonaPlainText(persona));
    expect(arguments['text'], contains('标识：accept-captain'));
    expect(arguments['text'], contains('作者：验收样例'));
    expect(arguments['text'], contains('---\n称呼用户为船员'));
    expect(tester.takeException(), isNull);
  });
}
