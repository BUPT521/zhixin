// 分享导入的出口：不支持的格式、关掉页面、文件损坏、标题为空与图片超上限。
//
// 外部投递进来的内容多半不完整：格式不认识、文件已被移走、解析失败，或者在页面
// 里被用户关掉。这些出口都不写材料、不留下临时副本，并且要说明为什么没有导入。
// 这里直接调 handleIncomingShare，把每种负载单独走一遍。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/platform/share_intake_channel.dart';
import 'package:zhixin/ui/design/zhixin_select.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/share_intake_sheet.dart';
import 'package:zhixin/ui/shared/goal_picker.dart';

import '../support/app_settle.dart';
import '../support/pptx_fixture.dart';
import '../support/ui_harness.dart';
import 'image_input_support.dart';
import 'workspace_support.dart';

/// 分享接收一次调用的结果：是否真正发起了导入，以及是否已经结束。
class _ShareProbe {
  bool? result;
  bool finished = false;
}

/// 直接调用分享接收的宿主，一次只接一份负载。
class _ShareLauncher extends StatelessWidget {
  const _ShareLauncher({required this.probe, required this.payload});

  final _ShareProbe probe;
  final SharePayload payload;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: forui.FButton(
        onPress: () async {
          final accepted = await handleIncomingShare(context, payload);
          probe
            ..result = accepted
            ..finished = true;
        },
        child: const Text('接收分享'),
      ),
    ),
  );
}

void main() {
  registerWorkspaceTests();

  late _ShareProbe probe;

  setUp(() {
    probe = _ShareProbe();
  });

  Future<void> pumpShareHost(WidgetTester tester, SharePayload payload) async {
    scope = await pumpAppScope(
      tester,
      // 加高窗口，便于核对全部导入选项。
      size: const Size(390, 2400),
      home: _ShareLauncher(probe: probe, payload: payload),
    );
    await settleFrames(tester, scope);
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 300,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isNotEmpty) {
        // 弹层与页面有自己的进出动画：等它停稳再点里面的控件。
        await tester.pump(const Duration(milliseconds: 600));
        return;
      }
    }
    fail('等待界面出现超时：$finder');
  }

  Future<void> pumpUntilFinished(
    WidgetTester tester, {
    int rounds = 300,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (probe.finished) return;
    }
    fail('等待分享接收返回超时');
  }

  /// 只推进几帧，用来核对还开着的页面里的内容。
  Future<void> pumpFrames(WidgetTester tester) async {
    for (var round = 0; round < 6; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
  }

  Future<void> receive(WidgetTester tester) async {
    await tester.tap(find.text('接收分享'));
    await tester.pump();
  }

  /// 页面里的按钮可能排在滚动区下面：先滚到它，再点。
  Future<void> tapPageAction(WidgetTester tester, String label) async {
    final target = find.text(label);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pump();
  }

  Future<int> materialCount(WidgetTester tester) async {
    final count = await tester.runAsync(
      () async => (await scope!.library.material.list()).length,
    );
    return count!;
  }

  /// 页面里的标题输入框；正文预览本身也是可选的 EditableText，不能按第一个取。
  Finder titleField() => find.descendant(
    of: find.byType(forui.FTextField),
    matching: find.byType(EditableText),
  );

  File tempFile(String name, List<int> bytes) =>
      File(p.join(directory.path, name))..writeAsBytesSync(bytes);

  File tempJpeg(String name) =>
      tempFile(name, img.encodeJpg(img.Image(width: 8, height: 8)));

  testWidgets('平台报错的分享不导入，提示原因并删掉临时副本', (tester) async {
    final doc = tempFile('too-large.docx', [1, 2, 3]);
    final image = tempJpeg('share-a.jpg');
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-1',
        error: const ShareIntakeError(
          code: 'file_too_large',
          message: 'Word 文件超过 16 MB 上限',
        ),
        file: ShareDocument(path: doc.path, name: 'too-large.docx'),
        imagePaths: [image.path],
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.text('Word 文件超过 16 MB 上限'));
    await pumpUntilFinished(tester);

    expect(probe.result, isFalse, reason: '报错的分享不算发起导入');
    expect(doc.existsSync(), isFalse, reason: '文件副本要清掉');
    expect(image.existsSync(), isFalse, reason: '图片副本也要清掉');
    expect(await materialCount(tester), 0);
  });

  testWidgets('不支持的格式只给短提示，点查看后列出支持的格式', (tester) async {
    final zip = tempFile('资料.zip', [0x50, 0x4B, 3, 4]);
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-2',
        file: ShareDocument(path: zip.path, name: '资料.zip'),
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.text('暂不支持此格式'));
    await pumpUntilFinished(tester);
    final formats = find.textContaining('.pdf、.docx、.pptx、.txt、.md');
    expect(formats, findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('查看格式'));
    await tester.pumpAndSettle();
    expect(formats, findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(probe.result, isFalse);
    expect(zip.existsSync(), isFalse);
    expect(await materialCount(tester), 0);
  });

  testWidgets('关掉确认页面不算导入，材料库里什么也不多', (tester) async {
    await pumpShareHost(
      tester,
      const SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-3',
        text: '分屏拖进来的正文',
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.text('分享到知新'));
    await tester.binding.handlePopRoute();
    await pumpUntilFinished(tester);
    await pumpFrames(tester);

    expect(find.text('分享到知新'), findsNothing);
    expect(probe.result, isFalse, reason: '直接关掉页面什么也不导入');
    expect(await materialCount(tester), 0);
  });

  testWidgets('分享正文写入期间按返回不会误报取消，保存后只新增一份材料', (tester) async {
    await pumpShareHost(
      tester,
      const SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'saving-share',
        text: '等待写入的分享正文',
      ),
    );
    await receive(tester);
    await pumpUntil(tester, find.text('分享到知新'));

    late Completer<void> release;
    late Future<void> lock;
    await tester.runAsync(() async {
      final entered = Completer<void>();
      release = Completer<void>();
      lock = scope!.testing.gate.exclusive(() {
        entered.complete();
        return release.future;
      });
      await entered.future;
    });
    try {
      await tapPageAction(tester, '导入为材料');
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('分享到知新'), findsOneWidget);
      expect(probe.finished, isFalse);
    } finally {
      release.complete();
      await tester.runAsync(() => lock);
    }
    await pumpUntilFinished(tester);
    await settleFrames(tester, scope);
    expect(probe.result, isTrue);
    expect(await materialCount(tester), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('文本文件分享带入新讨论时只预填编辑框，不改材料库', (tester) async {
    final md = tempFile(
      '分享笔记.md',
      utf8.encode('# 第一章\n微积分基本定理\n\n## 第二节\n牛顿-莱布尼茨公式'),
    );
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.drag,
        deliveryId: 'delivery-4',
        file: ShareDocument(path: md.path, name: '分享笔记.md'),
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.text('分享笔记.md'));
    expect(titleField(), findsNothing);
    await tapPageAction(tester, '带入新讨论');
    await pumpUntil(tester, find.byType(DiscussionPage));
    await pumpUntilFinished(tester);

    expect(probe.result, isTrue);
    expect(md.existsSync(), isFalse, reason: '读完正文就清掉分享缓存');
    final editor = tester.widget<EditableText>(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.byType(EditableText),
      ),
    );
    expect(editor.controller.text, contains('微积分基本定理'));
    expect(await materialCount(tester), 0, reason: '带入讨论不写材料');
  });

  testWidgets('超长文本文件只预览前两万字，有标签时可以选归属', (tester) async {
    // 两万多字：预览截到 20000 字，保存时按完整片段数导入。
    final long = tempFile(
      '很长的讲义.txt',
      utf8.encode(List<String>.filled(10025, '概率').join()),
    );
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-5',
        file: ShareDocument(path: long.path, name: '很长的讲义.txt'),
      ),
    );
    // 标签在页面打开之前写进库里：页面据此列出归属选项。
    await tester.runAsync(() => scope!.testing.tasks.createGoal(title: '概率练习'));

    await receive(tester);
    await pumpUntil(tester, find.textContaining('预览前 20000 字'));
    await pumpFrames(tester);

    expect(
      find.textContaining('导入时保存全文'),
      findsOneWidget,
      reason: '截断只影响预览，导入仍按完整片段',
    );
    expect(titleField(), findsNothing);
    await tapPageAction(tester, '修改材料名称和标签');
    await pumpFrames(tester);
    expect(
      find.byType(ZhixinSelect<GoalChoice>),
      findsOneWidget,
      reason: '有标签时确认页面给出归属选择',
    );
    expect(
      tester.widget<EditableText>(titleField().first).controller.text,
      '很长的讲义',
      reason: '标题默认取文件名',
    );

    await tester.binding.handlePopRoute();
    await pumpUntilFinished(tester);
    expect(probe.result, isFalse);
    expect(long.existsSync(), isFalse);
  });

  testWidgets('标题为空时先提示填标题，不写材料也不关闭页面', (tester) async {
    await pumpShareHost(
      tester,
      const SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-6',
        text: '一段要存成材料的分享正文',
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.text('导入为材料'));
    await tapPageAction(tester, '修改材料名称');
    await pumpFrames(tester);
    await tester.enterText(titleField().first, '');
    await tester.tap(find.text('导入为材料'));
    await pumpUntil(tester, find.text('请填写材料名称。'));

    expect(find.text('分享到知新'), findsOneWidget, reason: '校验失败时页面留着');
    expect(await materialCount(tester), 0);

    await tester.binding.handlePopRoute();
    await pumpUntilFinished(tester);
    expect(probe.result, isFalse);
  });

  testWidgets('分享图文导入材料，关闭核对页后可再选，逐页保存原图和更正后的正文', (tester) async {
    final images = [tempJpeg('image1.jpg'), tempJpeg('image2.jpg')];
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'share-images',
        text: '分享的说明',
        imagePaths: [for (final file in images) file.path],
      ),
    );
    useImageReader(Future.value('纸上原文'));
    await receive(tester);
    await pumpUntil(tester, find.text('导入为材料'));
    expect(titleField(), findsNothing);
    await tapPageAction(tester, '导入为材料');
    await pumpUntil(tester, find.text('导入图片'));
    await tester.binding.handlePopRoute();
    await pumpFrames(tester);
    expect(images.every((file) => file.existsSync()), isTrue);
    await tapPageAction(tester, '导入为材料');
    await pumpUntil(tester, find.text('第 2 页'));
    await pumpUntil(tester, find.text('分享的说明\n纸上原文'));
    // 两张图依次读取，第二页可编辑时仍可能有识别请求尚未结束。
    await pumpUntil(tester, find.text('纸上原文'));
    await tester.pumpAndSettle();
    Finder field(String key) => find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(EditableText),
    );
    expect(
      tester.widget<EditableText>(field('note-title-field')).controller.text,
      '分享的说明',
    );
    expect(
      tester.widget<EditableText>(field('note-content-field')).controller.text,
      '分享的说明\n纸上原文',
    );
    await tester.enterText(field('material-page-content-1'), '核对过的第二页');
    await tester.pump();
    await tester.tap(find.text('保存'));
    await pumpUntilFinished(tester);
    final pages = await tester.runAsync(() async {
      final service = scope!.library.material;
      return service.pages((await service.list()).single.id);
    });
    expect(pages!.map((page) => page.content), ['分享的说明\n纸上原文', '核对过的第二页']);
    for (final page in pages) {
      expect(
        File(scope!.paths.resolveAsset(page.imageHash!)).existsSync(),
        isTrue,
      );
    }
    expect(images.any((file) => file.existsSync()), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('区分未收到的图片和讨论上限，图片名称在导入时核对', (tester) async {
    final images = [
      for (var index = 0; index < 3; index++) tempJpeg('many-$index.jpg'),
    ];
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-7',
        text: '${List<String>.filled(40, 'A').join()}\n第二行不该出现在标题里',
        imagePaths: [for (final image in images) image.path],
        droppedImageCount: 2,
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.textContaining('讨论只带入前 2 张图片'));
    await pumpFrames(tester);
    expect(find.textContaining('另有 2 张图片未收到'), findsOneWidget);
    expect(titleField(), findsNothing);

    await tester.binding.handlePopRoute();
    await pumpUntilFinished(tester);
    expect(probe.result, isFalse);
  });

  testWidgets('损坏的 Word 文件给出解析原因，不写半份材料', (tester) async {
    final docx = tempFile('坏掉的讲义.docx', [0x50, 0x4B, 1, 2, 3, 4]);
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.drag,
        deliveryId: 'delivery-8',
        file: ShareDocument(path: docx.path, name: '坏掉的讲义.docx'),
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.textContaining('无法读取 Word 文件'));
    await pumpUntilFinished(tester);

    expect(find.textContaining('请确认文件完整且未加密'), findsOneWidget);
    expect(probe.result, isFalse);
    expect(docx.existsSync(), isFalse, reason: '解析失败也清掉分享缓存');
    expect(await materialCount(tester), 0);
  });

  testWidgets('取消分享的 PPT 不写材料，也不保留临时文件', (tester) async {
    final ppt = tempFile('课堂演示.pptx', pptxFixture());
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'presentation-cancel',
        file: ShareDocument(path: ppt.path, name: '课堂演示.pptx'),
      ),
    );
    await receive(tester);
    await pumpUntil(tester, find.text('导入 PPT 演示文稿'));
    expect(find.text('课堂演示.pptx'), findsOneWidget);
    expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
    expect(find.text('导入材料'), findsOneWidget);
    expect(await materialCount(tester), 0);
    await tester.tap(find.text('取消'));
    await pumpUntilFinished(tester);
    expect(probe.result, isFalse);
    expect(await materialCount(tester), 0);
    expect(ppt.existsSync(), isFalse);
  });

  testWidgets('损坏的 PPT 文件给出解析原因，不写半份材料', (tester) async {
    final pptx = tempFile('坏掉的课件.pptx', [0x50, 0x4B, 9, 9, 9]);
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-9',
        file: ShareDocument(path: pptx.path, name: '坏掉的课件.pptx'),
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.textContaining('PPTX'));
    await pumpUntilFinished(tester);

    expect(probe.result, isFalse);
    expect(pptx.existsSync(), isFalse, reason: '解析失败也清掉分享缓存');
    expect(await materialCount(tester), 0);
  });

  testWidgets('文本文件已被移走时说明读不到文件，不进入确认页面', (tester) async {
    final missing = p.join(directory.path, '已经移走的笔记.txt');
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-10',
        file: ShareDocument(path: missing, name: '已经移走的笔记.txt'),
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.text('无法读取分享的文件，原文件可能已被移走'));
    await pumpUntilFinished(tester);

    expect(find.text('分享到知新'), findsNothing, reason: '读不到文件就不开确认页面');
    expect(probe.result, isFalse);
    expect(await materialCount(tester), 0);
  });

  testWidgets('PDF 文件已被移走时说明读不到文件，不进入确认页面', (tester) async {
    final missing = p.join(directory.path, '已经移走的讲义.pdf');
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-11',
        file: ShareDocument(path: missing, name: '已经移走的讲义.pdf'),
      ),
    );

    await receive(tester);
    await pumpUntil(tester, find.text('无法读取分享的文件，原文件可能已被移走'));
    await pumpUntilFinished(tester);

    expect(find.text('导入 PDF 材料'), findsNothing);
    expect(probe.result, isFalse);
    expect(await materialCount(tester), 0);
  });

  testWidgets('PDF 确认框要求先写材料名称，取消之后不解析也不写材料', (tester) async {
    final pdf = tempFile('公式手册.pdf', [1, 2, 3, 4]);
    await pumpShareHost(
      tester,
      SharePayload(
        source: ShareIntakeSource.share,
        deliveryId: 'delivery-12',
        file: ShareDocument(
          path: pdf.path,
          name: '公式手册.pdf',
          mimeType: 'application/pdf',
        ),
      ),
    );
    // 库里有标签时确认框同时列出归属选择。
    await tester.runAsync(() => scope!.testing.tasks.createGoal(title: '概率练习'));

    await receive(tester);
    await pumpUntil(tester, find.text('导入 PDF 材料'));
    expect(find.text('公式手册.pdf'), findsOneWidget);
    expect(find.textContaining('文件在本机解析，不消耗积分'), findsOneWidget);
    expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
    expect(
      find.byType(ZhixinSelect<GoalChoice>),
      findsOneWidget,
      reason: '有标签时可以选归属',
    );

    final field = titleField().first;
    await tester.enterText(field, '');
    await tester.tap(find.widgetWithText(forui.FButton, '导入为材料'));
    await pumpUntil(tester, find.text('请填写材料名称。'));

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await pumpUntilFinished(tester);
    expect(probe.result, isFalse);
    expect(await materialCount(tester), 0);
    expect(pdf.existsSync(), isFalse, reason: '读完字节就清掉分享缓存，取消不再保留');
  });
}
