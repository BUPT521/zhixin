import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image_picker/image_picker.dart' show ImageSource, XFile;
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/pdf_import.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/features/attachment_entry.dart';
import 'package:zhixin/ui/features/material_picker.dart';

import '../support/docx_fixture.dart';
import '../support/pptx_fixture.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 提问输入条“添加内容”抽屉与转存笔记的去向：抽屉取消时返回空、三个来源各自
/// 交出选择；选中的文件先存成材料再带回编号；笔记候选没有笔记时只提示。
void main() {
  registerWorkspaceTests();

  late FilePickerPlatform previousFilePicker;
  setUp(() => previousFilePicker = FilePickerPlatform.instance);
  tearDown(() => FilePickerPlatform.instance = previousFilePicker);

  /// 抽屉与面板要等真实异步区里那一次调用挂上路由，再交给假时间推进动画。
  late BuildContext pageContext;

  Future<void> pumpPage(
    WidgetTester tester, {
    MaterialService? material,
  }) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 1400),
      home: Builder(
        builder: (context) {
          pageContext = context;
          return const SizedBox.shrink();
        },
      ),
    );
    if (material != null) _replaceLibrary(material: material);
  }

  /// 打开一个浮层面板并把返回值记下来；面板要等交互才会关闭。
  Future<void> openPanel<T>(
    WidgetTester tester,
    Future<T?> Function() open,
    void Function(T? value) store,
  ) async {
    await tester.runAsync(() async {
      unawaited(open().then(store));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  /// 关掉面板之后让返回值回到用例。
  Future<void> collectResult(WidgetTester tester) async {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
  }

  Finder toastText(String text) =>
      find.descendant(of: find.byType(forui.FToast), matching: find.text(text));

  testWidgets('添加内容的抽屉：三个来源各自交出选择，取消返回空', (tester) async {
    await pumpPage(tester);
    AttachmentChoice? choice;

    await openPanel(
      tester,
      () => chooseAttachment(pageContext),
      (v) => choice = v,
    );
    expect(find.text('添加内容'), findsOneWidget);
    expect(find.text('拍摄照片'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);
    expect(find.text('从文件选择'), findsOneWidget);
    await tester.tap(find.text('拍摄照片'));
    await collectResult(tester);
    expect(choice, isA<PhotoAttachment>());
    expect((choice as PhotoAttachment).source, ImageSource.camera);

    await openPanel(
      tester,
      () => chooseAttachment(pageContext),
      (v) => choice = v,
    );
    await tester.tap(find.text('从相册选择'));
    await collectResult(tester);
    expect((choice as PhotoAttachment).source, ImageSource.gallery);

    await openPanel(
      tester,
      () => chooseAttachment(pageContext),
      (v) => choice = v,
    );
    await tester.tap(find.text('从文件选择'));
    await collectResult(tester);
    expect(choice, isA<DocumentAttachment>());

    // 按返回键收起抽屉：没有选择，结果是空。
    await openPanel(
      tester,
      () => chooseAttachment(pageContext),
      (v) => choice = v,
    );
    await tester.binding.handlePopRoute();
    await collectResult(tester);
    expect(choice, isNull);
    expect(find.text('添加内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('附件文件先存成材料再带回编号，超限与读不出的只给提示', (tester) async {
    await pumpPage(tester);

    // 纯文本：按扩展名认成材料，文件名去掉扩展名作标题。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '课堂笔记.txt', bytes: _utf8('今天复习了条件概率。')),
    ]);
    String? importedId;
    await tester.runAsync(() async {
      importedId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(importedId, isNotNull);
    expect(toastText('已存为材料《课堂笔记》，发送后会读到它'), findsOneWidget);
    final textMaterial = await tester.runAsync(
      () => scope!.library.material.byId(importedId!),
    );
    expect(textMaterial!.sourceKind, MaterialSourceKind.text);
    expect(textMaterial.sourceFileName, '课堂笔记.txt');
    await clearToasts(tester);

    // Word：片段随导入写入，标题仍取文件名。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '概率讲义.docx', bytes: docxFixture()),
    ]);
    String? docxId;
    await tester.runAsync(() async {
      docxId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(docxId, isNotNull);
    final docxMaterial = await tester.runAsync(
      () => scope!.library.material.byId(docxId!),
    );
    expect(docxMaterial!.sourceKind, MaterialSourceKind.docx);
    await clearToasts(tester);

    // PPT：每张幻灯片算一页。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '课堂课件.pptx', bytes: pptxFixture()),
    ]);
    String? pptxId;
    await tester.runAsync(() async {
      pptxId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1200));
    expect(pptxId, isNotNull);
    final pptxMaterial = await tester.runAsync(
      () => scope!.library.material.byId(pptxId!),
    );
    expect(pptxMaterial!.sourceKind, MaterialSourceKind.pptx);
    await clearToasts(tester);

    // 超过 PDF 上限：不读内容也不写材料，只说明一句。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(
        name: '整本讲义.pdf',
        bytes: Uint8List.fromList(const [0x25, 0x50, 0x44, 0x46]),
        reportedLength: maxPdfBytes + 1,
      ),
    ]);
    String? oversizeId;
    await tester.runAsync(() async {
      oversizeId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(oversizeId, isNull);
    expect(toastText('PDF 文件超过 512 MB 限制'), findsOneWidget);
    await clearToasts(tester);

    // 打不开文件选择器：说明里写清这次提问没有变动。
    FilePickerPlatform.instance = _ThrowingFilePicker();
    String? failedId;
    await tester.runAsync(() async {
      failedId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(failedId, isNull);
    expect(find.textContaining('打开文件选择器没有完成'), findsOneWidget);
    expect(find.textContaining('这次提问没有变动'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('附件导入时当前本机记录切换就提示重新选择文件，不写入材料', (tester) async {
    await pumpPage(tester);
    _replaceLibrary(
      material: _EpochChangingMaterialService(scope!.library.material),
    );
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '复习提纲.md', bytes: _utf8('## 复习\n\n先做条件概率。')),
    ]);

    String? importedId;
    await tester.runAsync(() async {
      importedId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(importedId, isNull);
    expect(find.textContaining('当前本机记录已切换或更新，请重新选择文件'), findsOneWidget);
    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('转存笔记：没有笔记时只提示，有笔记时按最近改动列出并交出选中的一份', (tester) async {
    await pumpPage(tester);
    Material? picked;
    await openPanel(
      tester,
      () => showNotePicker(pageContext),
      (v) => picked = v,
    );
    expect(find.text('还没有可以追加的笔记，可以先选“新建笔记”'), findsOneWidget);
    expect(picked, isNull);
    await collectResult(tester);
    await clearToasts(tester);

    // 两份笔记：后写的那份排在前面。
    await tester.runAsync(() async {
      await scope!.library.material.writeNote(
        title: '先写的笔记',
        content: '第一份正文。',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await scope!.library.material.writeNote(
        title: '后写的笔记',
        content: '第二份正文。',
      );
    });
    await openPanel(
      tester,
      () => showNotePicker(pageContext),
      (v) => picked = v,
    );
    expect(find.text('追加到哪份笔记'), findsOneWidget);
    expect(find.text('先写的笔记'), findsOneWidget);
    expect(find.text('后写的笔记'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('后写的笔记')).dy,
      lessThan(tester.getTopLeft(find.text('先写的笔记')).dy),
    );
    await tester.tap(find.text('后写的笔记'));
    await collectResult(tester);
    expect(picked, isNotNull);
    expect(picked!.title, '后写的笔记');
    expect(tester.takeException(), isNull);
  });

  testWidgets('材料选择器在没有材料时提示先导入，不打开面板', (tester) async {
    await pumpPage(tester);
    MaterialSelection? selection;
    await tester.runAsync(() async {
      selection = await showMaterialPicker(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(selection, isNull);
    expect(find.text('还没有材料，前往“记录 → 材料”导入页面'), findsOneWidget);
    expect(find.text('查找材料'), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('笔记与材料列表读不出来时提示再打开一次，选择结果为空', (tester) async {
    await pumpPage(tester);
    _replaceLibrary(material: _FailingListService(scope!.library.material));

    Material? note;
    await tester.runAsync(() async {
      note = await showNotePicker(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(note, isNull);
    expect(find.textContaining('读取笔记列表没有完成'), findsOneWidget);
    expect(find.textContaining('笔记没有改动'), findsOneWidget);
    await clearToasts(tester);

    MaterialSelection? selection;
    await tester.runAsync(() async {
      selection = await showMaterialPicker(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(selection, isNull);
    expect(find.textContaining('读取材料列表没有完成'), findsOneWidget);
    expect(find.textContaining('材料没有改动'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}

Uint8List _utf8(String text) => Uint8List.fromList(utf8.encode(text));

/// 只替换页面经 AppScope 取到的材料服务，其余服务保持原样。
void _replaceLibrary({required MaterialService material}) {
  final current = scope!.services;
  final library = current.library;
  scope!.testing.replaceServices(
    AppServices(
      chat: current.chat,
      study: current.study,
      library: LibraryServices(
        material: material,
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

/// 材料服务替身：数据代次逐次变化，用来走“导入期间本机记录已切换”那一支。
class _EpochChangingMaterialService extends MaterialService {
  _EpochChangingMaterialService(MaterialService inner)
    : _inner = inner,
      super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  final MaterialService _inner;
  int _reads = 0;

  /// 第一次读到的代次作为导入基线，之后每次都比它新一档。
  @override
  int get dataEpoch => _inner.dataEpoch + (_reads++ == 0 ? 0 : 1);
}

/// 材料服务替身：材料列表读取按失败返回，用来走选择器与笔记候选的读取失败。
class _FailingListService extends MaterialService {
  _FailingListService(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  @override
  Future<List<Material>> list({String? goalId}) async =>
      throw StateError('测试注入：材料列表读取失败');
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

/// 打不开的选择器：交给页面的失败说明由这里来的那一支。
class _ThrowingFilePicker extends FilePickerPlatform {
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
  }) async => throw StateError('测试注入：文件选择器打不开');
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
