import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:zhixin/domain/models/persona.dart';
import 'package:zhixin/domain/rules/builtin_personas.dart';
import 'package:zhixin/platform/system_share_channel.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 人格清单损坏时的提示与恢复入口：保留上一次读到的人格，但必须告诉用户
/// 可以重置为内置人格或重新导入，不能只显示“读不出来”。
void main() {
  registerWorkspaceTests();

  Future<void> corruptPersonaItems(WidgetTester tester) async {
    await tester.runAsync(() async {
      await scope!.testing.db.execute(
        "INSERT OR REPLACE INTO app_meta(key, value, updated_at) "
        "VALUES('persona.items', '不是 JSON', '2026-12-01T00:00:00.000Z')",
      );
    });
  }

  testWidgets('人格清单损坏时说明原因并可重置为内置人格', (tester) async {
    await openApp(tester);
    await corruptPersonaItems(tester);

    await openMineEntry(tester, '对话与学习风格');
    await waitFor(tester, find.textContaining('人格清单读不出来'));

    expect(find.textContaining('已保留上一次读到的人格'), findsOneWidget);
    expect(find.textContaining('可以重置为内置人格，或重新导入'), findsOneWidget);
    expect(find.text('重置为内置人格'), findsOneWidget);

    await tester.tap(find.text('重置为内置人格'));
    await settle(tester);

    expect(find.textContaining('人格清单读不出来'), findsNothing);
    expect(find.text('重置为内置人格'), findsNothing);
    expect(scope!.settings.personas.problem, isNull);
    expect(
      scope!.settings.personas.items.map((persona) => persona.id),
      builtinPersonas.map((persona) => persona.id),
    );
    expect(scope!.settings.personas.active, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('人格清单损坏时设置入口标出异常', (tester) async {
    await openApp(tester);
    await corruptPersonaItems(tester);

    await openMineEntry(tester, '设置');
    await waitFor(tester, find.text('人格清单异常'));

    expect(find.text('人格清单异常'), findsOneWidget);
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
    expect(find.textContaining('选择后使用默认语气'), findsOneWidget);
    expect(find.textContaining('当前未启用人格'), findsNothing);
    final share = find.byIcon(FLucideIcons.share2);
    await tester.ensureVisible(share);
    await tester.pumpAndSettle();
    await tester.tap(share);
    await tester.pump();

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
