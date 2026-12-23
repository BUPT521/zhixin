import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/memory_view.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/shared/buddy_flows.dart';
import 'package:zhixin/ui/shared/failure_feedback.dart';
import 'package:zhixin/ui/shared/undo_feedback.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 记忆卡片的三个动作与共用的失败说明：写入成功只提示，失败只更新页面提示，
/// 撤销按回执走；说明只从 failure_notice 取，保留状态与下一步拼在同一句里。
void main() {
  registerWorkspaceTests();

  setUp(useFakeSecureStorage);

  /// 一条已经撤销过的回执：撤销入口再点一次只回一句“已经撤销过了”，不再写一次
  /// 反向载荷。用例用它走到成功分支，不必先造一份完整的前后像。
  Future<String> revertedReceipt() async {
    final id = await scope!.testing.receipts.create(
      actionKind: 'create_goal',
      summary: '新建标签',
      undoPayloadJson: '{"version":2,"changes":[]}',
    );
    await scope!.testing.receipts.markReverted(id);
    return id;
  }

  Future<void> pumpHost(WidgetTester tester, _FlowProbe probe) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 900),
      home: _FlowHost(probe: probe),
    );
    await tester.pump();
  }

  testWidgets('记下成功后重读页面并给短提示，不记只收起卡片不给提示', (tester) async {
    final probe = _FlowProbe();
    await pumpHost(tester, probe);

    await tester.tap(find.text('记下这条记忆'));
    await waitFor(tester, find.text('已记下这条记忆'));

    expect(probe.notices, isEmpty, reason: '成功只走短提示');
    expect(probe.reloads, 1);
    await clearToasts(tester);

    await tester.tap(find.text('不记这条记忆'));
    await waitFor(tester, find.textContaining('收起次数：1'));
    expect(probe.reloads, 2);
    expect(probe.notices, isEmpty, reason: '收起没有写入，也不需要撤销');
    expect(find.byType(forui.FToast), findsNothing);
  });

  testWidgets('两个记忆动作失败时只更新页面提示，说明里写保留状态与下一步', (tester) async {
    final probe = _FlowProbe()..acceptFails = true;
    await pumpHost(tester, probe);

    await tester.tap(find.text('记下这条记忆'));
    await waitFor(tester, find.textContaining('保存这条记忆没有完成'));
    expect(probe.notices.single, '保存这条记忆没有完成，这条记忆仍在待确认。可以再点一次「记下」。');
    expect(probe.reloads, 0, reason: '没有写入就不重读');
    expect(find.text('已记下这条记忆'), findsNothing);
    expect(probe.kinds.single, 'now_memory_accept');

    probe.dismissFails = true;
    await tester.tap(find.text('不记这条记忆'));
    await waitFor(tester, find.textContaining('收起这条记忆没有完成'));
    expect(probe.notices.last, '收起这条记忆没有完成，记忆卡片还在页面上。可以再试一次。');
    expect(probe.kinds.last, 'now_memory_dismiss');
    expect(probe.reloads, 0, reason: '没有写成功就不重读');
  });

  testWidgets('撤销记忆按回执走，失败时说明这条记忆仍在页面上', (tester) async {
    final probe = _FlowProbe();
    await pumpHost(tester, probe);

    await tester.tap(find.text('撤销这条记忆'));
    await waitFor(tester, find.textContaining('这条操作的撤销记录已清理'));
    expect(probe.notices.single, '这条操作的撤销记录已清理，这条记忆仍在页面上。请查看当前内容后再编辑。');
    expect(probe.kinds.single, 'now_memory_undo');
    expect(probe.reloads, 0);

    probe.receiptId = await tester.runAsync(revertedReceipt);
    await tester.tap(find.text('撤销这条记忆'));
    await waitFor(tester, find.text('这次操作已经撤销过了'));
    expect(probe.reloads, 1, reason: '撤销成功之后重读页面');
    expect(probe.notices, hasLength(1), reason: '成功不再追加页面提示');
    await clearToasts(tester);
  });

  testWidgets('撤销一次提交成功后重读并回调，失败时提示原来的内容保持不变', (tester) async {
    final probe = _FlowProbe();
    await pumpHost(tester, probe);

    probe.receiptId = await tester.runAsync(revertedReceipt);
    await tester.tap(find.text('撤销这次操作'));
    await waitFor(tester, find.text('这次操作已经撤销过了'));
    expect(probe.undos, 1, reason: '撤销成功先关掉仍开着的面板');
    expect(probe.reloads, 1);

    await clearToasts(tester);
    probe.receiptId = 'missing-receipt';
    await tester.tap(find.text('撤销这次操作'));
    await waitFor(tester, find.textContaining('这条操作的撤销记录已清理，原来的内容保持不变'));
    expect(
      find.text('这条操作的撤销记录已清理，原来的内容保持不变。请查看当前内容后再编辑。'),
      findsOneWidget,
      reason: '失败说明落在短提示上',
    );
    expect(probe.undos, 1, reason: '失败时不回调');
    await clearToasts(tester);
  });

  testWidgets('失败说明写进诊断记录，已经给人看的原文只补保留状态与下一步，提示位有说明才清', (tester) async {
    final probe = _FlowProbe();
    await pumpHost(tester, probe);

    // 短提示：说明只上屏，诊断记录留排障用的异常原文。
    await tester.tap(find.text('保存失败'));
    await waitFor(tester, find.textContaining('保存设置没有完成'));
    expect(find.text('保存设置没有完成，已经保存的内容保持不变。'), findsOneWidget);
    final latest = scope!.crashLog.summary().latest;
    expect(latest?.kind, 'settings');
    expect(latest?.message, contains('写不进去'));
    await clearToasts(tester);

    // 失败原因已经是给人看的说明，不再套“某一步没有完成”；没有补充时只补句号。
    await tester.tap(find.text('说明失败原因'));
    await tester.pumpAndSettle();
    expect(find.text('备份文件读不出来，原来的数据保持不变。可以再试一次。'), findsOneWidget);

    await tester.tap(find.text('说明失败原因（没有补充）'));
    await tester.pumpAndSettle();
    expect(find.text('备份文件读不出来。'), findsOneWidget);

    // 只有空白的两句也不拼进说明。
    await tester.tap(find.text('说明失败原因（空白补充）'));
    await tester.pumpAndSettle();
    expect(probe.toasts.last, '备份文件读不出来。');

    // 提示位：有说明时才清，清完再点一次不出错。
    await tester.tap(find.text('设置说明'));
    await tester.pumpAndSettle();
    expect(find.text('上一份结果没有读出来'), findsOneWidget);
    await tester.tap(find.text('清掉说明'));
    await tester.pumpAndSettle();
    expect(find.text('上一份结果没有读出来'), findsNothing);
    expect(find.text('现在没有说明'), findsOneWidget);
    await tester.tap(find.text('清掉说明'));
    await tester.pumpAndSettle();
    expect(find.text('现在没有说明'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// 一次流程里要看的几处结果：页面提示、重读次数、撤销回调与诊断记录类型。
class _FlowProbe {
  final List<String> notices = [];
  final List<String> kinds = [];
  final List<String> toasts = [];
  int reloads = 0;
  int undos = 0;
  int dismisses = 0;
  String? receiptId;
  bool acceptFails = false;
  bool dismissFails = false;

  Future<void> reload() async {
    reloads++;
  }
}

/// 记忆卡片与失败说明的宿主：每个按钮走一条流程，结果依次写在页面上。
class _FlowHost extends StatefulWidget {
  const _FlowHost({required this.probe});

  final _FlowProbe probe;

  @override
  State<_FlowHost> createState() => _FlowHostState();
}

class _FlowHostState extends State<_FlowHost> {
  _FlowProbe get probe => widget.probe;

  /// 说明只算一次、只拿一句文字：结果写进页面上的一段文字，不再弹提示。
  String? _described;

  /// 记下一条说明，并追加这条流程的诊断类型。
  void _show(String notice, String kind) {
    probe.notices.add(notice);
    probe.kinds.add(kind);
    setState(() {});
  }

  void _describe(
    BuildContext context,
    FailureReason reason, {
    String? kept,
    String? next,
  }) {
    final message = describeFailureReason(
      context,
      reason,
      kind: 'settings',
      kept: kept,
      next: next,
    );
    probe.toasts.add(message);
    setState(() => _described = message);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        Text('收起次数：${probe.dismisses}'),
        Text(probe.notices.isEmpty ? '没有页面提示' : probe.notices.last),
        if (_described case final described?) Text(described),
        forui.FButton(
          onPress: () => acceptMemoryCard(
            context: context,
            accept: () async {
              if (probe.acceptFails) throw StateError('写不进去');
              return const AcceptedMemory(applied: true);
            },
            reload: probe.reload,
            scope: 'now',
            showNotice: (notice) => _show(notice, 'now_memory_accept'),
          ),
          child: const Text('记下这条记忆'),
        ),
        forui.FButton(
          onPress: () => dismissMemoryCard(
            context: context,
            dismiss: () async {
              if (probe.dismissFails) throw StateError('收不起来');
              probe.dismisses++;
              setState(() {});
            },
            reload: probe.reload,
            scope: 'now',
            showNotice: (notice) => _show(notice, 'now_memory_dismiss'),
          ),
          child: const Text('不记这条记忆'),
        ),
        forui.FButton(
          onPress: () => undoMemoryCard(
            context: context,
            receiptId: probe.receiptId ?? 'missing-receipt',
            reload: probe.reload,
            scope: 'now',
            showNotice: (notice) => _show(notice, 'now_memory_undo'),
          ),
          child: const Text('撤销这条记忆'),
        ),
        forui.FButton(
          onPress: () => undoCommitWithFeedback(
            context,
            probe.receiptId ?? 'missing-receipt',
            reload: probe.reload,
            onUndone: () => probe.undos++,
          ),
          child: const Text('撤销这次操作'),
        ),
        forui.FButton(
          onPress: () => showFailureToast(
            context,
            StateError('写不进去'),
            StackTrace.current,
            action: '保存设置',
            kind: 'settings',
            kept: '已经保存的内容保持不变',
          ),
          child: const Text('保存失败'),
        ),
        forui.FButton(
          onPress: () => _describe(
            context,
            const FailureReason('备份文件读不出来。'),
            kept: '原来的数据保持不变',
            next: retryNext,
          ),
          child: const Text('说明失败原因'),
        ),
        forui.FButton(
          onPress: () => _describe(context, const FailureReason('备份文件读不出来。')),
          child: const Text('说明失败原因（没有补充）'),
        ),
        forui.FButton(
          onPress: () => _describe(
            context,
            const FailureReason('备份文件读不出来。'),
            kept: '   ',
            next: '  ',
          ),
          child: const Text('说明失败原因（空白补充）'),
        ),
        const _NoticeProbe(),
      ],
    ),
  );
}

/// 页面上的提示位：有说明时才清，清完回到一句话。
class _NoticeProbe extends StatefulWidget {
  const _NoticeProbe();

  @override
  State<_NoticeProbe> createState() => _NoticeProbeState();
}

class _NoticeProbeState extends State<_NoticeProbe> with FailureReporting {
  String? _notice;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text(_notice ?? '现在没有说明'),
      forui.FButton(
        onPress: () => setState(() => _notice = '上一份结果没有读出来'),
        child: const Text('设置说明'),
      ),
      forui.FButton(
        onPress: () => clearNotice(_notice, () => _notice = null),
        child: const Text('清掉说明'),
      ),
    ],
  );
}
