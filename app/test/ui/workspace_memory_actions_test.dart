import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/memory_service.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/ui/features/memory_page.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 记忆页的新增、修改、删除与恢复：弹层的空正文与有效期，删除前的说明，
/// 提示条上的撤销，以及读取失败时的就地说明与重试。
void main() {
  registerWorkspaceTests();

  /// 推进到页面订阅回填、写入与提示都落定，但不清掉提示条。
  Future<void> waitForReceipt(WidgetTester tester) async {
    await settleFrames(tester, scope, rounds: 8);
    await tester.pump(const Duration(milliseconds: 200));
  }

  Future<void> pushMemoryPage(WidgetTester tester) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => const MemoryPage()));
    await settle(tester);
  }

  /// 直接写一行记忆：有效期与删除时间按调用方给的文本写进表里。
  Future<void> seedMemory(
    WidgetTester tester, {
    required String id,
    required String content,
    bool isPinned = false,
    String? validUntil,
    String? deletedAt,
  }) async {
    await tester.runAsync(() async {
      await insertRow(scope!.testing.db, 'memory', {
        'id': id,
        'content': content,
        'is_pinned': isPinned ? 1 : 0,
        'valid_until': validUntil,
        'created_at': '2026-11-10 09:00:00',
        'updated_at': '2026-11-10 09:00:00',
        'deleted_at': deletedAt,
      });
    });
    await settle(tester);
  }

  Finder undoButton() => find.widgetWithText(forui.FButton, '撤销');

  /// 标题栏上的“添加记忆”；空态卡里也有一枚带加号的按钮，这里只取标题栏那枚。
  Finder headerAdd() => find.descendant(
    of: find.byType(ZhixinHeader),
    matching: find.byIcon(FLucideIcons.plus),
  );

  String fieldText(WidgetTester tester) => tester
      .widget<EditableText>(find.byType(EditableText).first)
      .controller
      .text;

  testWidgets('新增记忆选日默认明天，跨过零点再保存会保留正文并要求重选', (tester) async {
    var now = DateTime(2026, 12, 31, 23, 59);
    await openApp(tester, size: const Size(390, 1600), clock: () => now);
    await pushMemoryPage(tester);
    await tester.tap(find.text('添加记忆'));
    await settle(tester);
    await tester.enterText(find.byType(EditableText).first, '先复习导数');
    await tester.tap(find.text('长期有效'));
    await settle(tester);
    await tester.tap(find.text('确定'));
    await settle(tester);
    expect(find.text('有效至 2027-01-01'), findsOneWidget);
    now = DateTime(2027, 1, 1);
    await tester.tap(find.text('保存'));
    await settle(tester);
    expect(find.text('有效期要晚于当前时间'), findsOneWidget);
    expect(find.text('先复习导数'), findsOneWidget);
    expect(
      await tester.runAsync(() => scope!.testing.memories.list()),
      isEmpty,
    );
    await tester.tap(find.text('有效至 2027-01-01'));
    await settle(tester);
    await tester.tap(find.text('确定'));
    await settle(tester);
    expect(find.text('有效期要晚于当前时间'), findsNothing);
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);
    final saved = await tester.runAsync(() => scope!.testing.memories.list());
    expect(saved!.single.validUntil!.toLocal(), DateTime(2027, 1, 2));
    await clearToasts(tester);
  });

  testWidgets('新增记忆先拒空正文，选好有效期后保存到置顶常驻并可撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await pushMemoryPage(tester);
    expect(find.text('还没有学习记忆'), findsOneWidget);

    // 空态卡上的“添加记忆”与标题栏那枚加号走同一个入口。
    await tester.tap(find.text('添加记忆'));
    await settle(tester);
    expect(find.text('记一条'), findsOneWidget);

    // 空正文不保存，问题写在内容字段下方。
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('先写一句要记住的内容再保存。'), findsOneWidget);
    expect(find.text('记一条'), findsOneWidget, reason: '校验不通过时弹层不关闭');

    // 超过 2000 字时也拒绝保存，并说明长内容怎么处理。
    await tester.enterText(find.byType(EditableText).first, '长' * 2001);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('一条记忆最多 2000 字，长内容请拆成几条。'), findsOneWidget);

    // 有效期默认长期有效；选一天之后回显日期，还能改回长期。
    await tester.tap(find.text('长期有效'));
    await settle(tester);
    expect(find.text('选择日期'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await settle(tester);
    expect(find.textContaining('有效至 '), findsOneWidget);
    await tester.tap(find.text('改回长期'));
    await settle(tester);
    expect(find.text('长期有效'), findsOneWidget);

    await tester.enterText(find.byType(EditableText).first, '先给提示，再看完整解答');
    await tester.tap(find.text('置顶为常驻记忆'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);

    expect(find.text('先给提示，再看完整解答'), findsOneWidget);
    expect(find.text('置顶常驻'), findsOneWidget);
    expect(find.text('置顶'), findsOneWidget);
    expect(find.text('已记下这条记忆'), findsOneWidget);
    expect(undoButton(), findsOneWidget);

    final added = await tester.runAsync(() => scope!.testing.memories.list());
    expect(added!.single.content, '先给提示，再看完整解答');
    expect(added.single.isPinned, isTrue);

    // 撤销这次新增：条目从列表里消失，页面回到空态。
    await tester.tap(undoButton());
    await waitForReceipt(tester);
    expect(find.text('还没有学习记忆'), findsOneWidget);
    expect(find.text('先给提示，再看完整解答'), findsNothing);
    await clearToasts(tester);
  });

  testWidgets('修改记忆预填原文，没有改动时只提示，改过之后写回', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await seedMemory(tester, id: 'memory-1', content: '先给提示，再看完整解答');
    await pushMemoryPage(tester);

    await tester.drag(find.text('先给提示，再看完整解答'), const Offset(-180, 0));
    await settle(tester);
    expect(find.text('删除这条记忆'), findsNothing);
    await tester.tap(find.text('先给提示，再看完整解答'));
    await settle(tester);
    expect(find.text('修改记忆'), findsOneWidget);
    expect(fieldText(tester), '先给提示，再看完整解答');

    // 没有改内容就保存：只提示没有变化，不形成提交，也没有撤销入口。
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);
    expect(find.text('这条记忆没有变化'), findsOneWidget);
    expect(undoButton(), findsNothing);
    await clearToasts(tester);

    await tester.longPress(find.text('先给提示，再看完整解答'));
    await settle(tester);
    await tester.tap(find.text('修改'));
    await settle(tester);
    await tester.enterText(find.byType(EditableText).first, '先给提示，再给完整解答');
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);

    expect(find.text('先给提示，再给完整解答'), findsOneWidget);
    expect(find.text('先给提示，再看完整解答'), findsNothing);
    expect(find.text('已修改这条记忆'), findsOneWidget);
    final updated = await tester.runAsync(
      () => scope!.testing.memories.byId('memory-1'),
    );
    expect(updated!.content, '先给提示，再给完整解答');
    await clearToasts(tester);
  });

  testWidgets('记忆在编辑中被更正，核对后可就地保存并撤销到最新版本', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    await seedMemory(tester, id: 'memory-edit', content: '先看例子');
    await pushMemoryPage(tester);
    await tester.tap(find.text('先看例子'));
    await settle(tester);
    await tester.enterText(find.byType(EditableText).first, '先自己推导');
    await tester.runAsync(
      () => scope!.testing.memories.updateContent(
        'memory-edit',
        content: '几何题先画图',
        isPinned: true,
      ),
    );
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);
    expect(find.text('最新记录：几何题先画图'), findsOneWidget);
    expect(fieldText(tester), '先自己推导');
    expect(undoButton(), findsNothing);
    await tester.enterText(find.byType(EditableText).first, '几何题先画图，再自己推导');
    await tester.tap(find.text('确认修改'));
    await waitForReceipt(tester);
    final current = await tester.runAsync(
      () => scope!.testing.memories.byId('memory-edit'),
    );
    expect(current!.content, '几何题先画图，再自己推导');
    expect(current.isPinned, isTrue);
    await tester.tap(undoButton());
    await waitForReceipt(tester);
    expect(find.text('几何题先画图'), findsOneWidget);
    expect(find.text('置顶常驻'), findsOneWidget);
    await clearToasts(tester);
  });

  testWidgets('修改记忆后立即返回，记忆页卸载后仍能通过提示条撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await seedMemory(tester, id: 'memory-1', content: '先给提示');
    await pushMemoryPage(tester);
    final page = tester.element(find.byType(MemoryPage));
    await tester.longPress(find.text('先给提示'));
    await settle(tester);
    await tester.tap(find.text('修改'));
    await settle(tester);
    await tester.enterText(find.byType(EditableText).first, '先给完整解答');
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);
    expect(find.text('已修改这条记忆'), findsOneWidget);
    final updated = await tester.runAsync(
      () => scope!.testing.memories.byId('memory-1'),
    );
    expect(updated!.content, '先给完整解答');

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settleFrames(tester, scope, rounds: 8);
    expect(page.mounted, isFalse);
    expect(undoButton(), findsOneWidget);
    await tester.tap(undoButton());
    await waitForReceipt(tester);
    expect(tester.takeException(), isNull);
    final restored = await tester.runAsync(
      () => scope!.testing.memories.byId('memory-1'),
    );
    expect(restored!.content, '先给提示');
    await clearToasts(tester);
  });

  testWidgets('确认删除期间另一处改了有效期，不删除刚更新的记忆', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    await seedMemory(tester, id: 'memory-delete', content: '本周先看例题');
    await pushMemoryPage(tester);
    await tester.longPress(find.text('本周先看例题'));
    await settle(tester);
    await tester.tap(find.text('删除'));
    await settle(tester);
    await tester.runAsync(
      () => scope!.testing.memories.updateContent(
        'memory-delete',
        content: '本周先看例题',
        validUntil: DateTime.utc(2030),
      ),
    );
    await tester.tap(find.widgetWithText(forui.FButton, '删除'));
    await waitForReceipt(tester);
    expect(find.textContaining('已在别处修改，未删除'), findsOneWidget);
    expect(find.text('本周先看例题'), findsOneWidget);
    expect(undoButton(), findsNothing);
    await clearToasts(tester);
  });

  testWidgets('删除记忆要先确认，确认之后可用提示条撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await seedMemory(tester, id: 'memory-1', content: '要删掉的记忆');
    await pushMemoryPage(tester);

    await tester.longPress(find.text('要删掉的记忆'));
    await settle(tester);
    await tester.tap(find.text('删除'));
    await settle(tester);
    expect(find.text('删除这条记忆'), findsOneWidget);
    expect(find.text('删除后，后续对话不再参考这条记忆。“要删掉的记忆”'), findsOneWidget);

    // 取消不删除。
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(find.text('要删掉的记忆'), findsOneWidget);

    await tester.longPress(find.text('要删掉的记忆'));
    await settle(tester);
    await tester.tap(find.text('删除'));
    await settle(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '删除'));
    await waitForReceipt(tester);

    expect(find.text('要删掉的记忆'), findsNothing);
    expect(find.text('已删除这条记忆'), findsOneWidget);

    await tester.tap(undoButton());
    await waitForReceipt(tester);
    expect(find.text('要删掉的记忆'), findsOneWidget);
    final restored = await tester.runAsync(
      () => scope!.testing.memories.byId('memory-1'),
    );
    expect(restored!.deleted, isFalse);
    await clearToasts(tester);
  });

  testWidgets('恢复过期记忆直接确认时，默认有效期晚于当前时间', (tester) async {
    final now = DateTime(2026, 12, 31, 9);
    await openApp(tester, size: const Size(390, 1600), clock: () => now);
    await seedMemory(
      tester,
      id: 'memory-old',
      content: '过期的困难记忆',
      validUntil: '2020-01-01T00:00:00.000Z',
    );
    await pushMemoryPage(tester);
    await tester.longPress(find.text('过期的困难记忆'));
    await settle(tester);
    await tester.tap(find.text('延长有效期'));
    await settle(tester);
    await tester.tap(find.text('确定'));
    await waitForReceipt(tester);

    expect(find.text('已过期'), findsNothing);
    expect(find.text('有效期：有效至 2027-01-01'), findsOneWidget);
    final restored = await tester.runAsync(
      () => scope!.testing.memories.byId('memory-old'),
    );
    expect(restored!.isValidAt(now), isTrue);
    await clearToasts(tester);
  });

  testWidgets('置顶记忆到期后立即退出常驻，单改正文不会重新启用', (tester) async {
    var now = DateTime.utc(2026, 12, 31, 23, 59);
    await openApp(tester, size: const Size(390, 1200), clock: () => now);
    await seedMemory(
      tester,
      id: 'memory-expiry',
      content: '考前优先例题',
      isPinned: true,
      validUntil: '2027-01-01T00:00:00.000Z',
    );
    await pushMemoryPage(tester);
    expect(find.text('置顶常驻'), findsOneWidget);
    now = DateTime.utc(2027);
    await tester.pump(const Duration(minutes: 1));
    await settle(tester);
    expect(find.text('置顶常驻'), findsNothing);
    expect(find.text('过期记忆'), findsOneWidget);
    expect(find.text('已过期'), findsOneWidget);
    await tester.tap(find.text('考前优先例题'));
    await settle(tester);
    expect(find.textContaining('搭子不会再参考'), findsOneWidget);
    await tester.enterText(find.byType(EditableText).first, '上次考前优先例题');
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);
    expect(find.text('过期记忆'), findsOneWidget);
    final visible = await tester.runAsync(
      () => scope!.testing.memories.activeForContext(now: now),
    );
    expect(visible, isEmpty);
    await clearToasts(tester);
  });

  testWidgets('过期记忆标出已过期，恢复时选定的有效期写回表里', (tester) async {
    await openApp(
      tester,
      size: const Size(390, 1600),
      clock: () => DateTime(2026, 12, 17, 9),
    );
    await seedMemory(
      tester,
      id: 'memory-old',
      content: '过期的困难记忆',
      validUntil: '2020-01-01T00:00:00.000Z',
    );
    await pushMemoryPage(tester);
    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('有效期：有效至 2020-01-01'), findsOneWidget);

    await tester.longPress(find.text('过期的困难记忆'));
    await settle(tester);
    await tester.tap(find.text('延长有效期'));
    await settle(tester);
    expect(find.text('选择日期'), findsOneWidget);

    // 从默认的明天改选到 12 月 20 日再确定。
    await tester.tap(find.text('20'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await waitForReceipt(tester);

    expect(find.text('已恢复这条记忆'), findsOneWidget);
    expect(find.text('有效期：有效至 2026-12-20'), findsOneWidget);
    expect(find.text('已过期'), findsNothing);
    final restored = await tester.runAsync(
      () => scope!.testing.memories.byId('memory-old'),
    );
    expect(restored!.isValidAt(DateTime(2026, 12, 17, 9)), isTrue);
    await clearToasts(tester);
  });

  testWidgets('记忆列表读取失败时就地说明，重试之后显示已经存下的条目', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await seedMemory(tester, id: 'memory-1', content: '已经存下的记忆');

    // 读取失败的替身：先让订阅报错，点重试之后恢复转发真实服务。
    final failing = _FlakyMemoryService(scope!.memory.edit);
    replaceMemoryService(failing);
    await pushMemoryPage(tester);

    expect(find.textContaining('读取记忆没有完成'), findsOneWidget);
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(find.text('已经存下的记忆'), findsNothing);

    failing.failReads = false;
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await settle(tester);
    expect(find.text('已经存下的记忆'), findsOneWidget);
    expect(find.textContaining('读取记忆没有完成'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('清空或改写记忆时立即撤下旧的相似条目，迟到的结果也不再显示', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    final service = _PendingSimilarService(scope!.memory.edit);
    replaceMemoryService(service);
    await pushMemoryPage(tester);
    await tester.tap(headerAdd());
    await settle(tester);

    final field = find.byType(EditableText).first;
    await tester.enterText(field, '数列极限');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(field, '');
    service.pending['数列极限']!.complete(const [
      Memory(id: 'old', content: '复习数列极限'),
    ]);
    await tester.pump();
    await tester.pump();
    expect(find.text('改这条'), findsNothing);

    await tester.enterText(field, '导数');
    await tester.pump(const Duration(milliseconds: 300));
    service.pending['导数']!.complete(const [
      Memory(id: 'current', content: '复习导数'),
    ]);
    await tester.pump();
    await tester.pump();
    expect(find.text('改这条'), findsOneWidget);
    await tester.enterText(field, '概率');
    await tester.pump();
    expect(find.text('改这条'), findsNothing);
    expect(service.pending.containsKey('概率'), isFalse);
    await tester.tap(find.text('取消'));
    await settle(tester);
  });

  testWidgets('输入相似内容时提示已有记忆，可以转去改那一条而不另外新增', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await seedMemory(tester, id: 'memory-1', content: '先给提示，再看完整解答');
    await pushMemoryPage(tester);

    await tester.tap(headerAdd());
    await settle(tester);
    await tester.enterText(find.byType(EditableText).first, '先给提示，再看完整解答吧');
    // 相似条目在输入停下 300 毫秒后才查，等防抖与读库都走完再看界面。
    await settleFrames(tester, scope, rounds: 12);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已有相似的记忆，可以改这一条：'), findsOneWidget);
    // 相似条目连同页面上的那一行都写同一个正文，这里只要提示与入口各一处。
    expect(find.text('先给提示，再看完整解答'), findsWidgets);
    expect(find.text('改这条'), findsOneWidget);

    // 点“改这条”关掉新增弹层，转到那条记忆的修改弹层，原正文已经填好。
    await tester.tap(find.text('改这条'));
    await settle(tester);
    expect(find.text('修改记忆'), findsOneWidget);
    expect(fieldText(tester), '先给提示，再看完整解答');

    await tester.tap(find.text('取消'));
    await settle(tester);
    final memories = await tester.runAsync(
      () => scope!.testing.memories.list(),
    );
    expect(memories, hasLength(1), reason: '没有另存一条相似的记忆');
    expect(memories!.single.content, '先给提示，再看完整解答');
    await clearToasts(tester);
  });

  testWidgets('保存记忆遇到并发修改时保留输入，不覆盖其他设备的新内容', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await seedMemory(tester, id: 'memory-1', content: '已有的记忆');
    await pushMemoryPage(tester);
    await tester.longPress(find.text('已有的记忆'));
    await settle(tester);
    await tester.tap(find.text('修改'));
    await settle(tester);
    await tester.enterText(find.byType(EditableText).first, '本机草稿');
    await tester.runAsync(
      () =>
          scope!.testing.memories.updateContent('memory-1', content: '同步的新内容'),
    );
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);
    expect(find.textContaining('已在别处修改'), findsOneWidget);
    expect(fieldText(tester), '本机草稿');
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(find.text('同步的新内容'), findsOneWidget);
  });

  testWidgets('新增、修改与删除写入失败时说明没有写进去，列表保持原样', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await seedMemory(tester, id: 'memory-1', content: '已有的记忆');
    // 读取照常，只有写入抛错：三条写入入口各走一次失败说明。
    replaceMemoryService(
      _FlakyMemoryService(scope!.memory.edit)..failReads = false,
    );
    await pushMemoryPage(tester);

    await tester.tap(headerAdd());
    await settle(tester);
    await tester.enterText(find.byType(EditableText).first, '新记忆');
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);
    expect(find.textContaining('保存这条记忆没有完成'), findsOneWidget);
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(fieldText(tester), '新记忆');
    await tester.tap(find.text('取消'));
    await settle(tester);
    await clearToasts(tester);
    expect(find.text('新记忆'), findsNothing);

    await tester.longPress(find.text('已有的记忆'));
    await settle(tester);
    await tester.tap(find.text('修改'));
    await settle(tester);
    await tester.enterText(find.byType(EditableText).first, '改过的记忆');
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);
    expect(find.textContaining('修改这条记忆没有完成'), findsOneWidget);
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(fieldText(tester), '改过的记忆');
    await tester.tap(find.text('取消'));
    await settle(tester);
    await clearToasts(tester);
    expect(find.text('已有的记忆'), findsOneWidget);

    await tester.longPress(find.text('已有的记忆'));
    await settle(tester);
    await tester.tap(find.text('删除'));
    await settle(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '删除'));
    await waitForReceipt(tester);
    expect(find.textContaining('删除这条记忆没有完成'), findsOneWidget);
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(find.text('已有的记忆'), findsOneWidget);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('置顶常驻超过六条时逐条成卡片，每条都有更多操作', (tester) async {
    await openApp(tester, size: const Size(390, 1800));
    await tester.runAsync(() async {
      for (var index = 1; index <= 7; index++) {
        await insertRow(scope!.testing.db, 'memory', {
          'id': 'memory-pinned-$index',
          'content': '置顶记忆 $index',
          'is_pinned': 1,
          'created_at': '2026-11-10 09:00:00',
          'updated_at': '2026-11-10 09:00:00',
        });
      }
    });
    await settle(tester);
    await pushMemoryPage(tester);

    expect(find.text('置顶常驻'), findsOneWidget);
    expect(find.byType(GroupCardSlice), findsNWidgets(7));
    expect(find.byType(ZhixinRowMenuButton), findsNWidgets(7));
    expect(find.text('置顶记忆 1'), findsOneWidget);
    expect(find.text('置顶记忆 7'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// 只替换记忆服务，其余服务保持原样。
void replaceMemoryService(MemoryService memory) {
  final current = scope!.services;
  scope!.testing.replaceServices(
    AppServices(
      chat: current.chat,
      study: current.study,
      library: current.library,
      memory: MemoryServices(edit: memory),
      settings: current.settings,
      data: current.data,
      account: current.account,
    ),
  );
}

class _PendingSimilarService extends MemoryService {
  _PendingSimilarService(MemoryService inner)
    : super(
        inner.repository,
        transactions: inner.transactions,
        runtime: inner.runtime,
      );

  final pending = <String, Completer<List<Memory>>>{};

  @override
  Future<List<Memory>> similar(String content, {int limit = 3}) {
    final result = Completer<List<Memory>>();
    pending[content] = result;
    return result.future;
  }
}

/// 记忆服务替身：订阅与查找可以按用例设置成报错，其余访问照常转发。
class _FlakyMemoryService extends MemoryService {
  _FlakyMemoryService(MemoryService inner)
    : super(
        inner.repository,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
      );

  bool failReads = true;

  /// 写入（新增、修改、删除、恢复）抛错，用来走各写入入口的失败说明。
  bool failWrites = true;

  @override
  Stream<List<Memory>> watchMemories() {
    if (failReads) {
      return Stream<List<Memory>>.error(StateError('测试注入：记忆读取失败'));
    }
    return super.watchMemories();
  }

  @override
  Future<WriteResult> add({
    required String content,
    bool isPinned = false,
    DateTime? validUntil,
  }) async {
    if (failWrites) throw StateError('测试注入：记忆写入失败');
    return super.add(
      content: content,
      isPinned: isPinned,
      validUntil: validUntil,
    );
  }

  @override
  Future<WriteResult> save(
    Memory memory, {
    required String content,
    bool? isPinned,
    DateTime? validUntil,
  }) async {
    if (failWrites) throw StateError('测试注入：记忆写入失败');
    return super.save(
      memory,
      content: content,
      isPinned: isPinned,
      validUntil: validUntil,
    );
  }

  @override
  Future<WriteResult> delete(Memory memory) async {
    if (failWrites) throw StateError('测试注入：记忆写入失败');
    return super.delete(memory);
  }

  @override
  Future<WriteResult> restore(String id) async {
    if (failWrites) throw StateError('测试注入：记忆写入失败');
    return super.restore(id);
  }
}
