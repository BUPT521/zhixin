// 记忆动作的残余边界：已删除与已过期记忆恢复时的“没有变化”和写入失败提示，
// 以及没有回执编号时只弹普通提示不带撤销按钮。

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/memory_service.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/features/memory_actions.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

class _EdgeMemoryService extends MemoryService {
  _EdgeMemoryService(MemoryService inner)
    : super(
        inner.repository,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
      );

  bool failRestore = false;
  bool noopRestore = false;
  bool failSave = false;
  bool noopSave = false;

  @override
  Future<WriteResult> restore(String id) async {
    if (failRestore) throw StateError('测试注入：恢复已删除记忆失败');
    if (noopRestore) {
      return const WriteResult.skipped('已经恢复过了');
    }
    return super.restore(id);
  }

  @override
  Future<WriteResult> save(
    Memory memory, {
    required String content,
    bool? isPinned,
    DateTime? validUntil,
  }) async {
    if (failSave) throw StateError('测试注入：延长有效期失败');
    if (noopSave) return const WriteResult.skipped();
    return super.save(
      memory,
      content: content,
      isPinned: isPinned,
      validUntil: validUntil,
    );
  }
}

void main() {
  registerWorkspaceTests();

  void replaceMemory(MemoryService memory) {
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

  testWidgets('恢复已删除与已过期记忆时覆盖无变化与写入失败说明', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 12, 17, 9));
    final fake = _EdgeMemoryService(scope!.memory.edit);
    replaceMemory(fake);
    final context = tester.element(find.byType(ZhixinBottomBar));

    final deletedMemory = Memory(
      id: 'mem-del',
      content: '已删记忆',
      deletedAt: DateTime(2026, 12, 10),
    );
    final expiredMemory = Memory(
      id: 'mem-exp',
      content: '过期记忆',
      validUntil: DateTime(2020, 1, 1),
    );

    // 已删除记忆：无变化与异常。
    fake.noopRestore = true;
    expect(await restoreMemory(context, deletedMemory), isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已经恢复过了'), findsOneWidget);
    await clearToasts(tester);

    fake
      ..noopRestore = false
      ..failRestore = true;
    expect(await restoreMemory(context, deletedMemory), isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('恢复这条记忆没有完成'), findsOneWidget);
    expect(find.textContaining('这条记忆仍是已删除状态'), findsOneWidget);
    await clearToasts(tester);

    // 已过期记忆：选定新日期后覆盖无变化与异常。
    fake
      ..failRestore = false
      ..noopSave = true;
    var expiredNoop = restoreMemory(context, expiredMemory);
    await settleFrames(tester, scope, rounds: 4);
    await tester.tap(find.text('确定'));
    expect(await expiredNoop, isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('这条记忆没有变化'), findsOneWidget);
    await clearToasts(tester);

    fake
      ..noopSave = false
      ..failSave = true;
    expiredNoop = restoreMemory(context, expiredMemory);
    await settleFrames(tester, scope, rounds: 4);
    await tester.tap(find.text('确定'));
    expect(await expiredNoop, isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('恢复这条记忆没有完成'), findsOneWidget);
    expect(find.textContaining('这条记忆仍是过期的状态'), findsOneWidget);
    await clearToasts(tester);

    // 回执编号为空时不附带撤销按钮。
    showMemoryReceipt(context, '已保存但不支持撤销', '');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已保存但不支持撤销'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(forui.FToast), matching: find.text('撤销')),
      findsNothing,
    );
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });
}
