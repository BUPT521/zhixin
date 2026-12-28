import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/persona_catalog.dart';
import 'package:zhixin/domain/models/persona.dart';
import 'package:zhixin/platform/system_share_channel.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/features/persona_dialog.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 对话与学习风格（人格）：纯文本导入、逐项校验、编辑与删除、保存后自动启用，
/// 以及读取、写入、分享与重置失败时各自的说明。
///
/// 面板本身只有 [showPersonaStyleSheet] 一个入口，用例从一个按钮进入，经它读
/// 设置、开面板，与“我的 / 设置”里的真实路径一致；失败分支靠替换人格设置仓
/// 的替身注入，不改生产代码。
void main() {
  registerWorkspaceTests();

  /// 装好应用根，只摆一个打开面板的按钮。
  ///
  /// 面板打开时会把当时的人格清单实例接过去，因此预置数据与替身都要在这一步
  /// 之后、点按钮之前完成。
  Future<void> pumpEntry(WidgetTester tester) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 2000),
      home: const _StyleEntry(),
    );
  }

  Future<void> tapEntry(WidgetTester tester) async {
    await tester.tap(find.text('打开对话与学习风格'));
    await settle(tester);
  }

  /// 把人格设置仓换成可注入失败的替身，其余服务保持原样。
  _FlakyPersonaStore replacePersonaStore({
    void Function(_FlakyPersonaStore store)? configure,
  }) {
    final store = _FlakyPersonaStore(scope!.settings.personas.store);
    configure?.call(store);
    final current = scope!.services;
    final settings = current.settings;
    scope!.testing.replaceServices(
      AppServices(
        chat: current.chat,
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: SettingsServices(
          edit: settings.edit,
          embedding: settings.embedding,
          personas: PersonaCatalog(store: store),
          aiFactory: settings.aiFactory,
        ),
        data: current.data,
        account: current.account,
      ),
    );
    return store;
  }

  /// 在已经打开的面板里进入新建 / 导入对话框。
  Future<void> openImportDialog(WidgetTester tester) async {
    await tester.tap(find.text('新增或导入自定义风格'));
    await settle(tester);
    expect(find.text('新增或导入风格'), findsOneWidget);
  }

  Future<void> selectAction(WidgetTester tester, String action) async {
    await tester.tap(find.byType(ZhixinRowMenuButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await tester.pumpAndSettle();
  }

  Future<void> openPaste(WidgetTester tester) async {
    expect(find.byType(EditableText), findsNWidgets(4));
    await tester.tap(find.text('从分享文本导入'));
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsOneWidget);
  }

  /// 对话框里的输入框依次是名称、说明、作者与讲解方式。
  Finder fields() => find.byType(EditableText);

  String fieldText(WidgetTester tester, int index) => tester
      .widget<EditableText>(find.byType(EditableText).at(index))
      .controller
      .text;

  /// 逐项填一份能通过校验的新人格。
  Future<void> fillNewPersona(
    WidgetTester tester, {
    String name = '新风格',
  }) async {
    await tester.enterText(fields().at(0), name);
    await tester.enterText(fields().at(1), '一句说明');
    await tester.enterText(fields().at(2), '署名');
    await tester.enterText(fields().at(3), '设定正文。');
  }

  const sharedText =
      '知新人格\n'
      '标识：accept-captain\n'
      '名称：验收船长\n'
      '说明：语气沉稳，结尾带固定称呼\n'
      '作者：验收样例\n'
      '---\n'
      '称呼用户为船员，每次回答最后单独一行写验收船长。';

  const seedPersona = Persona(
    id: 'accept-captain',
    name: '验收船长',
    description: '语气沉稳',
    author: '验收样例',
    text: '称呼用户为船员。',
  );

  testWidgets('纯文本识别成功填入各字段，保存后写进设置并自动启用', (tester) async {
    await pumpEntry(tester);
    await tapEntry(tester);
    await openImportDialog(tester);
    await openPaste(tester);

    // 空文本点识别只提示先粘贴，不覆盖任何字段。
    await tester.tap(find.text('填入风格'));
    // 错误行从字段下方展开有一段短动画，等它画完再断言。
    await tester.pumpAndSettle();
    expect(find.text('请粘贴分享文本'), findsOneWidget);

    await tester.enterText(fields().first, sharedText);
    await tester.tap(find.text('填入风格'));
    await settle(tester);
    expect(find.text('请粘贴分享文本'), findsNothing);
    expect(fieldText(tester, 0), '验收船长');
    expect(fieldText(tester, 1), '语气沉稳，结尾带固定称呼');
    expect(fieldText(tester, 2), '验收样例');
    expect(fieldText(tester, 3), '称呼用户为船员，每次回答最后单独一行写验收船长。');
    expect(find.textContaining('/ 800 字'), findsOneWidget);

    await tester.tap(find.text('保存并启用'));
    await settle(tester);

    final catalog = scope!.settings.personas;
    final saved = catalog.items.singleWhere(
      (item) => item.id == 'accept-captain',
    );
    expect(saved.name, '验收船长');
    expect(saved.author, '验收样例');
    expect(saved.text, '称呼用户为船员，每次回答最后单独一行写验收船长。');
    // 保存之后自动启用这一条，列表行尾打对勾。
    expect(catalog.activeId, 'accept-captain');
    expect(find.byIcon(FLucideIcons.check), findsOneWidget);
    expect(find.byType(EditableText), findsNothing, reason: '保存之后对话框退出');

    // 再读一次设置：写入已经落库，不是只改了内存里的清单。
    await tester.runAsync(() => catalog.load());
    expect(catalog.items.map((item) => item.id), contains('accept-captain'));
    expect(catalog.activeId, 'accept-captain');
  });

  testWidgets('名称、说明、作者与设定为空时逐项写在字段旁，补齐之前不保存', (tester) async {
    await pumpEntry(tester);
    await tapEntry(tester);
    await openImportDialog(tester);

    await tester.tap(find.text('保存并启用'));
    await settle(tester);

    expect(find.byType(EditableText), findsWidgets, reason: '校验不通过时对话框不关闭');
    expect(find.text('请填写名称'), findsOneWidget);
    expect(find.text('请填写说明'), findsOneWidget);
    expect(find.text('请填写作者'), findsOneWidget);
    expect(find.text('请填写讲解方式'), findsOneWidget);
    expect(
      scope!.settings.personas.items.map((item) => item.id),
      isNot(contains('custom-1')),
    );

    // 改哪一项就清掉那一项上一次的提示。
    await tester.enterText(fields().at(0), '严谨审题');
    await tester.pumpAndSettle();
    expect(find.text('请填写名称'), findsNothing);
    expect(find.text('请填写说明'), findsOneWidget);
    await tester.enterText(fields().at(1), '先圈条件再动笔');
    await tester.enterText(fields().at(2), '验收样例');
    await tester.enterText(fields().at(3), '先把已知条件圈出来再讲下一步。');
    await tester.tap(find.text('保存并启用'));
    await settle(tester);

    final saved = scope!.settings.personas.items.singleWhere(
      (item) => item.name == '严谨审题',
    );
    expect(saved.id, 'custom-1', reason: '没有指定标识时按 custom-序号 生成');
    expect(scope!.settings.personas.activeId, 'custom-1');

    // 设定文本超过 800 字时拒绝保存，并说明超出了多少字。
    await openImportDialog(tester);
    await fillNewPersona(tester, name: '超长设定');
    await tester.enterText(fields().at(3), '长' * 801);
    await tester.pumpAndSettle();
    expect(find.text('801 / 800 字'), findsOneWidget);
    await tester.tap(find.text('保存并启用'));
    await tester.pumpAndSettle();
    expect(find.text('请删减 1 字'), findsOneWidget);
    expect(
      scope!.settings.personas.items.map((item) => item.name),
      isNot(contains('超长设定')),
    );
    await tester.tap(find.text('取消'));
    await settle(tester);
  });

  testWidgets('导入的标识已经存在时改用带序号的标识，不覆盖原条目', (tester) async {
    await pumpEntry(tester);
    await tester.runAsync(
      () => scope!.settings.personas.save(
        const Persona(
          id: 'accept-captain',
          name: '验收船长',
          description: '原来的说明',
          author: '验收样例',
          text: '原来的设定。',
        ),
      ),
    );
    await tapEntry(tester);
    await openImportDialog(tester);

    await openPaste(tester);
    await tester.enterText(fields().first, sharedText);
    await tester.tap(find.text('填入风格'));
    await settle(tester);
    await tester.tap(find.text('保存并启用'));
    await settle(tester);

    final items = scope!.settings.personas.items;
    final captains = items.where((item) => item.name == '验收船长').toList();
    expect(captains.map((item) => item.id), [
      'accept-captain',
      'accept-captain-2',
    ]);
    expect(
      items.singleWhere((item) => item.id == 'accept-captain').description,
      '原来的说明',
      reason: '原条目的内容没有被覆盖',
    );
    expect(scope!.settings.personas.activeId, 'accept-captain-2');
  });

  testWidgets('编辑已有人格时预填原值，保存后更新这一条并自动启用', (tester) async {
    await pumpEntry(tester);
    await tester.runAsync(() => scope!.settings.personas.save(seedPersona));
    await tapEntry(tester);

    await selectAction(tester, '编辑风格');
    await settle(tester);
    expect(find.text('编辑自定义风格'), findsOneWidget);
    expect(fieldText(tester, 0), '验收船长');
    expect(fieldText(tester, 1), '语气沉稳');
    expect(fieldText(tester, 2), '验收样例');
    expect(fieldText(tester, 3), '称呼用户为船员。');
    expect(find.text('从分享文本导入'), findsNothing, reason: '编辑时不再显示导入框');

    await tester.enterText(find.byType(EditableText).at(1), '改成新的说明');
    await tester.tap(find.text('保存并启用'));
    await settle(tester);

    final catalog = scope!.settings.personas;
    final updated = catalog.items.singleWhere(
      (item) => item.id == 'accept-captain',
    );
    expect(updated.description, '改成新的说明');
    expect(updated.name, '验收船长');
    expect(catalog.activeId, 'accept-captain');
    expect(
      catalog.items.where((item) => item.id == 'accept-captain'),
      hasLength(1),
    );
    expect(find.text('改成新的说明'), findsOneWidget);
  });

  testWidgets('默认语气与内置人格切换写入启用项，删除自定义人格回到默认语气', (tester) async {
    await pumpEntry(tester);
    await tester.runAsync(() async {
      await scope!.settings.personas.save(seedPersona);
      await scope!.settings.personas.setActive(seedPersona.id);
    });
    await tapEntry(tester);

    await tester.tap(find.text('默认语气'));
    await settle(tester);
    expect(scope!.settings.personas.activeId, isNull);

    await tester.tap(find.text('温和讲题'));
    await settle(tester);
    expect(scope!.settings.personas.activeId, 'calm-teacher');

    // 自定义条目正在启用时删除它：条目消失，启用项一并回到默认语气。
    await tester.tap(find.text('验收船长'));
    await settle(tester);
    expect(scope!.settings.personas.activeId, 'accept-captain');
    await selectAction(tester, '删除风格');
    expect(find.textContaining('删除后将使用默认语气'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(scope!.settings.personas.activeId, 'accept-captain');
    await selectAction(tester, '删除风格');
    await tester.tap(find.text('删除'));
    await settle(tester);

    expect(
      scope!.settings.personas.items.map((item) => item.id),
      isNot(contains('accept-captain')),
    );
    expect(scope!.settings.personas.activeId, isNull);
    expect(find.text('验收船长'), findsNothing);
  });

  testWidgets('分享打不开时说明设备不支持，通道报错时说明原因', (tester) async {
    await pumpEntry(tester);
    await tester.runAsync(() => scope!.settings.personas.save(seedPersona));
    await tapEntry(tester);

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel(SystemShareChannel.channelName),
      (call) async => false,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel(SystemShareChannel.channelName),
        null,
      ),
    );

    await selectAction(tester, '分享风格');
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('无法打开分享面板'), findsOneWidget);
    await clearToasts(tester);

    // 平台通道直接报错：说明里给出动作、保留状态与下一步。
    messenger.setMockMethodCallHandler(
      const MethodChannel(SystemShareChannel.channelName),
      (call) async => throw PlatformException(code: 'unsupported'),
    );
    await selectAction(tester, '分享风格');
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('分享对话风格没有完成，请检查系统分享设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('人格设置读不出来时只在提示条说明原因，面板不打开', (tester) async {
    await pumpEntry(tester);
    replacePersonaStore(configure: (store) => store.failReads = true);
    // 提示条只停在屏幕上几秒，这里按帧推进，不能走会顺手收起提示的 settle。
    await tester.tap(find.text('打开对话与学习风格'));
    await settleFrames(tester, scope, rounds: 8);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('读取对话风格没有完成，请重试'), findsOneWidget);
    expect(find.text('默认语气'), findsNothing);
    await clearToasts(tester);
    // 失败不改动已经读到的那份清单。
    expect(scope!.settings.personas.activeId, 'calm-teacher');
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换、删除与保存写入失败时各自说明，原有配置不动', (tester) async {
    await pumpEntry(tester);
    await tester.runAsync(() => scope!.settings.personas.save(seedPersona));
    replacePersonaStore(
      configure: (store) {
        store.mergeFailsFrom = 1;
        store.failDeletes = true;
      },
    );
    await tapEntry(tester);

    // 切换启用项写入失败。
    await tester.tap(find.text('简短直接'));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('切换对话风格没有完成，请重试。'), findsOneWidget);
    await clearToasts(tester);
    expect(scope!.settings.personas.activeId, 'calm-teacher');

    // 保存新条目也失败，清单里不出现这一条。
    await openImportDialog(tester);
    await fillNewPersona(tester);
    await tester.tap(find.text('保存并启用'));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('保存自定义风格没有完成，请重试。'), findsOneWidget);
    expect(fieldText(tester, 0), '新风格');
    expect(fieldText(tester, 3), '设定正文。');
    expect(
      scope!.settings.personas.items.map((item) => item.id),
      isNot(contains('custom-1')),
    );
    await tester.tap(find.text('取消'));
    await settle(tester);

    // 删除写入失败：条目还在，提示说明删除没有完成。
    await selectAction(tester, '删除风格');
    await tester.tap(find.text('删除'));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('删除自定义风格没有完成'), findsOneWidget);
    expect(find.text('验收船长'), findsOneWidget, reason: '删除失败之后条目还在');
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义风格已经写入但启用失败时刷新清单并说明可以重新选择', (tester) async {
    await pumpEntry(tester);
    replacePersonaStore(configure: (store) => store.mergeFailsFrom = 2);
    await tapEntry(tester);

    await openImportDialog(tester);
    await fillNewPersona(tester);
    await tester.tap(find.text('保存并启用'));
    await settleFrames(tester, scope, rounds: 8);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.textContaining('启用自定义风格没有完成'), findsOneWidget);
    expect(find.textContaining('已保存，但尚未启用'), findsOneWidget);
    expect(find.textContaining('可以在列表里重新选择这条风格'), findsOneWidget);
    // 保存成功的那一条出现在刷新后的清单里，用户可以自己再点一次。
    expect(find.text('新风格'), findsOneWidget);
    expect(
      scope!.settings.personas.items.map((item) => item.id),
      contains('custom-1'),
    );
    expect(scope!.settings.personas.activeId, 'calm-teacher');
    await clearToasts(tester);
  });

  testWidgets('读不出来的设置行可以重置为内置人格，重置写入失败时说明原因', (tester) async {
    await pumpEntry(tester);
    replacePersonaStore(configure: (store) => store.withBrokenRow = true);
    await tapEntry(tester);

    expect(find.textContaining('1 条自定义人格设置读不出来'), findsOneWidget);
    expect(find.text('恢复内置风格'), findsOneWidget);

    (scope!.settings.personas.store as _FlakyPersonaStore).failDeletes = true;
    await tester.tap(find.text('恢复内置风格'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除并恢复'));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.textContaining('重置对话风格没有完成'), findsOneWidget);
    expect(find.textContaining('请重新打开面板核对'), findsOneWidget);
    expect(find.byType(forui.FToast), findsNothing);
    expect(find.text('操作详情'), findsNothing);
    expect(find.text('恢复内置风格'), findsOneWidget, reason: '失败之后入口仍留着');
    await clearToasts(tester);

    // 写入恢复之后重试：说明与入口一起收起，提示条说明已经恢复默认语气。
    (scope!.settings.personas.store as _FlakyPersonaStore).failDeletes = false;
    await tester.tap(find.text('恢复内置风格'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除并恢复'));
    await settleFrames(tester, scope, rounds: 8);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已恢复默认对话风格'), findsOneWidget);
    expect(find.textContaining('1 条自定义人格设置读不出来'), findsNothing);
    expect(find.text('恢复内置风格'), findsNothing);
    expect(scope!.settings.personas.problem, isNull);
    expect(scope!.settings.personas.activeId, isNull);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });
}

/// 打开风格面板的入口页：与“我的 / 设置”里的入口同一个函数。
class _StyleEntry extends StatelessWidget {
  const _StyleEntry();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: TextButton(
        onPressed: () => showPersonaStyleSheet(context),
        child: const Text('打开对话与学习风格'),
      ),
    ),
  );
}

/// 人格设置仓替身：读取照常转发，写入、删除与读取可以按用例设置失败。
///
/// 面板的失败分支只经 [PersonaStore] 触发，用替身比构造坏库更直接；读取失败与
/// 坏行都从 [read]/[readAll] 走同一条路径。
class _FlakyPersonaStore implements PersonaStore {
  _FlakyPersonaStore(this.inner);

  final PersonaStore inner;

  /// 读设置时抛错，用来走面板打开之前的读取失败。
  bool failReads = false;

  /// 从第几次 merge 起失败；为空时写入都成功。
  int? mergeFailsFrom;

  /// 删设置时抛错。
  bool failDeletes = false;

  /// 读取时多返回一行读不出来的设置行。
  bool withBrokenRow = false;

  int mergeCalls = 0;

  @override
  Future<Map<String, Object?>?> read(String key) async {
    if (failReads) throw StateError('测试注入：人格设置读取失败');
    return inner.read(key);
  }

  @override
  Future<Map<String, Map<String, Object?>?>> readAll(String prefix) async {
    if (failReads) throw StateError('测试注入：人格设置读取失败');
    final rows = <String, Map<String, Object?>?>{
      ...await inner.readAll(prefix),
    };
    if (withBrokenRow) rows['persona.item.broken'] = null;
    return rows;
  }

  @override
  Future<void> merge(String key, Map<String, Object?> value) async {
    mergeCalls++;
    final from = mergeFailsFrom;
    if (from != null && mergeCalls >= from) {
      throw StateError('测试注入：人格设置写入失败');
    }
    await inner.merge(key, value);
  }

  @override
  Future<void> delete(String key) async {
    if (failDeletes) throw StateError('测试注入：人格设置删除失败');
    await inner.delete(key);
  }
}
