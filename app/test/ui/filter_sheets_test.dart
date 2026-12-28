import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Material;
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_sheet_options.dart';
import 'package:zhixin/ui/features/memory_filter_sheet.dart';
import 'package:zhixin/ui/features/records_filter_sheet.dart';
import 'package:zhixin/ui/features/records_search_filter_sheet.dart';

import '../support/ui_harness.dart';

/// 三张筛选面板：学习库列表筛掌握度、标签与到期，记录查找筛范围，记忆查找筛
/// 置顶与删除状态。选中一项立即生效并收面板，已经筛过时标题右侧出现“清除”。
void main() {
  Finder option(Key key) => find.byKey(key);

  /// 面板里某个选项当前是否画着选中状态（行尾对勾与浅色底都由它决定）。
  bool selected(WidgetTester tester, Key key) =>
      tester.widget<ZhixinSheetOption>(option(key)).selected;

  Widget host(String label, Future<void> Function(BuildContext context) open) =>
      pageHost(
        Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => unawaited(open(context)),
              child: Text(label),
            ),
          ),
        ),
        scaffold: true,
      );

  /// 按手机竖屏尺寸核对选项与筛选结果。
  Future<void> pumpHost(
    WidgetTester tester,
    String label,
    Future<void> Function(BuildContext context) open,
  ) async {
    tester.view.physicalSize = const Size(420, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(host(label, open));
  }

  group('学习库掌握度面板', () {
    testWidgets('掌握度筛选区分全部、未评价与四档判断，选一项交回并收起', (tester) async {
      QuestionMastery? picked;
      var calls = 0;
      await pumpHost(tester, '掌握度', (context) async {
        await showRecordsMasterySheet(
          context,
          selected: null,
          onSelected: (value) {
            picked = value;
            calls++;
          },
        );
      });

      await tester.tap(find.text('掌握度'));
      await tester.pumpAndSettle();
      expect(find.text('全部掌握度'), findsOneWidget);
      expect(find.text('未评价'), findsOneWidget);
      expect(tester.getSize(find.byType(BottomSheet)).height, lessThan(550));
      expect(
        selected(tester, const ValueKey('records-filter-mastery-all')),
        isTrue,
      );
      expect(
        selected(tester, const ValueKey('records-filter-mastery-mastered')),
        isFalse,
      );

      await tester.tap(option(const ValueKey('records-filter-mastery-vague')));
      await tester.pumpAndSettle();
      expect(picked, QuestionMastery.vague);
      expect(calls, 1);
      expect(find.text('全部掌握度'), findsNothing, reason: '选完立即收起面板');
    });

    testWidgets('筛选用面板选“全部掌握度”交出空值，清除已有筛选', (tester) async {
      QuestionMastery? picked = QuestionMastery.basic;
      await pumpHost(tester, '掌握度', (context) async {
        await showRecordsMasterySheet(
          context,
          selected: QuestionMastery.basic,
          onSelected: (value) => picked = value,
        );
      });

      await tester.tap(find.text('掌握度'));
      await tester.pumpAndSettle();
      expect(
        selected(tester, const ValueKey('records-filter-mastery-basic')),
        isTrue,
      );
      await tester.tap(option(const ValueKey('records-filter-mastery-all')));
      await tester.pumpAndSettle();
      expect(picked, isNull);
    });

    testWidgets('调整掌握度时没有“全部”一行，标题换成调整说法', (tester) async {
      QuestionMastery? picked;
      await pumpHost(tester, '调整', (context) async {
        await showRecordsMasterySheet(
          context,
          selected: QuestionMastery.unmastered,
          editing: true,
          onSelected: (value) => picked = value,
        );
      });

      await tester.tap(find.text('调整'));
      await tester.pumpAndSettle();
      expect(find.text('调整掌握度'), findsOneWidget);
      expect(find.text('已掌握的题目不再自动复习。'), findsOneWidget);
      expect(find.text('全部掌握度'), findsNothing);
      expect(find.text('清除掌握度'), findsOneWidget);
      expect(
        selected(tester, const ValueKey('records-filter-mastery-unmastered')),
        isTrue,
      );

      await tester.tap(
        option(const ValueKey('records-filter-mastery-mastered')),
      );
      await tester.pumpAndSettle();
      expect(picked, QuestionMastery.mastered);
    });
  });

  group('学习库标签面板', () {
    testWidgets('标签面板列出全部标签与各标签名，选一个标签交回', (tester) async {
      String? picked;
      await pumpHost(tester, '标签', (context) async {
        await showRecordsTagSheet(
          context,
          tags: const ['极限', '概率论'],
          selected: null,
          onSelected: (value) => picked = value,
        );
      });

      await tester.tap(find.text('标签'));
      await tester.pumpAndSettle();
      expect(
        selected(tester, const ValueKey('records-filter-tag-all')),
        isTrue,
      );
      expect(find.text('极限'), findsOneWidget);
      expect(find.text('概率论'), findsOneWidget);

      await tester.tap(option(const ValueKey('records-filter-tag-概率论')));
      await tester.pumpAndSettle();
      expect(picked, '概率论');
    });

    testWidgets('标签面板选“全部标签”交出空值', (tester) async {
      String? picked = '极限';
      await pumpHost(tester, '标签', (context) async {
        await showRecordsTagSheet(
          context,
          tags: const ['极限'],
          selected: '极限',
          onSelected: (value) => picked = value,
        );
      });

      await tester.tap(find.text('标签'));
      await tester.pumpAndSettle();
      expect(selected(tester, const ValueKey('records-filter-tag-极限')), isTrue);
      await tester.tap(option(const ValueKey('records-filter-tag-all')));
      await tester.pumpAndSettle();
      expect(picked, isNull);
    });
  });

  group('学习库到期面板', () {
    testWidgets('到期面板默认不限日期，可单独筛选未安排复习的题目', (tester) async {
      RecordsDueFilter? picked;
      await pumpHost(tester, '到期', (context) async {
        await showRecordsDueSheet(
          context,
          selected: null,
          onSelected: (value) => picked = value,
        );
      });

      await tester.tap(find.text('到期'));
      await tester.pumpAndSettle();
      expect(find.text('不限日期'), findsOneWidget);
      for (final label in const ['已到期', '今天', '三天内', '未安排复习']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(
        selected(tester, const ValueKey('records-filter-due-all')),
        isTrue,
      );

      await tester.tap(
        option(const ValueKey('records-filter-due-unscheduled')),
      );
      await tester.pumpAndSettle();
      expect(picked, RecordsDueFilter.unscheduled);
    });

    testWidgets('到期面板选“不限日期”清除日期条件', (tester) async {
      RecordsDueFilter? picked = RecordsDueFilter.today;
      await pumpHost(tester, '到期', (context) async {
        await showRecordsDueSheet(
          context,
          selected: RecordsDueFilter.today,
          onSelected: (value) => picked = value,
        );
      });

      await tester.tap(find.text('到期'));
      await tester.pumpAndSettle();
      expect(
        selected(tester, const ValueKey('records-filter-due-today')),
        isTrue,
      );
      await tester.tap(option(const ValueKey('records-filter-due-all')));
      await tester.pumpAndSettle();
      expect(picked, isNull);
    });
  });

  group('记录查找范围面板', () {
    testWidgets('材料较多时只排版屏内选项，按文件名找到同名讲义，清空查找仍可按标签选', (tester) async {
      EvidenceScope? picked;
      final materials = [
        for (var i = 0; i < 300; i++)
          Material(id: 'm$i', title: '随堂讲义', sourceFileName: 'Unit-$i.pdf'),
      ];
      await pumpHost(tester, '筛选记录', (context) async {
        await showRecordsSearchFilterSheet(
          context,
          loadOptions: () async =>
              (const [Tag(id: 'g1', title: '概率论期末')], materials),
          scope: const EvidenceScope.userGoal('g1'),
          onSelected: (choice) => picked = choice.scope,
        );
      });
      await tester.tap(find.text('筛选记录'));
      await tester.pumpAndSettle();
      const last = ValueKey('records-search-filter-material-m299');
      expect(option(last), findsNothing);
      expect(find.byType(ZhixinSheetOption).evaluate().length, lessThan(40));

      final field = find.byType(EditableText);
      await tester.enterText(field, '  unit-299  ');
      await tester.pumpAndSettle();
      expect(find.text('随堂讲义'), findsOneWidget);
      expect(find.textContaining('Unit-299.pdf'), findsOneWidget);
      expect(find.text('概率论期末'), findsNothing);
      await tester.tap(option(last));
      await tester.pumpAndSettle();
      expect(picked?.materialId, 'm299');
      picked = null;

      await tester.tap(find.text('筛选记录'));
      await tester.pumpAndSettle();
      await tester.enterText(field, '未导入的讲义');
      await tester.pumpAndSettle();
      expect(find.text('没有找到相符的标签或材料'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('records-search-filter-query-clear')),
      );
      await tester.pumpAndSettle();
      expect(picked, isNull);
      expect(
        selected(tester, const ValueKey('records-search-filter-goal-g1')),
        isTrue,
      );
      await tester.enterText(field, '期末');
      await tester.pumpAndSettle();
      expect(find.text('随堂讲义'), findsNothing);
      await tester.tap(find.text('概率论期末'));
      await tester.pumpAndSettle();
      expect(picked?.goalId, 'g1');
    });

    testWidgets('选项延迟时仍能看见当前范围，读不到可重试，重试不代用户更改范围', (tester) async {
      EvidenceScope? picked;
      final loading = Completer<(List<Tag>, List<Material>)>();
      var reads = 0;
      await pumpHost(tester, '筛选记录', (context) async {
        await showRecordsSearchFilterSheet(
          context,
          loadOptions: () async {
            reads++;
            if (reads == 1) return loading.future;
            return (const [Tag(id: 'g1', title: '概率论')], const <Material>[]);
          },
          scope: const EvidenceScope.userGoal('g1'),
          onSelected: (choice) => picked = choice.scope,
        );
      });
      await tester.tap(find.text('筛选记录'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('清除'), findsOneWidget);
      expect(find.text('本机全部记录'), findsOneWidget);
      loading.completeError(StateError('读取未完成'));
      await tester.pumpAndSettle();
      expect(find.text('暂时无法读取标签和材料'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(reads, 2);
      expect(
        selected(tester, const ValueKey('records-search-filter-goal-g1')),
        isTrue,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(picked, isNull);
    });

    testWidgets('未筛过时没有清除，选一个标签就按标签查', (tester) async {
      EvidenceScope? picked;
      await pumpHost(tester, '筛选记录', (context) async {
        await showRecordsSearchFilterSheet(
          context,
          loadOptions: () async => (
            const [Tag(id: 'g1', title: '概率论期末')],
            const [Material(id: 'm1', title: '线性代数讲义')],
          ),
          scope: const EvidenceScope.userAll(),
          onSelected: (choice) => picked = choice.scope,
        );
      });

      await tester.tap(find.text('筛选记录'));
      await tester.pumpAndSettle();
      expect(find.text('仅作用于本次查找'), findsNothing);
      expect(find.text('清除'), findsNothing);
      expect(
        selected(tester, const ValueKey('records-search-filter-scope-all')),
        isTrue,
      );
      expect(find.text('查找范围'), findsOneWidget);

      await tester.tap(option(const ValueKey('records-search-filter-goal-g1')));
      await tester.pumpAndSettle();
      expect(picked?.kind, EvidenceScopeKind.goal);
      expect(picked?.goalId, 'g1');
    });

    testWidgets('已筛过时给出清除，按材料筛选并保留材料编号', (tester) async {
      EvidenceScope? picked;
      await pumpHost(tester, '筛选记录', (context) async {
        await showRecordsSearchFilterSheet(
          context,
          loadOptions: () async =>
              (const <Tag>[], const [Material(id: 'm1', title: '线性代数讲义')]),
          scope: const EvidenceScope.userGoal('g1'),
          onSelected: (choice) => picked = choice.scope,
        );
      });

      await tester.tap(find.text('筛选记录'));
      await tester.pumpAndSettle();
      expect(find.text('清除'), findsOneWidget);
      expect(find.text('标签'), findsNothing, reason: '没有标签时不摆这一组');

      await tester.tap(
        option(const ValueKey('records-search-filter-material-m1')),
      );
      await tester.pumpAndSettle();
      expect(picked?.kind, EvidenceScopeKind.material);
      expect(picked?.materialId, 'm1');
    });

    testWidgets('已筛过时点清除回到本机全部记录', (tester) async {
      EvidenceScope? picked;
      await pumpHost(tester, '筛选记录', (context) async {
        await showRecordsSearchFilterSheet(
          context,
          loadOptions: () async =>
              (const [Tag(id: 'g1', title: '概率论期末')], const <Material>[]),
          scope: const EvidenceScope.userMaterial('m1'),
          onSelected: (choice) => picked = choice.scope,
        );
      });

      await tester.tap(find.text('筛选记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除'));
      await tester.pumpAndSettle();
      expect(picked?.kind, EvidenceScopeKind.all);
      expect(find.text('查找范围'), findsNothing, reason: '清除之后面板已经收起');
    });
  });

  group('记忆筛选面板', () {
    testWidgets('置顶与删除状态两组选项分别生效并以组合交回', (tester) async {
      MemoryFilterChoice? picked;
      Future<void> open() => tester.tap(find.text('筛选记忆'));
      await pumpHost(tester, '筛选记忆', (context) async {
        await showMemoryFilterSheet(
          context,
          onlyPinned: false,
          onlyDeleted: false,
          onSelected: (choice) => picked = choice,
        );
      });

      await open();
      await tester.pumpAndSettle();
      expect(
        selected(tester, const ValueKey('memory-filter-pinned-all')),
        isTrue,
      );
      expect(
        selected(tester, const ValueKey('memory-filter-status-active')),
        isTrue,
      );
      expect(find.text('清除'), findsNothing);

      await tester.tap(option(const ValueKey('memory-filter-pinned-only')));
      await tester.pumpAndSettle();
      expect(picked, (onlyPinned: true, onlyDeleted: false));

      await open();
      await tester.pumpAndSettle();
      // 已经只列置顶时点“全部记忆”把这一项关掉；删除状态保持原样。
      await tester.tap(option(const ValueKey('memory-filter-pinned-all')));
      await tester.pumpAndSettle();
      expect(picked, (onlyPinned: false, onlyDeleted: false));

      await open();
      await tester.pumpAndSettle();
      await tester.tap(option(const ValueKey('memory-filter-status-deleted')));
      await tester.pumpAndSettle();
      expect(picked, (onlyPinned: false, onlyDeleted: true));

      await open();
      await tester.pumpAndSettle();
      // 已经切到“已删除”时点“有效与已过期”回到默认状态，置顶条件不受影响。
      await tester.tap(option(const ValueKey('memory-filter-status-active')));
      await tester.pumpAndSettle();
      expect(picked, (onlyPinned: false, onlyDeleted: false));
    });

    testWidgets('已筛过时给出清除，清除交回两组都关掉', (tester) async {
      MemoryFilterChoice? picked;
      await pumpHost(tester, '筛选记忆', (context) async {
        await showMemoryFilterSheet(
          context,
          onlyPinned: true,
          onlyDeleted: true,
          onSelected: (choice) => picked = choice,
        );
      });

      await tester.tap(find.text('筛选记忆'));
      await tester.pumpAndSettle();
      expect(
        selected(tester, const ValueKey('memory-filter-pinned-only')),
        isTrue,
      );
      expect(
        selected(tester, const ValueKey('memory-filter-status-deleted')),
        isTrue,
      );
      await tester.tap(find.text('清除'));
      await tester.pumpAndSettle();
      expect(picked, (onlyPinned: false, onlyDeleted: false));
      expect(find.text('常驻筛选'), findsNothing);
    });
  });
}
