import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/features/discussion_source.dart';
import 'package:zhixin/ui/features/home_shell.dart';

import 'workspace_support.dart';

/// 讨论页“查看原文”的来源弹窗：由视图读取第一页并负责弹窗与失败说明。
void main() {
  registerWorkspaceTests();

  testWidgets('来源弹窗读到空页时仍打开，并给出打开完整材料的出口', (tester) async {
    await openApp(tester);
    final materialId = await tester.runAsync(
      () => scope!.library.material.create(
        title: '空讲义',
        kind: MaterialSourceKind.text,
      ),
    );
    final current = ConversationRecord(
      id: 'conv-source',
      materialId: materialId,
      materialTitle: '空讲义',
    );
    final context = tester.element(find.byType(HomeShell));

    await tester.runAsync(() async {
      unawaited(showDiscussionSourceSheet(context, current));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();

    expect(find.text('空讲义'), findsWidgets);
    expect(find.text('当前页还没有原文'), findsOneWidget);
    expect(find.text('打开完整材料'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有关联材料时不打开来源弹窗，也不写入任何内容', (tester) async {
    await openApp(tester);
    final context = tester.element(find.byType(HomeShell));
    await tester.runAsync(
      () => showDiscussionSourceSheet(
        context,
        const ConversationRecord(id: 'conv-no-material'),
      ),
    );
    await tester.pump();

    expect(find.text('当前页还没有原文'), findsNothing);
    expect(find.text('打开完整材料'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('读取原文失败时给出保留状态与重新打开一次的说明', (tester) async {
    await openApp(tester);
    final materialId = await tester.runAsync(
      () => scope!.library.material.create(
        title: '概率论讲义',
        kind: MaterialSourceKind.text,
      ),
    );
    final current = ConversationRecord(
      id: 'conv-source',
      materialId: materialId,
      materialTitle: '概率论讲义',
    );
    final services = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: services.chat,
        study: services.study,
        library: LibraryServices(
          material: _FailingMaterialService(services.library.material),
          search: services.library.search,
          searchIndexFactory: services.library.searchIndexFactory,
        ),
        memory: services.memory,
        settings: services.settings,
        data: services.data,
        account: services.account,
      ),
    );
    final context = tester.element(find.byType(HomeShell));

    await tester.runAsync(() async {
      unawaited(showDiscussionSourceSheet(context, current));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pump();

    expect(
      find.textContaining('读取材料原文没有完成'),
      findsOneWidget,
      reason: '视图把读取失败写进短提示，不留给框架',
    );
    expect(find.text('当前页还没有原文'), findsNothing, reason: '读取失败不等于空页');
    expect(tester.takeException(), isNull);
  });
}

/// 材料原文读取抛错，其余材料操作照常转发。
class _FailingMaterialService extends MaterialService {
  _FailingMaterialService(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  @override
  Future<MaterialPage?> page(String materialId, int pageNo) async =>
      throw StateError('测试注入：材料原文读取失败');
}
