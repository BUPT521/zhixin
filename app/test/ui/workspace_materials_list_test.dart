import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/pdf_import.dart';
import 'package:zhixin/application/pptx_import.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/study.dart' show Tag;
import 'package:zhixin/domain/rules/read_visibility.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/features/materials_list.dart';
import 'package:zhixin/ui/features/materials_page.dart';

import '../support/docx_fixture.dart';
import '../support/pptx_fixture.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 记录页材料页签的列表：首读的骨架与失败后的重试、空态与导入入口、行上写的
/// 类型与标签、行尾的“添加一页”、改标签与导入材料。
///
/// 列表本身只订阅材料表（ADR-0014），用例在页面之外写种子，界面跟着订阅更新。
void main() {
  registerWorkspaceTests();

  late FilePickerPlatform previousFilePicker;
  setUp(() => previousFilePicker = FilePickerPlatform.instance);
  tearDown(() => FilePickerPlatform.instance = previousFilePicker);

  /// 轮询到目标控件出现；读取都在真异步区里完成，不能只靠 pumpAndSettle。
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  /// 只装应用根，材料列表由用例推入；推入之前可以先写入种子或换掉材料服务。
  Future<GlobalKey<NavigatorState>> pumpShell(WidgetTester tester) async {
    final navigator = GlobalKey<NavigatorState>();
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 1400),
      navigator: navigator,
    );
    return navigator;
  }

  Future<void> openList(
    WidgetTester tester,
    GlobalKey<NavigatorState> navigator,
  ) async {
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const MaterialList()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// 等浮层、对话框与就地说明的进出过渡走完，再点里面的按钮。
  Future<void> finishTransition(WidgetTester tester) => tester.pumpAndSettle(
    const Duration(milliseconds: 100),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 5),
  );

  /// 材料行尾的三横点菜单；`更多` 是 moreMenu 的默认说明。
  Finder rowMoreMenu() => find.byWidgetPredicate(
    (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
  );

  /// 行上的标签数：类型、页数与最多两个标签都用 StatusTag 写。
  int statusTagCount(WidgetTester tester, String rowKey) => tester
      .widgetList<StatusTag>(
        find.descendant(
          of: find.byKey(ValueKey(rowKey)),
          matching: find.byType(StatusTag),
        ),
      )
      .length;

  testWidgets('首读失败时就地说明并收起骨架，点重试重新订阅之后显示空态', (tester) async {
    final navigator = await pumpShell(tester);
    // 材料列表的订阅换成由用例控制的一条：先停在首读，再给失败，最后给空列表。
    final controlled = _ControlledMaterialService(scope!.library.material);
    _replaceLibrary(material: controlled);

    await openList(tester, navigator);
    // 首读没有结果之前不画空态，先用骨架占位。
    expect(find.byType(ListSkeleton), findsOneWidget);
    expect(find.text('材料'), findsOneWidget);
    expect(find.text('导入材料'), findsOneWidget);

    controlled.stream.addError(StateError('测试注入：材料列表读取失败'));
    await tester.pump();
    await finishTransition(tester);
    expect(find.textContaining('读取材料列表没有完成'), findsOneWidget);
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('还没有材料'), findsNothing);
    expect(find.byType(ListSkeleton), findsNothing);
    expect(controlled.watchListCalls, 1);
    expect(tester.takeException(), isNull);

    // 点重试换一条新流重新订阅；读到空列表之后说明撤掉，空态就位。
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(controlled.watchListCalls, 2);
    controlled.stream.add(const <Material>[]);
    await tester.pump();
    await finishTransition(tester);
    expect(find.text('还没有材料'), findsOneWidget);
    expect(find.text('导入粘贴文本、Word、PDF 或 PPT。'), findsOneWidget);
    expect(find.textContaining('读取材料列表没有完成'), findsNothing);
    expect(find.byType(ListSkeleton), findsNothing);
    // 空态里不再另放按钮，导入入口只在节标题右侧。
    expect(find.text('导入材料'), findsOneWidget);
    expect(find.byType(EmptyCard), findsOneWidget);
  });

  testWidgets('行上写类型、出处、页数与标签，Word 材料不给添加一页', (tester) async {
    final navigator = await pumpShell(tester);
    late String textId;
    late String docxId;
    late String longTagId;
    await tester.runAsync(() async {
      textId = await scope!.library.material.create(
        title: '概率论讲义',
        sourceRef: '概率论第3章.pdf',
      );
      await scope!.library.material.addPage(
        materialId: textId,
        pageNo: 1,
        content: '条件概率的定义与乘法公式。',
      );
      final first = await scope!.testing.tasks.createGoal(title: '标签甲');
      final second = await scope!.testing.tasks.createGoal(title: '标签乙');
      await scope!.library.material.setTags(textId, [
        Tag(id: first, title: '标签甲'),
        Tag(id: second, title: '标签乙'),
      ]);

      docxId = await scope!.library.material.create(
        title: '概率讲义.docx',
        kind: MaterialSourceKind.docx,
      );
      await scope!.library.material.addPage(
        materialId: docxId,
        pageNo: 1,
        content: '第一个片段。',
      );
      await scope!.library.material.addPage(
        materialId: docxId,
        pageNo: 2,
        content: '第二个片段。',
      );

      longTagId = await scope!.library.material.create(title: '三个标签的材料');
      for (final title in ['丙', '丁', '戊']) {
        final tagId = await scope!.testing.tasks.createGoal(title: '标签$title');
        await scope!.library.material.addTag(
          longTagId,
          Tag(id: tagId, title: '标签$title'),
        );
      }
    });
    await openList(tester, navigator);
    await pumpUntil(tester, find.text('概率论讲义'));

    // 标题下方一行写清类型、出处与页数；两个标签各占一格。
    final textRow = 'material-row-$textId';
    for (final label in ['纯文本', '概率论第3章.pdf', '1 页', '标签甲', '标签乙']) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey(textRow)),
          matching: find.text(label),
        ),
        findsOneWidget,
        reason: '行上没有写 $label',
      );
    }
    expect(statusTagCount(tester, textRow), 5);

    // 三个以上标签只写前两个，末尾补一句共几个。
    final longRow = 'material-row-$longTagId';
    expect(statusTagCount(tester, longRow), 5);
    expect(
      find.descendant(
        of: find.byKey(ValueKey(longRow)),
        matching: find.text('等 3 个'),
      ),
      findsOneWidget,
    );

    // Word 材料按片段称呼，行尾不再给“添加一页”。
    final docxRow = 'material-row-$docxId';
    expect(
      find.descendant(
        of: find.byKey(ValueKey(docxRow)),
        matching: find.text('2 个片段'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey(docxRow)),
        matching: rowMoreMenu(),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey(textRow)),
        matching: rowMoreMenu(),
      ),
      findsOneWidget,
    );

    // 长按菜单里同样只给 Word 材料能做的两项：打开与改标签。
    await tester.longPress(find.byKey(ValueKey(docxRow)));
    await pumpUntil(tester, find.text('打开材料'));
    expect(find.text('改标签'), findsOneWidget);
    expect(find.text('添加一页'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('行尾菜单添加一页，页码默认接在最后一页之后', (tester) async {
    final navigator = await pumpShell(tester);
    late String materialId;
    await tester.runAsync(() async {
      materialId = await scope!.library.material.create(title: '待补页的讲义');
      await scope!.library.material.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '已经有一页原文。',
      );
    });
    await openList(tester, navigator);
    await pumpUntil(tester, find.text('待补页的讲义'));

    await tester.tap(
      find.descendant(
        of: find.byKey(ValueKey('material-row-$materialId')),
        matching: rowMoreMenu(),
      ),
    );
    await pumpUntil(tester, find.text('添加一页'));
    await tester.tap(find.text('添加一页'));
    await pumpUntil(tester, find.byType(forui.FDialog));

    final fields = find.descendant(
      of: find.byType(forui.FDialog),
      matching: editableFields(),
    );
    expect(fields, findsNWidgets(3));
    // 页码默认接在已有页数之后，不用自己数。
    expect(tester.widget<EditableText>(fields.at(0)).controller.text, '2');

    // 页码从 1 开始、已有页码不覆盖：两条说明都写在页码字段下方。
    await tester.enterText(fields.at(0), '0');
    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('页码从 1 开始。'), findsOneWidget);
    expect(find.text('粘贴这一页的原文再保存。'), findsOneWidget);
    expect(find.byType(forui.FDialog), findsOneWidget);

    await tester.enterText(fields.at(2), '从列表补上的第二页。');
    await finishTransition(tester);
    expect(find.text('粘贴这一页的原文再保存。'), findsNothing);
    await tester.enterText(fields.at(0), '1');
    await finishTransition(tester);
    expect(find.text('页码从 1 开始。'), findsNothing);
    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final dupError = find.text('第 1 页已有原文。要改这一页，请取消后到材料详情点「更正这一页」。');
    expect(dupError, findsOneWidget);
    expect(tester.getSize(dupError).width, greaterThan(120));

    await tester.enterText(fields.at(0), '2');
    await tester.tap(find.text('保存'));
    await tester.pump();

    await pumpUntil(
      tester,
      find.descendant(
        of: find.byKey(ValueKey('material-row-$materialId')),
        matching: find.text('2 页'),
      ),
    );
    await finishTransition(tester);
    expect(find.byType(forui.FDialog), findsNothing);
    final pages = await tester.runAsync(
      () => scope!.library.material.pages(materialId),
    );
    expect(pages!.map((page) => (page.pageNo, page.content)), [
      (1, '已经有一页原文。'),
      (2, '从列表补上的第二页。'),
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('改标签面板没有改动就保存时直接返回，标签与回执都不写', (tester) async {
    final navigator = await pumpShell(tester);
    late String materialId;
    await tester.runAsync(() async {
      materialId = await scope!.library.material.create(title: '不改标签的讲义');
      await scope!.testing.tasks.createGoal(title: '现有标签');
    });
    await openList(tester, navigator);
    await pumpUntil(tester, find.text('不改标签的讲义'));

    // 从长按菜单进来，面板里一个都不选就保存：与修改前相同，直接关掉。
    await tester.longPress(find.byKey(ValueKey('material-row-$materialId')));
    await pumpUntil(tester, find.text('改标签'));
    await tester.tap(find.text('改标签'));
    await pumpUntil(tester, find.byKey(const ValueKey('tag-picker-save')));
    await finishTransition(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await finishTransition(tester);

    expect(find.text('已更新材料标签'), findsNothing);
    final material = await tester.runAsync(
      () => scope!.library.material.byId(materialId),
    );
    expect(material!.tags, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('粘贴原文导入：名称与正文为空时留在对话框，补齐后写入并打开详情', (tester) async {
    final navigator = await pumpShell(tester);
    await openList(tester, navigator);
    // 首读结束之前节标题的导入入口不可点，先等空态出现。
    await pumpUntil(tester, find.text('还没有材料'));

    await tester.tap(find.text('导入材料'));
    await pumpUntil(tester, find.text('粘贴原文'));
    await finishTransition(tester);
    await tester.tap(find.text('粘贴原文'));
    await pumpUntil(tester, find.byType(forui.FDialog));
    await finishTransition(tester);
    expect(find.text('材料名称'), findsOneWidget);

    // 名称与正文都空着保存：两句说明各写在字段下方，对话框不关闭。
    final fields = find.descendant(
      of: find.byType(forui.FDialog),
      matching: editableFields(),
    );
    expect(fields, findsNWidgets(5));
    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('填一个材料名称再保存。'), findsOneWidget);
    expect(find.text('粘贴至少一页原文后保存。'), findsOneWidget);
    expect(find.byType(forui.FDialog), findsOneWidget);

    await tester.enterText(fields.at(0), '导入的粘贴材料');
    await tester.enterText(fields.at(4), '粘贴进来的第一页原文。');
    await tester.tap(find.text('保存'));

    // 写入之后直接打开这份材料的阅读页；列表随后由订阅补上。
    await pumpUntil(tester, find.byType(MaterialDetailPage));
    await pumpUntil(tester, find.text('粘贴进来的第一页原文。'));
    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials!.map((material) => material.title), ['导入的粘贴材料']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('文件导入在选中之后先看大小：超过上限只说一句，不写入材料', (tester) async {
    final navigator = await pumpShell(tester);
    await openList(tester, navigator);
    await pumpUntil(tester, find.text('还没有材料'));

    // PDF 超过 32 MB、PPT 超过 16 MB：选完就停，不解析也不新建材料。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(
        name: '整本书.pdf',
        bytes: Uint8List.fromList(const [0x25, 0x50, 0x44, 0x46]),
        reportedLength: maxPdfBytes + 1,
      ),
    ]);
    await tester.tap(find.text('导入材料'));
    await pumpUntil(tester, find.text('从 PDF 导入'));
    await finishTransition(tester);
    await tester.tap(find.text('从 PDF 导入'));
    await pumpUntil(tester, find.text('PDF 文件超过 512 MB 限制'));
    expect(find.byType(MaterialDetailPage), findsNothing);

    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(
        name: '整本课件.pptx',
        bytes: Uint8List.fromList(const [0x50, 0x4b, 0x03, 0x04]),
        reportedLength: maxPptxBytes + 1,
      ),
    ]);
    await tester.tap(find.text('导入材料'));
    await pumpUntil(tester, find.text('从 PPT 导入'));
    await finishTransition(tester);
    await tester.tap(find.text('从 PPT 导入'));
    await pumpUntil(tester, find.text('PPT 文件超过 16 MB'));

    // 选文件时取消：一次导入就此结束，既不解析也不提示失败。
    FilePickerPlatform.instance = _FixedFilePicker(const []);
    await tester.tap(find.text('导入材料'));
    await pumpUntil(tester, find.text('从 Word 导入'));
    await finishTransition(tester);
    await tester.tap(find.text('从 Word 导入'));
    await tester.pump(const Duration(milliseconds: 400));

    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从 Word 与 PPT 导入：确认之后写成材料并打开详情，返回后列表里有它', (tester) async {
    final navigator = await pumpShell(tester);
    await openList(tester, navigator);
    await pumpUntil(tester, find.text('还没有材料'));

    // Word：先给片段预览，确认名称之后才写入。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '概率讲义.docx', bytes: docxFixture()),
    ]);
    await tester.tap(find.text('导入材料'));
    await pumpUntil(tester, find.text('从 Word 导入'));
    await finishTransition(tester);
    await tester.tap(find.text('从 Word 导入'));
    await pumpUntil(tester, find.text('保存材料'));
    await finishTransition(tester);
    await tester.tap(find.text('保存材料'));
    await pumpUntil(tester, find.byType(MaterialDetailPage));
    await pumpUntil(tester, find.text('1 / 2 个片段'));
    navigator.currentState!.pop();
    await finishTransition(tester);
    await pumpUntil(tester, find.text('概率讲义'));
    expect(find.text('Word 文档'), findsOneWidget);
    expect(find.text('2 个片段'), findsOneWidget);

    // PPT：每张幻灯片算一页，选完归属才写入。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '课堂课件.pptx', bytes: pptxFixture()),
    ]);
    await tester.tap(find.text('导入材料'));
    await pumpUntil(tester, find.text('从 PPT 导入'));
    await finishTransition(tester);
    await tester.tap(find.text('从 PPT 导入'));
    await pumpUntil(tester, find.text('这份 PPT 属于哪个标签'));
    await finishTransition(tester);
    await tester.tap(find.text('无归属'));
    await pumpUntil(tester, find.byType(MaterialDetailPage));
    await pumpUntil(tester, find.textContaining('已导入'));
    expect(find.textContaining('页 PPT'), findsOneWidget);
    navigator.currentState!.pop();
    await finishTransition(tester);
    await pumpUntil(tester, find.text('课堂课件'));
    expect(tester.takeException(), isNull);
  });
}

/// 只替换页面经 AppScope 取到的材料与查找服务，其余服务保持原样。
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

/// 材料服务替身：订阅由用例控制，用来停在首读、注入失败与给出空列表。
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

/// 依次交出预先排好的文件；用完之后按取消返回空。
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

/// 假文件：大小按 [reportedLength] 报告，读取时才交出字节。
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
