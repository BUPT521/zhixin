import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/pdf_import.dart';
import 'package:zhixin/application/pptx_import.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/study.dart' show Tag;
import 'package:zhixin/domain/rules/content_identity.dart';
import 'package:zhixin/domain/rules/read_visibility.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/features/materials_list.dart';
import 'package:zhixin/ui/features/material_save_as.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/plan_rows.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/app_settle.dart';
import '../support/docx_fixture.dart';
import '../support/pptx_fixture.dart';
import '../support/restore_helpers.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 学习库“材料”页签、材料共享辅助函数与进度行布局测试。
void main() {
  registerWorkspaceTests();

  late FilePickerPlatform previousFilePicker;
  setUp(() => previousFilePicker = FilePickerPlatform.instance);
  tearDown(() => FilePickerPlatform.instance = previousFilePicker);

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  Future<void> pumpUntilGone(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isEmpty) return;
    }
    fail('等待界面消失超时：$finder');
  }

  Future<void> finishTransition(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  Future<void> waitForDone(WidgetTester tester, Future<void> future) async {
    var done = false;
    unawaited(future.whenComplete(() => done = true));
    for (var round = 0; round < 200 && !done; round++) {
      await tester.pump(const Duration(milliseconds: 50));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
    expect(done, isTrue, reason: '等待异步操作完成超时');
    await future;
  }

  Future<void> openMaterialsTab(WidgetTester tester) async {
    await tester.tap(find.text(tabLearning).last);
    await finishTransition(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await finishTransition(tester);
  }

  group('共享材料辅助函数与导入对话框', () {
    testWidgets('口述续录取消保留首段，追加一段后可改存为材料', (tester) async {
      await openApp(tester, size: const Size(390, 1100));
      final service = scope!.library.material;
      final dialog = showZhixinDialog<ImportedMaterial>(
        context: tester.element(find.byType(Navigator).first),
        builder: (_) =>
            const ImportMaterialDialog(goals: [], voiceText: '第一段。'),
      );
      await finishTransition(tester);
      await tester.tap(find.text('再录一段'));
      await finishTransition(tester);
      expect(find.text('开始录音'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await finishTransition(tester);
      final form = find.byType(forui.FDialog);
      final fields = find.descendant(of: form, matching: editableFields());
      expect(tester.widget<EditableText>(fields.first).controller.text, '第一段。');
      await tester.tap(find.text('再录一段'));
      await finishTransition(tester);
      Navigator.of(tester.element(find.text('开始录音'))).pop('第二段。');
      await finishTransition(tester);
      expect(
        tester.widget<EditableText>(fields.first).controller.text,
        '第一段。\n\n第二段。',
      );
      await tester.enterText(fields.last, '');
      await tester.tap(find.descendant(of: form, matching: find.text('笔记')));
      await finishTransition(tester);
      await tester.tap(find.text('材料').last);
      await finishTransition(tester);
      await tester.tap(find.text('保存'));
      await pumpUntilGone(tester, find.byType(ImportMaterialDialog));
      final saved = (await dialog)!;
      expect(saved.kind, MaterialSourceKind.text);
      expect(
        (await tester.runAsync(() => service.list()))!.single.title,
        '第一段。',
      );
      final pages = (await tester.runAsync(() => service.pages(saved.id)))!;
      expect(pages.single.content, '第一段。\n\n第二段。');
    });

    testWidgets('语音转录用首句作标题，退出时可继续编辑，确认后保存笔记', (tester) async {
      await openApp(tester, size: const Size(390, 1000));
      final service = scope!.library.material;
      final dialog = showZhixinDialog<ImportedMaterial>(
        context: tester.element(find.byType(Navigator).first),
        builder: (_) =>
            const ImportMaterialDialog(goals: [], voiceText: '对称矩阵。所有特征值都是实数。'),
      );
      await finishTransition(tester);
      final fields = find.descendant(
        of: find.byType(forui.FDialog),
        matching: editableFields(),
      );
      expect(fields, findsNWidgets(2));
      expect(tester.widget<EditableText>(fields.last).controller.text, '对称矩阵');
      expect(find.text('再录一段'), findsOneWidget);
      await tester.enterText(fields.first, '实对称矩阵的特征值都是实数。');
      await tester.binding.handlePopRoute();
      await finishTransition(tester);
      expect(find.text('放弃记录'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await finishTransition(tester);
      expect(await tester.runAsync(() => service.list()), isEmpty);
      expect(
        tester.widget<EditableText>(fields.first).controller.text,
        '实对称矩阵的特征值都是实数。',
      );
      await tester.tap(find.text('保存'));
      await pumpUntilGone(tester, find.byType(ImportMaterialDialog));
      final saved = await dialog;
      expect(saved?.kind, MaterialSourceKind.manual);
      final materials = await tester.runAsync(() => service.list());
      expect(materials!.single.title, '对称矩阵');
    });

    testWidgets('粘贴保留预选标签，非法页码不写入，失败后可原样重试', (tester) async {
      await openApp(tester, size: const Size(390, 1400));
      final goalId = (await tester.runAsync(
        () => scope!.testing.tasks.createGoal(title: '线性代数'),
      ))!;
      final service = scope!.library.material;
      final dialog = showZhixinDialog<ImportedMaterial>(
        context: tester.element(find.byType(Navigator).first),
        builder: (_) => ImportMaterialDialog(
          goals: [(id: goalId, title: '线性代数', active: true)],
          initialGoalId: goalId,
        ),
      );
      await finishTransition(tester);
      await tester.tap(find.text('保存'));
      await finishTransition(tester);
      expect(find.text('请填写材料名称。'), findsNothing);
      expect(find.text('请粘贴页面原文。'), findsOneWidget);

      final fields = find.descendant(
        of: find.byType(forui.FDialog),
        matching: editableFields(),
      );
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.first, '矩阵特征值的定义与求法。');
      await tester.enterText(fields.at(1), '特征值讲义');
      await tester.tap(find.byKey(const ValueKey('paste-options')));
      await finishTransition(tester);
      expect(fields, findsNWidgets(5));
      await tester.enterText(fields.at(4), '特征值');
      for (final value in ['', '0', '-1', '1.5', '0x8', 'abc']) {
        await tester.enterText(fields.at(3), value);
        await tester.tap(find.text('保存'));
        await finishTransition(tester);
        expect(find.textContaining('从 1 开始'), findsOneWidget, reason: value);
        expect(find.byType(forui.FDialog), findsOneWidget);
      }
      expect(await tester.runAsync(() => service.list()), isEmpty);

      await tester.enterText(fields.at(3), '8');
      _replaceLibrary(material: _FailingMaterialWrites(service));
      await tester.tap(find.text('保存'));
      await finishTransition(tester);
      expect(find.textContaining('导入材料没有完成'), findsOneWidget);
      expect(find.textContaining('内部异常详情'), findsNothing);
      expect(tester.widget<EditableText>(fields.at(3)).controller.text, '8');
      expect(
        tester.widget<EditableText>(fields.first).controller.text,
        '矩阵特征值的定义与求法。',
      );
      expect(await tester.runAsync(() => service.list()), isEmpty);

      _replaceLibrary(material: service);
      await tester.tap(find.text('重试保存'));
      await pumpUntilGone(tester, find.byType(forui.FDialog));
      final result = (await dialog)!;
      expect(result.kind, MaterialSourceKind.text);
      final saved = (await tester.runAsync(() => service.byId(result.id)))!;
      expect(saved.title, '特征值讲义');
      expect(saved.tags.map((tag) => tag.id), [goalId]);
      final pages = (await tester.runAsync(() => service.pages(result.id)))!;
      expect(pages.single.pageNo, 8);
      expect(pages.single.label, '特征值');
      expect(pages.single.content, '矩阵特征值的定义与求法。');
      expect(tester.takeException(), isNull);
    });

    Finder pageField(String name) => find.descendant(
      of: find.byKey(ValueKey('material-input-$name')),
      matching: editableFields(),
    );

    testWidgets('补页按实际末页续号，保存时页码被占用仍可改号保留原文', (tester) async {
      await openApp(tester, size: const Size(390, 1200));
      final service = scope!.library.material;
      final material = (await tester.runAsync(() async {
        final id = await service.create(title: '稀疏讲义');
        await service.addPage(materialId: id, pageNo: 8, content: '第八页');
        return service.byId(id);
      }))!;
      final dialog = addMaterialPage(
        tester.element(find.byType(Navigator).first),
        material,
      );
      await pumpUntil(tester, find.byType(forui.FDialog));
      await finishTransition(tester);
      final pageNumber = pageField('page-number');
      final content = pageField('content');
      expect(tester.widget<EditableText>(pageNumber).controller.text, '9');
      await tester.enterText(content, '准备补充的原文');
      await tester.runAsync(
        () => service.addPage(
          materialId: material.id,
          pageNo: 9,
          content: '另一次写入',
        ),
      );
      await tester.tap(find.text('保存'));
      await pumpUntil(tester, find.textContaining('第 9 页已有原文'));
      expect(tester.widget<EditableText>(content).controller.text, '准备补充的原文');
      await tester.enterText(pageNumber, '10');
      await tester.tap(find.text('保存'));
      await waitForDone(tester, dialog);
      await finishTransition(tester);
      final pages = (await tester.runAsync(() => service.pages(material.id)))!;
      expect(pages.map((page) => (page.pageNo, page.content)), [
        (8, '第八页'),
        (9, '另一次写入'),
        (10, '准备补充的原文'),
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'addMaterialPage、changeMaterialGoal 与 deleteLibraryMaterial 可独立调用',
      (tester) async {
        await openApp(tester, size: const Size(390, 1200));
        late Material created;
        await tester.runAsync(() async {
          final id = await scope!.library.material.create(title: '共享辅助测试讲义');
          await scope!.library.material.addPage(
            materialId: id,
            pageNo: 1,
            content: '第一页原文。',
          );
          await scope!.testing.tasks.createGoal(title: '现有标签');
          created = (await scope!.library.material.byId(id))!;
        });

        final hostContext = tester.element(find.byType(Navigator).first);
        final addFuture = addMaterialPage(hostContext, created);
        await pumpUntil(tester, find.byType(forui.FDialog));

        final fields = find.descendant(
          of: find.byType(forui.FDialog),
          matching: editableFields(),
        );
        final pageNumber = pageField('page-number');
        final content = pageField('content');
        expect(fields, findsNWidgets(3));
        expect(tester.widget<EditableText>(pageNumber).controller.text, '2');

        await tester.enterText(pageNumber, '0');
        await tester.tap(find.text('保存'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('页码从 1 开始。'), findsOneWidget);
        expect(find.text('请填写正文或添加图片。'), findsOneWidget);

        await tester.enterText(content, '第二页原文。');
        await finishTransition(tester);
        await tester.enterText(pageNumber, '1');
        await finishTransition(tester);
        await tester.tap(find.text('保存'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('第 1 页已有原文。请换个页码，或在原页选择“更正这一页”。'), findsOneWidget);

        await tester.enterText(pageNumber, '2');
        final service = scope!.library.material;
        _replaceLibrary(material: _FailingMaterialWrites(service));
        await tester.tap(find.text('保存'));
        await finishTransition(tester);
        expect(find.textContaining('保存这一页没有完成'), findsOneWidget);
        expect(tester.widget<EditableText>(content).controller.text, '第二页原文。');
        expect(
          await tester.runAsync(() => service.pages(created.id)),
          hasLength(1),
        );
        _replaceLibrary(material: service);
        await tester.tap(find.text('重试保存'));
        await waitForDone(tester, addFuture);
        await finishTransition(tester);

        final pages = await tester.runAsync(
          () => scope!.library.material.pages(created.id),
        );
        expect(pages!.map((p) => (p.pageNo, p.content)), [
          (1, '第一页原文。'),
          (2, '第二页原文。'),
        ]);

        // 未改标签直接保存时，不写入标签也不弹回执提示。
        final tagFuture = changeMaterialGoal(hostContext, created);
        await pumpUntil(tester, find.byKey(const ValueKey('tag-picker-save')));
        await finishTransition(tester);
        await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
        await waitForDone(tester, tagFuture);
        await finishTransition(tester);
        expect(find.text('已更新材料标签'), findsNothing);
        final afterTag = await tester.runAsync(
          () => scope!.library.material.byId(created.id),
        );
        expect(afterTag!.tags, isEmpty);

        // 删除材料先确认，确认后移入回收站并弹撤销提示。
        final deleteFuture = deleteLibraryMaterial(hostContext, created);
        await pumpUntil(tester, find.text('删除「共享辅助测试讲义」'));
        await tester.tap(
          find.descendant(
            of: find.byType(forui.FDialog),
            matching: find.text('删除'),
          ),
        );
        var deleted = false;
        await waitForDone(
          tester,
          deleteFuture.then((value) => deleted = value),
        );
        expect(deleted, isTrue);
        await pumpUntil(tester, find.text('已把材料移入回收站'));
        final afterDelete = await tester.runAsync(
          () => scope!.library.material.byId(created.id),
        );
        expect(afterDelete, isNull);
        expect(tester.takeException(), isNull);
        await clearToasts(tester);
      },
    );
  });

  group('RecordsPage 材料页签', () {
    testWidgets('读取失败时就地说明并收起骨架，点重试重新订阅之后显示空态', (tester) async {
      await openApp(tester, size: const Size(390, 1400));
      final goalId = (await tester.runAsync(
        () => scope!.testing.tasks.createGoal(title: '重试标签'),
      ))!;
      await finishTransition(tester);
      await openMaterialsTab(tester);
      await pumpUntil(
        tester,
        find.byKey(ValueKey('records-goal-chip-$goalId')),
      );

      final controlled = _ControlledMaterialService(scope!.library.material);
      _replaceLibrary(material: controlled);

      // 切换标签触发材料页签换新流重新订阅，走受控服务。
      await tester.tap(find.byKey(ValueKey('records-goal-chip-$goalId')));
      await tester.pump();
      expect(controlled.watchListCalls, 1);

      controlled.stream.addError(StateError('测试注入：材料列表读取失败'));
      await tester.pump();
      await finishTransition(tester);
      expect(find.textContaining('读取材料列表没有完成'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('这个标签下还没有材料'), findsNothing);
      expect(find.byType(ListSkeleton), findsNothing);

      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(controlled.watchListCalls, 2);
      controlled.stream.add(const <Material>[]);
      await tester.pump();
      await finishTransition(tester);
      expect(find.text('这个标签下还没有材料'), findsOneWidget);
      expect(find.textContaining('读取材料列表没有完成'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('类型筛选胶囊在客户端过滤材料，筛选空态清除类型时保留标签筛选', (tester) async {
      await openApp(tester, size: const Size(390, 1200));
      final goalId = (await tester.runAsync(() async {
        final goal = await scope!.testing.tasks.createGoal(title: '概率论');
        final otherGoal = await scope!.testing.tasks.createGoal(title: '线性代数');
        await scope!.library.material.saveAsNote(
          title: '条件概率笔记',
          content: '全概率与贝叶斯公式。',
          goalId: goal,
        );
        final pdfId = await scope!.testing.materials.create(
          title: '随机变量讲义',
          kind: MaterialSourceKind.pdf,
          goalId: goal,
          totalPages: 12,
        );
        await scope!.library.material.addPage(
          materialId: pdfId,
          pageNo: 1,
          content: 'PDF 第一页。',
        );
        await scope!.library.material.create(
          title: '纯文本讲义',
          kind: MaterialSourceKind.text,
          goalId: goal,
        );
        final otherPdf = await scope!.testing.materials.create(
          title: '其他标签PDF',
          kind: MaterialSourceKind.pdf,
          goalId: otherGoal,
          totalPages: 4,
        );
        await scope!.library.material.addPage(
          materialId: otherPdf,
          pageNo: 1,
          content: '其他标签内容。',
        );
        await scope!.library.material.create(
          title: '空白文档',
          kind: MaterialSourceKind.docx,
          goalId: otherGoal,
        );
        return goal;
      }))!;
      await finishTransition(tester);
      await openMaterialsTab(tester);
      await pumpUntil(tester, find.text('条件概率笔记'));

      for (final key in [
        'records-material-filter-all',
        'records-material-filter-note',
        'records-material-filter-pdf',
        'records-material-filter-doc',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget);
      }

      // 切到“笔记”：仅保留 manual 类型。
      await tester.tap(
        find.byKey(const ValueKey('records-material-filter-note')),
      );
      await finishTransition(tester);
      expect(find.text('条件概率笔记'), findsOneWidget);
      expect(find.text('随机变量讲义'), findsNothing);
      expect(find.text('纯文本讲义'), findsNothing);

      // 切到“PDF”：仅保留 pdf 类型。
      await tester.tap(
        find.byKey(const ValueKey('records-material-filter-pdf')),
      );
      await finishTransition(tester);
      expect(find.text('随机变量讲义'), findsOneWidget);
      expect(find.text('其他标签PDF'), findsOneWidget);
      expect(find.text('条件概率笔记'), findsNothing);

      // 切到“文档”：保留 text/docx 等非 note/pdf 类型。
      await tester.tap(
        find.byKey(const ValueKey('records-material-filter-doc')),
      );
      await finishTransition(tester);
      expect(find.text('纯文本讲义'), findsOneWidget);
      expect(find.text('空白文档'), findsOneWidget);
      expect(find.text('随机变量讲义'), findsNothing);
      expect(find.text('条件概率笔记'), findsNothing);

      // 选定标签后在没有笔记的组合下展示空态；点清除筛选只清类型，保留标签。
      await tester.tap(find.byKey(ValueKey('records-goal-chip-$goalId')));
      await pumpUntilGone(tester, find.text('空白文档'));
      expect(find.text('纯文本讲义'), findsOneWidget);
      expect(find.text('空白文档'), findsNothing);

      await tester.runAsync(() async {
        final note = (await scope!.library.material.list()).firstWhere(
          (item) => item.title == '条件概率笔记',
        );
        await scope!.library.material.delete(note.id);
      });
      await finishTransition(tester);
      await tester.tap(
        find.byKey(const ValueKey('records-material-filter-note')),
      );
      await pumpUntil(tester, find.text('没有符合筛选的材料'));
      await tester.tap(find.text('清除类型筛选'));
      await pumpUntil(tester, find.text('随机变量讲义'));
      expect(find.text('纯文本讲义'), findsOneWidget);
      expect(find.text('其他标签PDF'), findsNothing);

      // 筛选到 PDF 时新建笔记，返回列表后自动回到“全部”以免新建项被隐藏。
      await tester.tap(
        find.byKey(const ValueKey('records-material-filter-pdf')),
      );
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('records-add-entry')));
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('material-import-image')));
      await pumpUntil(tester, find.byKey(const ValueKey('note-title-field')));
      await finishTransition(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(MaterialSaveAs),
          matching: find.text('材料'),
        ),
      );
      await finishTransition(tester);
      await tester.tap(find.text('笔记').last);
      await finishTransition(tester);
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('note-title-field')),
          matching: editableFields(),
        ),
        '新建复盘笔记',
      );
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('note-content-field')),
          matching: editableFields(),
        ),
        '记录导数易错点。',
      );
      await tester.tap(find.text('保存'));
      await pumpUntil(tester, find.byType(MaterialDetailPage));
      await tester.binding.handlePopRoute();
      await finishTransition(tester);
      await pumpUntil(tester, find.text('新建复盘笔记'));
      expect(find.text('随机变量讲义'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await clearToasts(tester);
    });

    testWidgets('粘贴切换为笔记时固定第 1 页，保存后可以继续追加正文', (tester) async {
      await openApp(tester, size: const Size(390, 1400));
      await openMaterialsTab(tester);
      await tester.tap(find.byKey(const ValueKey('records-add-entry')));
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('material-import-paste')));
      await finishTransition(tester);
      final dialog = find.byType(forui.FDialog);
      final fields = find.descendant(of: dialog, matching: editableFields());
      await tester.enterText(fields.first, '需要记住的公式');
      await tester.enterText(fields.at(1), '粘贴的笔记');
      await tester.tap(find.byKey(const ValueKey('paste-options')));
      await finishTransition(tester);
      await tester.enterText(fields.at(3), '8');
      await tester.tap(find.descendant(of: dialog, matching: find.text('纯文本')));
      await finishTransition(tester);
      await tester.tap(find.text('笔记').last);
      await finishTransition(tester);
      expect(
        find.descendant(of: dialog, matching: find.text('第 1 页')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('页码')),
        findsNothing,
      );
      await tester.tap(find.text('保存'));
      await pumpUntil(
        tester,
        find.byKey(const ValueKey('material-page-markdown-1')),
      );
      final service = scope!.library.material;
      final note = (await tester.runAsync(() => service.list()))!.single;
      expect(note.sourceKind, MaterialSourceKind.manual);
      await tester.runAsync(
        () => service.appendToNote(materialId: note.id, content: '追加的讲解'),
      );
      final pages = (await tester.runAsync(() => service.pages(note.id)))!;
      expect(pages.single.pageNo, 1);
      expect(pages.single.content, contains('需要记住的公式'));
      expect(pages.single.content, contains('追加的讲解'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('材料与笔记先列图片、语音和粘贴，文件分组及次序不变', (tester) async {
      await openApp(tester, size: const Size(390, 1200));
      await openMaterialsTab(tester);
      await tester.tap(find.byKey(const ValueKey('records-add-entry')));
      await finishTransition(tester);

      expect(find.text('创作与粘贴'), findsNothing);
      expect(find.text('新建笔记'), findsNothing);
      expect(find.text('拍照'), findsNothing);
      expect(find.text('相册'), findsNothing);
      final rows = ['导入图片', '语音转录', '粘贴原文', '从文件导入'];
      for (final (i, title) in rows.indexed) {
        expect(find.text(title), findsOneWidget);
        if (i > 0) {
          expect(
            tester.getTopLeft(find.text(title)).dy,
            greaterThan(tester.getTopLeft(find.text(rows[i - 1])).dy),
          );
        }
      }
      expect(find.text('从文件导入'), findsOneWidget);
      expect(find.byType(GroupCard), findsNWidgets(2));

      for (final (key, icon) in [
        ('material-import-image', FLucideIcons.image),
        ('material-import-paste', FLucideIcons.clipboardPaste),
        ('material-record-voice', FLucideIcons.mic),
        ('material-import-pdf', FLucideIcons.fileText),
        ('material-import-word', FLucideIcons.fileType2),
        ('material-import-pptx', FLucideIcons.presentation),
        ('material-import-text', FLucideIcons.fileCode),
      ]) {
        final option = find.byKey(ValueKey(key));
        expect(option, findsOneWidget);
        expect(
          find.descendant(of: option, matching: find.byIcon(icon)),
          findsOneWidget,
        );
      }

      // 粘贴原文导入：复用共享 ImportMaterialDialog，校验后写入并打开详情。
      await tester.tap(find.byKey(const ValueKey('material-import-paste')));
      await finishTransition(tester);
      await tester.tap(find.text('保存'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('请填写材料名称。'), findsNothing);
      expect(find.text('请粘贴页面原文。'), findsOneWidget);

      final fields = find.descendant(
        of: find.byType(forui.FDialog),
        matching: editableFields(),
      );
      expect(fields, findsNWidgets(2));
      expect(find.text('页码'), findsNothing);
      expect(find.text('标签（可选）'), findsNothing);
      await tester.enterText(fields.first, '  导入的粘贴材料\n粘贴进来的原文。');
      await tester.tap(find.text('保存'));
      await pumpUntil(tester, find.byType(MaterialDetailPage));
      await pumpUntil(tester, find.textContaining('粘贴进来的原文。'));
      expect(
        find.byKey(const ValueKey('material-page-content-1')),
        findsOneWidget,
      );
      final materials = await tester.runAsync(
        () => scope!.library.material.list(),
      );
      expect(materials!.map((m) => m.title), ['导入的粘贴材料']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('首页选文件后先核对名称和原件去向，取消不保存材料或原件', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 35, bottom: 24);
      addTearDown(tester.view.resetPadding);
      await openApp(tester, size: const Size(360, 740));
      final original = utf8.encode('条件概率的分母仍然是整个样本空间吗？');
      FilePickerPlatform.instance = _FixedFilePicker([
        _FakePickedFile(name: 'Condition-3-2.txt', bytes: original),
        _FakePickedFile(name: '概率论讲义.pdf', bytes: Uint8List.fromList([1, 2])),
      ]);
      await tester.tap(find.byKey(const ValueKey('now-start-import')));
      await finishTransition(tester);
      // 末项和说明应完整可见，不用先滚动才知道还能导入文本。
      final textImport = find.byKey(const ValueKey('material-import-text'));
      final menu = find.ancestor(
        of: textImport,
        matching: find.byType(Scrollable),
      );
      expect(tester.state<ScrollableState>(menu).position.maxScrollExtent, 0);
      await tester.tap(textImport);
      await pumpUntil(tester, find.text('导入文本材料'));
      await finishTransition(tester);
      expect(find.text('Condition-3-2.txt'), findsOneWidget);
      expect(find.text('共 1 页'), findsOneWidget);
      expect(find.text('无归属'), findsNothing);
      expect(find.text('选择标签并导入'), findsNothing);
      expect(find.text(materialFileImportNotice).hitTestable(), findsOneWidget);
      expect(find.text('导入材料').hitTestable(), findsOneWidget);
      expect(
        await tester.runAsync(() => scope!.library.material.list()),
        isEmpty,
      );
      await preview(tester, 'import-confirm-home');
      await tester.tap(find.text('取消'));
      await finishTransition(tester);
      expect(
        await tester.runAsync(() => scope!.library.material.list()),
        isEmpty,
      );
      final hasOriginal = await tester.runAsync(() async {
        final asset = await scope!.testing.materials.fileForHash(
          contentHash(original),
        );
        return asset.exists();
      });
      expect(hasOriginal, isFalse);

      // PDF 在确认后才开始解析。系统返回与点取消的结果相同。
      await tester.tap(find.byKey(const ValueKey('records-add-entry')));
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('material-import-pdf')));
      await pumpUntil(tester, find.text('导入 PDF 材料'));
      await finishTransition(tester);
      expect(find.text('概率论讲义.pdf'), findsOneWidget);
      expect(find.text(materialFileImportNotice), findsOneWidget);
      await preview(tester, 'import-confirm-pdf');
      await tester.binding.handlePopRoute();
      await finishTransition(tester);
      expect(
        await tester.runAsync(() => scope!.library.material.list()),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('等待 PDF 确认时恢复数据，不把先前选的文件写进恢复后的空间', (tester) async {
      await openApp(tester);
      final data = scope!.data;
      final backup = (await tester.runAsync(data.exportPackage))!;
      FilePickerPlatform.instance = _FixedFilePicker([
        _FakePickedFile(name: '先前选择的文件.pdf', bytes: Uint8List.fromList([1, 2])),
      ]);
      await tester.tap(find.byKey(const ValueKey('now-start-import')));
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('material-import-pdf')));
      await pumpUntil(tester, find.text('导入 PDF 材料'));
      await finishTransition(tester);
      final restored = await tester.runAsync(
        () => restoreFromBytes(data, backup),
      );
      expect(restored!.isSuccess, isTrue);
      await tester.tap(find.text('导入材料').hitTestable());
      await pumpUntil(tester, find.textContaining('数据版本已变更，请重新导入材料'));
      expect(
        await tester.runAsync(() => scope!.library.material.list()),
        isEmpty,
      );
      await clearToasts(tester);
      expect(tester.takeException(), isNull);
    });

    for (final withTag in [false, true]) {
      testWidgets('已有筛选标签时${withTag ? '点选另一标签并导入' : '直接导入不加标签'}', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.35;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await openApp(tester, size: const Size(360, 800));
        final filterId = (await tester.runAsync(
          () => scope!.testing.tasks.createGoal(title: '线性代数'),
        ))!;
        final otherId = (await tester.runAsync(
          () => scope!.testing.tasks.createGoal(title: '概率论', pinned: false),
        ))!;
        await openMaterialsTab(tester);
        final filter = find.byKey(ValueKey('records-goal-chip-$filterId'));
        await pumpUntil(tester, filter);
        await tester.tap(filter);
        await finishTransition(tester);
        const name = '概率论与数理统计第八章课堂讲义及课后补充习题及参考答案（第二次修订）.md';
        FilePickerPlatform.instance = _FixedFilePicker([
          _FakePickedFile(name: name, bytes: utf8.encode('# 条件概率\n先看已知条件。')),
        ]);
        await tester.tap(find.byKey(const ValueKey('records-add-entry')));
        await finishTransition(tester);
        final textOption = find.byKey(const ValueKey('material-import-text'));
        await tester.ensureVisible(textOption);
        await finishTransition(tester);
        await tester.tap(textOption);
        await pumpUntil(tester, find.text('导入文本材料'));
        await finishTransition(tester);
        expect(find.text(name), findsOneWidget);
        expect(find.text('共 1 个片段'), findsOneWidget);
        expect(find.text(materialFileImportNotice), findsOneWidget);
        expect(find.text('选择标签并导入'), findsOneWidget);
        expect(find.text('无归属'), findsNothing);
        expect(find.byIcon(FLucideIcons.check).hitTestable(), findsNothing);
        if (!withTag) await preview(tester, 'import-confirm-tags');
        final action = find.text(withTag ? '概率论' : '不加标签导入');
        await tester.ensureVisible(action);
        await finishTransition(tester);
        await tester.tap(action);
        await pumpUntil(tester, find.byType(MaterialDetailPage));
        final service = scope!.library.material;
        final all = (await tester.runAsync(() => service.list()))!;
        final saved = (await tester.runAsync(
          () => service.byId(all.single.id),
        ))!;
        expect(saved.sourceFileName, name);
        expect(saved.tags.map((tag) => tag.id), [if (withTag) otherId]);
        expect(tester.takeException(), isNull);
      });
    }

    for (final extension in ['MD', 'txt']) {
      testWidgets('学习库导入 .$extension 按文件类型入库并显示正文', (tester) async {
        await openApp(tester, size: const Size(390, 1200));
        await openMaterialsTab(tester);
        const content = '# 复习\n**条件概率**的定义';
        final original = utf8.encode('\uFEFF# 复习\r\n**条件概率**的定义\r\n');
        FilePickerPlatform.instance = _FixedFilePicker([
          _FakePickedFile(name: '课堂讲义.$extension', bytes: original),
        ]);
        await tester.tap(find.byKey(const ValueKey('records-add-entry')));
        await finishTransition(tester);
        await tester.tap(find.byKey(const ValueKey('material-import-text')));
        await pumpUntil(tester, find.text('导入文本材料'));
        await finishTransition(tester);
        expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
        await tester.tap(find.text('导入材料').hitTestable());
        final markdown = extension == 'MD';
        final body = markdown
            ? 'material-page-markdown-1'
            : 'material-page-content-1';
        await pumpUntil(tester, find.byKey(ValueKey(body)));
        final materials = await tester.runAsync(
          () => scope!.library.material.list(),
        );
        expect(materials!.single.title, '课堂讲义');
        expect(materials.single.sourceFileName, '课堂讲义.$extension');
        expect(
          await tester.runAsync(
            () => scope!.testing.materials.sourceFileBytes(materials.single.id),
          ),
          orderedEquals(original),
        );
        expect(
          materials.single.sourceKind,
          markdown ? MaterialSourceKind.markdown : MaterialSourceKind.text,
        );
        expect(find.text(content), markdown ? findsNothing : findsOneWidget);
        expect(
          find.textContaining('**条件概率**', findRichText: true),
          markdown ? findsNothing : findsWidgets,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('文件导入先看大小上限，取消时不写入材料', (tester) async {
      await openApp(tester, size: const Size(390, 1200));
      await openMaterialsTab(tester);

      FilePickerPlatform.instance = _FixedFilePicker([
        _FakePickedFile(
          name: '整本书.pdf',
          bytes: Uint8List.fromList(const [0x25, 0x50, 0x44, 0x46]),
          reportedLength: maxPdfBytes + 1,
        ),
      ]);
      await tester.tap(find.byKey(const ValueKey('records-add-entry')));
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('material-import-pdf')));
      await pumpUntil(tester, find.text('PDF 文件超过 512 MB 限制'));
      expect(find.byType(MaterialDetailPage), findsNothing);

      FilePickerPlatform.instance = _FixedFilePicker([
        _FakePickedFile(
          name: '整本课件.pptx',
          bytes: Uint8List.fromList(const [0x50, 0x4b, 0x03, 0x04]),
          reportedLength: maxPptxBytes + 1,
        ),
      ]);
      await tester.tap(find.byKey(const ValueKey('records-add-entry')));
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('material-import-pptx')));
      await pumpUntil(tester, find.text('PPTX 文件超过 16 MB 上限'));

      FilePickerPlatform.instance = _FixedFilePicker(const []);
      await tester.tap(find.byKey(const ValueKey('records-add-entry')));
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('material-import-word')));
      await finishTransition(tester);

      final materials = await tester.runAsync(
        () => scope!.library.material.list(),
      );
      expect(materials, isEmpty);
      expect(tester.takeException(), isNull);
      await clearToasts(tester);
    });

    testWidgets('从 Word 与 PPT 导入后打开详情，返回列表按片段与页数展示且 Word 不给添加一页', (
      tester,
    ) async {
      await openApp(tester, size: const Size(390, 1200));
      await openMaterialsTab(tester);

      FilePickerPlatform.instance = _FixedFilePicker([
        _FakePickedFile(name: '概率讲义.docx', bytes: docxFixture()),
      ]);
      await tester.tap(find.byKey(const ValueKey('records-add-entry')));
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('material-import-word')));
      await pumpUntil(tester, find.text('保存材料'));
      await finishTransition(tester);
      expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
      await tester.tap(find.text('保存材料'));
      await pumpUntil(tester, find.byType(MaterialDetailPage));
      await pumpUntil(tester, find.text('1 / 2 个片段'));
      await tester.binding.handlePopRoute();
      await finishTransition(tester);
      await pumpUntil(tester, find.text('概率讲义'));
      expect(find.text('Word 文档'), findsOneWidget);
      expect(find.text('2 个片段'), findsOneWidget);

      await tester.tap(find.byType(ZhixinRowMenuButton).first);
      await finishTransition(tester);
      expect(find.text('打开材料'), findsOneWidget);
      expect(find.text('改标签'), findsOneWidget);
      expect(find.text('添加一页'), findsNothing);
      await tester.binding.handlePopRoute();
      await finishTransition(tester);

      FilePickerPlatform.instance = _FixedFilePicker([
        _FakePickedFile(name: '课堂课件.pptx', bytes: pptxFixture()),
      ]);
      await tester.tap(find.byKey(const ValueKey('records-add-entry')));
      await finishTransition(tester);
      await tester.tap(find.byKey(const ValueKey('material-import-pptx')));
      await pumpUntil(tester, find.text('导入 PPT 演示文稿'));
      await finishTransition(tester);
      expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
      await tester.tap(find.text('导入材料').hitTestable());
      await pumpUntil(tester, find.byType(MaterialDetailPage));
      await pumpUntil(tester, find.textContaining('页 PPT'));
      await tester.binding.handlePopRoute();
      await finishTransition(tester);
      await pumpUntil(tester, find.text('课堂课件'));
      expect(tester.takeException(), isNull);
      await clearToasts(tester);
    });

    testWidgets('矮窗口把材料类型筛选折进共享标签条', (tester) async {
      await openApp(tester, size: const Size(844, 360));
      await tester.tap(find.byKey(const ValueKey('side-rail-1')));
      await finishTransition(tester);
      await tester.tap(find.text(recordsTabMaterials).hitTestable());
      await finishTransition(tester);

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('records-goal-bar')),
          matching: find.byKey(const ValueKey('records-material-filter-pdf')),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('MaterialProgressRow 布局与进度线细节', () {
    Material sample({
      String id = 'm1',
      MaterialSourceKind kind = MaterialSourceKind.pdf,
      int lastReadPage = 1,
      int totalPages = 1,
      List<Tag> tags = const [],
    }) => Material(
      id: id,
      title: '随机过程与鞅论导引',
      sourceKind: kind,
      lastReadPage: lastReadPage,
      totalPages: totalPages,
      tags: tags,
    );

    testWidgets('单页材料不画误导性的满条进度线，超长材料极小比例仍保持可见最小宽度', (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        pageHost(
          MaterialProgressRow(
            material: sample(
              kind: MaterialSourceKind.manual,
              lastReadPage: 1,
              totalPages: 1,
            ),
            onTap: _noop,
          ),
          scaffold: true,
        ),
      );
      expect(find.text('1 页'), findsOneWidget);
      expect(find.byType(FractionallySizedBox), findsNothing);

      await tester.pumpWidget(
        pageHost(
          MaterialProgressRow(material: sample(totalPages: 120), onTap: _noop),
          scaffold: true,
        ),
      );
      expect(find.text('120 页'), findsOneWidget);
      expect(find.textContaining('第 1 /'), findsNothing);
      expect(find.byType(FractionallySizedBox), findsNothing);

      await tester.pumpWidget(
        pageHost(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: MaterialProgressRow(
              material: sample(lastReadPage: 2, totalPages: 240),
              onTap: _noop,
            ),
          ),
          scaffold: true,
        ),
      );
      final progress = tester.widget<FractionallySizedBox>(
        find.byType(FractionallySizedBox),
      );
      expect(
        tester.getSize(find.byWidget(progress.child!)).width,
        closeTo(4, 0.05),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏 320 与 360 在 1.6 与 2.0 字号下不溢出且拥挤时自动堆叠', (tester) async {
      for (final width in [320.0, 360.0]) {
        for (final scale in [1.6, 2.0]) {
          tester.view.physicalSize = Size(width, 720);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

          await tester.pumpWidget(
            pageHost(
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: MaterialProgressRow(
                  material: sample(
                    kind: MaterialSourceKind.docx,
                    lastReadPage: 12,
                    totalPages: 120,
                    tags: const [Tag(id: 't1', title: '概率论')],
                  ),
                  onTap: _noop,
                ),
              ),
              scaffold: true,
            ),
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'width=$width, scale=$scale',
          );
          expect(find.text('第 12 / 120 个片段'), findsOneWidget);
          final metaDy = tester.getTopLeft(find.textContaining('Word 文档')).dy;
          final pageDy = tester.getTopLeft(find.text('第 12 / 120 个片段')).dy;
          if (width == 320.0 && scale == 2.0) {
            expect(pageDy, greaterThan(metaDy), reason: '极窄大字下应自动堆叠两行');
          }
        }
      }
    });
  });
}

void _noop() {}

void _replaceLibrary({MaterialService? material}) {
  final current = scope!.services;
  final library = current.library;
  scope!.testing.replaceServices(
    AppServices(
      chat: current.chat,
      study: current.study,
      library: LibraryServices(
        material: material ?? library.material,
        search: library.search,
        searchIndexFactory: library.searchIndexFactory,
      ),
      memory: current.memory,
      settings: current.settings,
      data: current.data,
      account: current.account,
    ),
  );
}

class _FailingMaterialWrites extends MaterialService {
  _FailingMaterialWrites(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
      );

  @override
  Future<String> importMaterial({
    required String title,
    required List<MaterialPageDraft> pages,
    MaterialSourceKind kind = MaterialSourceKind.text,
    String? sourceRef,
    String? goalId,
    int? expectedEpoch,
  }) async => throw StateError('内部异常详情');

  @override
  Future<String> addPage({
    required String materialId,
    required int pageNo,
    required String content,
    String? label,
    String? imagePath,
    int? expectedEpoch,
  }) async => throw StateError('内部异常详情');
}

class _ControlledMaterialService extends MaterialService {
  _ControlledMaterialService(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  final stream = StreamController<List<Material>>.broadcast();
  int watchListCalls = 0;

  @override
  Stream<List<Material>> watchList({String? goalId, ReadVisibility? visible}) {
    watchListCalls++;
    return stream.stream;
  }
}

class _FixedFilePicker extends FilePickerPlatform {
  _FixedFilePicker(this._files);

  final List<PlatformFile> _files;
  int _taken = 0;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    if (_taken >= _files.length) return null;
    return _files[_taken++];
  }
}

final class _FakePickedFile extends PlatformFile {
  _FakePickedFile({
    required this.name,
    required this.bytes,
    this.reportedLength,
  });

  @override
  final String name;

  final Uint8List bytes;
  final int? reportedLength;

  @override
  Uri get uri => Uri.file(name);

  @override
  XFile get xFile => XFile(name);

  @override
  int? lengthSync() => reportedLength ?? bytes.length;

  @override
  Future<int?> length() async => reportedLength ?? bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(bytes);
}
