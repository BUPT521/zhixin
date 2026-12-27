import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/platform/share_intake_channel.dart';
import 'package:zhixin/ui/features/capture_entry.dart' show CapturePhotoStrip;
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/home_shell.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';

import '../support/app_settle.dart';
import '../support/docx_fixture.dart';
import '../support/pptx_fixture.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();
  Map<String, Object?>? initialShare;
  late Future<bool> Function() canPresentDrag;

  setUpAll(() async {
    // 分享确认后由 PdfImport 在端侧调用 PDFium 逐页读取文字层；普通启动入口的
    // pdfrxFlutterInitialize 不在本文件搭建的 HomeShell 范围内，这里按应用层
    // PDF 用例的做法先初始化 Dart 侧绑定。
    await pdfrxInitialize();
  });

  setUp(() async {
    initialShare = null;
    canPresentDrag = () async => false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel(ShareIntakeChannel.channelName),
      (call) async {
        if (call.method == 'canPresentDrag') return canPresentDrag();
        if (call.method == 'takeInitialShare') {
          final current = initialShare;
          initialShare = null;
          return current;
        }
        return null;
      },
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(ShareIntakeChannel.channelName),
          null,
        );
  });

  Future<void> waitFor(
    WidgetTester tester,
    Finder finder, {
    int rounds = 100,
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

  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: zhixinTheme,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          builder: (context, child) => forui.FTheme(
            data: zhixinForuiTheme,
            child: forui.FToaster(
              child: AppScope(
                themeAccent: ThemePreferenceController.accent(),
                themeMode: ThemePreferenceController.mode(),
                child: child!,
              ),
            ),
          ),
          home: const HomeShell(),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
  }

  test('没有来源、来源未知或缺少投递编号时忽略分享', () {
    for (final fields in [
      {'deliveryId': 'one'},
      {'deliveryId': 'two', 'source': 'other'},
      {'source': 'share'},
      {'source': 'drag', 'deliveryId': ' '},
    ]) {
      expect(parseSharePayload({...fields, 'text': '测试内容'}), isNull);
    }
  });

  testWidgets('冷启动收到文本分享时弹出确认面板并可导入为材料', (tester) async {
    initialShare = {
      'source': 'share',
      'deliveryId': 'cold-text',
      'text': '泰勒公式带佩亚诺余项展开条件',
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('分享到知新'));

    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('带入新讨论'), findsOneWidget);
    expect(find.text('导入为材料'), findsOneWidget);
    expect(find.textContaining('同步账号数据时一并上传'), findsNothing);

    await tester.ensureVisible(find.text('导入为材料'));
    await tester.tap(find.text('导入为材料'));
    await waitFor(tester, find.byType(MaterialDetailPage));

    late List<String> titles;
    await tester.runAsync(() async {
      final list = await scope!.services.library.material.list();
      expect(list.single.sourceKind, MaterialSourceKind.text);
      expect(list.single.sourceFileHash, isNull);
      titles = [for (final m in list) m.title];
    });
    expect(titles, contains('泰勒公式带佩亚诺余项展开条件'));
  });

  testWidgets('分享长正文只排版前两万码位，保存仍使用全文', (tester) async {
    final prefix = '${'例' * 19999}📖';
    final fullText = '$prefix结尾';
    initialShare = {
      'source': 'share',
      'deliveryId': 'long-text',
      'text': fullText,
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 400));
    final preview = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(preview.data == '$prefix\n…', isTrue);
    expect(find.textContaining('预览前 20000 字'), findsOneWidget);
    await tester.ensureVisible(find.text('导入为材料'));
    await tester.tap(find.text('导入为材料'));
    await waitFor(tester, find.byType(MaterialDetailPage));
    final saved = await tester.runAsync(() async {
      final service = scope!.library.material;
      final material = (await service.list()).single;
      return (await service.pages(material.id)).single.content;
    });
    expect(saved == fullText, isTrue);
  });

  testWidgets('分享图片带入新讨论时把图片放进输入区', (tester) async {
    final photo = File('${directory.path}${Platform.pathSeparator}shared.jpg');
    photo.writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
    initialShare = {
      'source': 'share',
      'deliveryId': 'image-share',
      'text': '帮我看下这一题',
      'imagePaths': [photo.path],
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.ensureVisible(find.text('带入新讨论'));
    await tester.tap(find.text('带入新讨论'));
    await waitFor(tester, find.byType(DiscussionPage));
    expect(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.text('帮我看下这一题'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.byType(CapturePhotoStrip),
      ),
      findsOneWidget,
    );
  });

  testWidgets('冷启动分享解析不出来时不弹面板，后续有效分享仍然照常接收', (tester) async {
    // 只有空白的正文与不是字符串的图片路径：与原生宿主传来不完整的参数一样，
    // 解析结果为空，界面不弹确认面板，也不让这次失败打断后面的分享。
    initialShare = {
      'source': 'share',
      'deliveryId': 'invalid-content',
      'text': '   ',
      'imagePaths': [42],
    };
    await pumpShell(tester);
    await waitFor(tester, find.byType(HomeShell));
    for (var round = 0; round < 20; round++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('分享到知新'), findsNothing, reason: '没有可用内容就不弹确认面板');
    expect(tester.takeException(), isNull, reason: '解析失败不能变成未捕获异常');

    // 运行期再来一次有效分享：通道没有被上一次失败卡住。
    await tester.runAsync(() async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final codec = const StandardMethodCodec();
      await messenger.handlePlatformMessage(
        ShareIntakeChannel.channelName,
        codec.encodeMethodCall(
          const MethodCall('onShare', {
            'source': 'share',
            'deliveryId': 'runtime-share',
            'text': '运行期的一次分享',
          }),
        ),
        (_) {},
      );
    });
    await waitFor(tester, find.text('分享到知新'));
    expect(find.text('运行期的一次分享'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分享里的图片文件不可用时用占位图代替，不抛异常', (tester) async {
    // 宿主给的图片路径在实际读取时已经不存在：面板仍要排出来，缩略图用占位图
    // 代替，用户还能把文字带入讨论。
    initialShare = {
      'source': 'share',
      'deliveryId': 'missing-image',
      'text': '帮我看下这一题',
      'imagePaths': [
        '${directory.path}${Platform.pathSeparator}missing-share.jpg',
      ],
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('分享到知新'));
    await waitFor(
      tester,
      find.descendant(
        of: find.bySemanticsLabel('待带入的图片'),
        matching: find.byIcon(FLucideIcons.image),
      ),
    );

    expect(find.text('带入新讨论'), findsOneWidget, reason: '标记不可用的图片不影响带入文字');
    expect(tester.takeException(), isNull);
  });

  Future<void> emitChannelCall(String method, Object? arguments) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          ShareIntakeChannel.channelName,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );
  }

  Future<void> setLifecycle(
    WidgetTester tester,
    List<AppLifecycleState> states,
  ) async {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
  }

  testWidgets('在材料详情页收到分享时，回到前台再把面板盖在当前页上', (tester) async {
    await pumpShell(tester);
    await waitFor(tester, find.byType(HomeShell));
    await tester.runAsync(() async {
      final id = await scope!.library.material.create(title: '概率论讲义');
      await scope!.library.material.addPage(
        materialId: id,
        pageNo: 1,
        content: '已经校对过的原文',
      );
    });

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await settle(tester);
    await waitFor(tester, find.text('概率论讲义'));
    await tester.tap(find.text('概率论讲义'));
    await waitFor(tester, find.byType(MaterialDetailPage));

    // 从其他应用分享过来时，通道消息先于回到前台到达。此时不建面板，避免它
    // 落在详情页下面；回到前台之后再建，面板才会盖住当前页。
    await setLifecycle(tester, [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'source': 'share',
        'deliveryId': 'detail-share-1',
        'text': '详情页里收到的分享正文',
      }),
    );
    await tester.pump();
    expect(find.text('分享到知新'), findsNothing, reason: '后台不创建面板');
    final detailWhilePaused = tester.element(
      find.byType(MaterialDetailPage, skipOffstage: false),
    );
    expect(
      ModalRoute.of(detailWhilePaused)?.isCurrent,
      isTrue,
      reason: '后台不推入面板路由，详情页仍是当前页',
    );

    await setLifecycle(tester, [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('详情页里收到的分享正文'), findsWidgets);
    expect(find.text('分享到知新').hitTestable(), findsOneWidget);
    final detail = tester.element(
      find.byType(MaterialDetailPage, skipOffstage: false),
    );
    expect(ModalRoute.of(detail)?.isCurrent, isFalse, reason: '面板应当位于详情页之上');
  });

  testWidgets('纯文本分享带入新讨论时只预填编辑框，不自动发送', (tester) async {
    initialShare = {
      'source': 'share',
      'deliveryId': 'discussion-draft',
      'text': '带入讨论但不自动发出的题干',
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.ensureVisible(find.text('带入新讨论'));
    await tester.tap(find.text('带入新讨论'));
    await waitFor(tester, find.byType(DiscussionPage));
    await tester.pump(const Duration(milliseconds: 200));

    final editor = tester.widget<EditableText>(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.byType(EditableText),
      ),
    );
    expect(editor.controller.text, '带入讨论但不自动发出的题干');
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records, isEmpty, reason: '等待用户确认发送前不得写入讨论记录');
  });

  testWidgets('系统分享 PPTX 确认后写入四页材料并清理临时文件', (tester) async {
    final pptx = File('${directory.path}/shared.pptx')
      ..writeAsBytesSync(pptxFixture());
    initialShare = {
      'deliveryId': 'pptx-share-1',
      'source': 'share',
      'file': {
        'path': pptx.path,
        'name': '概率课程.pptx',
        'mimeType': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      },
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('导入 PPT 演示文稿'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('无归属'), findsNothing);
    expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '导入材料'));
    await waitFor(tester, find.byType(MaterialDetailPage));
    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials!.single.title, '概率课程');
    expect(materials.single.sourceKind, MaterialSourceKind.pptx);
    expect(materials.single.totalPages, 4);
    expect(pptx.existsSync(), isFalse);
  });

  testWidgets('单份 Word 文档分享复用片段预览，确认后保存并清理临时文件', (tester) async {
    final docxFile = File(
      '${directory.path}${Platform.pathSeparator}shared-lecture.docx',
    );
    docxFile.writeAsBytesSync(docxFixture());
    initialShare = {
      'deliveryId': 'docx-share-1',
      'source': 'share',
      'file': {
        'path': docxFile.path,
        'name': '概率讲义.docx',
        'mimeType': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      },
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('预览 Word 材料'));
    expect(find.byType(ZhixinDialogLayout), findsOneWidget);
    expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
    expect(find.textContaining('条件概率的定义是'), findsOneWidget);
    // 解析完成后即清除临时副本。
    expect(docxFile.existsSync(), isFalse);

    await tester.tap(find.text('保存材料'));
    await waitFor(tester, find.byType(MaterialDetailPage));

    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'source': 'share',
        'deliveryId': 'after-docx-import',
        'text': 'Word 保存后仍可立即接收新分享',
      }),
    );
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Word 保存后仍可立即接收新分享'), findsWidgets);

    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials, hasLength(1));
    expect(materials!.single.title, '概率讲义');
    expect(materials.single.sourceKind, MaterialSourceKind.docx);
  });

  testWidgets('取消拖入的 Word 文档预览时不写入材料并清除临时文件', (tester) async {
    final docxFile = File(
      '${directory.path}${Platform.pathSeparator}dropped-cancel.docx',
    );
    docxFile.writeAsBytesSync(docxFixture());
    await pumpShell(tester);
    await waitFor(tester, find.byType(HomeShell));

    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'deliveryId': 'docx-drop-cancel',
        'source': 'drag',
        'file': {
          'path': docxFile.path,
          'name': '取消导入.docx',
          'mimeType': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        },
      }),
    );
    await waitFor(tester, find.text('预览 Word 材料'));
    await tester.tap(find.text('取消'));
    await settle(tester);

    expect(docxFile.existsSync(), isFalse);
    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials, isEmpty);
  });

  testWidgets('Markdown 拖拽预览和保存均沿用分享文件名，缓存副本可以用短后缀', (tester) async {
    const sharedName = '高数讲义.MarkDown';
    final mdFile = File(
      '${directory.path}${Platform.pathSeparator}dropped-notes.md',
    );
    final original = utf8.encode(
      '\uFEFF# 第一章\r\n微积分基本定理\r\n\r\n## 第二节\r\n牛顿-莱布尼茨公式\r\n',
    );
    mdFile.writeAsBytesSync(original);
    await pumpShell(tester);
    await waitFor(tester, find.byType(HomeShell));

    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'deliveryId': 'md-drop-1',
        'source': 'drag',
        'text': '不应当覆盖纯文本预览的额外文案',
        'file': {
          'path': mdFile.path,
          'name': sharedName,
          'mimeType': 'text/markdown',
        },
      }),
    );
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('拖入文本文件'), findsNothing);
    expect(find.textContaining('带入讨论只预填正文'), findsOneWidget);
    expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
    expect(find.text(sharedName), findsOneWidget);
    expect(find.text('2 个片段'), findsOneWidget);
    expect(find.textContaining('# 第一章\n微积分基本定理'), findsOneWidget);
    expect(mdFile.existsSync(), isFalse);

    await tester.ensureVisible(find.text('导入为材料'));
    await tester.tap(find.text('导入为材料'));
    await waitFor(tester, find.byType(MaterialDetailPage));
    await waitFor(
      tester,
      find.byKey(const ValueKey('material-page-markdown-1')),
    );

    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'source': 'share',
        'deliveryId': 'after-md-material-import',
        'text': 'Markdown 保存后仍可立即接收新分享',
      }),
    );
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Markdown 保存后仍可立即接收新分享'), findsWidgets);

    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials!.single.title, '高数讲义');
    expect(materials.single.sourceKind, MaterialSourceKind.markdown);
    expect(materials.single.sourceFileName, sharedName);
    expect(
      await tester.runAsync(
        () => scope!.testing.materials.sourceFileBytes(materials.single.id),
      ),
      orderedEquals(original),
    );
    expect(materials.single.pageCount, 2);
  });

  testWidgets('超限或格式错误时给出说明并保留首页未提交草稿，拖拽悬停提示可正常显示与收起', (tester) async {
    await pumpShell(tester);
    await waitFor(tester, find.byType(NowPage));

    final homeEditor = find.descendant(
      of: find.byType(NowPage),
      matching: find.byType(EditableText),
    );
    await tester.enterText(homeEditor, '切到浏览器前还没发出的草稿');
    await tester.pump();

    await tester.runAsync(() => emitChannelCall('onDragActive', true));
    await tester.pump();
    expect(find.text('松开以带入或导入知新'), findsOneWidget);

    await tester.runAsync(() => emitChannelCall('onDragActive', false));
    await tester.pump();
    expect(find.text('松开以带入或导入知新'), findsNothing);

    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'deliveryId': 'drag-error-1',
        'source': 'drag',
        'error': {'code': 'file_too_large', 'message': 'Word 文件超过 16 MB 上限'},
      }),
    );
    await waitFor(tester, find.text('Word 文件超过 16 MB 上限'));
    expect(find.text('分享到知新'), findsNothing);
    expect(
      tester.widget<EditableText>(homeEditor).controller.text,
      '切到浏览器前还没发出的草稿',
    );
  });

  testWidgets('可见分屏失焦时依次确认拖拽，普通分享等到恢复焦点', (tester) async {
    await pumpShell(tester);
    await setLifecycle(tester, [AppLifecycleState.inactive]);
    canPresentDrag = () async => true;

    Future<void> send(String source, String text) async {
      await tester.runAsync(
        () => emitChannelCall('onShare', {
          'deliveryId': text,
          'source': source,
          'text': text,
        }),
      );
    }

    await send('share', '待恢复的分享');
    await send('drag', '第一段拖拽');
    await send('drag', '第二段拖拽');
    await send('drag', '第一段拖拽');
    for (final text in ['第一段拖拽', '第二段拖拽']) {
      await tester.pumpAndSettle();
      expect(find.text(text).hitTestable(), findsWidgets);
      expect(find.text('分享到知新'), findsOneWidget);
      expect(find.text('待恢复的分享'), findsNothing);
      await tester.binding.handlePopRoute();
    }
    await tester.pumpAndSettle();
    expect(find.text('分享到知新'), findsNothing);
    await setLifecycle(tester, [AppLifecycleState.resumed]);
    await waitFor(tester, find.text('待恢复的分享'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('分享到知新'), findsNothing);
    expect(
      await tester.runAsync(() => scope!.library.material.list()),
      isEmpty,
    );
  });

  testWidgets('锁屏或窗口不可见时拖拽仍需等待前台', (tester) async {
    await pumpShell(tester);
    await setLifecycle(tester, [AppLifecycleState.inactive]);
    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'deliveryId': 'locked',
        'source': 'drag',
        'text': '等待解锁',
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('分享到知新'), findsNothing);
    await setLifecycle(tester, [AppLifecycleState.resumed]);
    await waitFor(tester, find.text('等待解锁'));
  });

  testWidgets('分屏可见性查询期间进入后台，过期的查询结果不能打开确认页', (tester) async {
    await pumpShell(tester);
    await setLifecycle(tester, [AppLifecycleState.inactive]);
    final visibility = Completer<bool>();
    var checking = false;
    canPresentDrag = () {
      checking = true;
      return visibility.future;
    };
    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'deliveryId': 'background',
        'source': 'drag',
        'text': '后台拖拽',
      }),
    );
    await tester.pump();
    expect(checking, isTrue);
    await setLifecycle(tester, [
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    visibility.complete(true);
    await tester.pump();
    final shell = tester.element(find.byType(HomeShell, skipOffstage: false));
    expect(ModalRoute.of(shell)?.isCurrent, isTrue);
    await setLifecycle(tester, [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await waitFor(tester, find.text('后台拖拽'));
  });

  testWidgets('确认面板打开时连续分享，取消后仍能依次确认其余内容', (tester) async {
    await pumpShell(tester);
    await waitFor(tester, find.byType(HomeShell));

    Future<void> share(String text) async {
      await tester.runAsync(
        () => emitChannelCall('onShare', {
          'deliveryId': text,
          'source': 'share',
          'text': text,
        }),
      );
    }

    await share('第一段正文');
    await waitFor(tester, find.text('第一段正文'));
    await share('第二段正文');
    await share('第三段正文');
    await share('第二段正文');
    for (final text in ['第一段正文', '第二段正文', '第三段正文']) {
      await waitFor(tester, find.text(text));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('分享到知新'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
    expect(find.text('分享到知新'), findsNothing);
    expect(
      await tester.runAsync(() => scope!.library.material.list()),
      isEmpty,
    );
  });

  testWidgets('重复投递与再次拖拽均不重复导入', (tester) async {
    await pumpShell(tester);
    await waitFor(tester, find.byType(HomeShell));

    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'deliveryId': 'dup-id-1',
        'source': 'drag',
        'text': '重复投递检查内容',
      }),
    );
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 400));

    // 打开面板期间收到相同内容或相同投递编号的重复广播：不得再弹第二次。
    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'deliveryId': 'dup-id-1',
        'source': 'drag',
        'text': '重复投递检查内容',
      }),
    );
    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'deliveryId': 'dup-id-2',
        'source': 'drag',
        'text': '重复投递检查内容',
      }),
    );

    await tester.ensureVisible(find.text('导入为材料'));
    await tester.tap(find.text('导入为材料'));
    await waitFor(tester, find.byType(MaterialDetailPage));
    for (var round = 0; round < 6; round++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('分享到知新'), findsNothing);
    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials, hasLength(1));
  });

  testWidgets('导入材料打开详情页后，再次分享仍立即弹出确认面板', (tester) async {
    initialShare = {
      'source': 'share',
      'deliveryId': 'while-material-open-1',
      'text': '第一次分享并导入材料',
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(find.text('导入为材料'));
    await tester.tap(find.text('导入为材料'));
    await waitFor(tester, find.byType(MaterialDetailPage));
    await tester.pump(const Duration(milliseconds: 300));

    // 用户还停留在第一次分享打开的材料详情页时，又从其他应用分享了一份新内容。
    // 接收流程此时必须已经释放，不能等用户先退出详情页才显示第二次的面板。
    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'source': 'share',
        'deliveryId': 'while-material-open-2',
        'text': '停留在材料详情页时收到的第二次分享',
      }),
    );
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('分享到知新').hitTestable(), findsOneWidget);
    expect(find.textContaining('第二次分享'), findsWidgets);
    expect(
      find.byType(MaterialDetailPage, skipOffstage: false),
      findsOneWidget,
      reason: '详情页仍保留在面板下方，不需要先退出',
    );
  });

  File copyPdfFixture(String fileName) {
    final file = File('${directory.path}${Platform.pathSeparator}$fileName');
    file.writeAsBytesSync(
      File('test/fixtures/light_parse_sample.pdf').readAsBytesSync(),
    );
    return file;
  }

  testWidgets('单份 PDF 分享确认后按页导入材料并清理分享缓存', (tester) async {
    final pdfFile = copyPdfFixture('shared-lecture.pdf');
    initialShare = {
      'deliveryId': 'pdf-share-1',
      'source': 'share',
      'file': {
        'path': pdfFile.path,
        'name': '概率讲义.pdf',
        'mimeType': 'application/pdf',
      },
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('导入 PDF 材料'));

    expect(find.text('概率讲义.pdf'), findsOneWidget);
    expect(find.textContaining('大小 '), findsOneWidget);
    expect(find.textContaining('文件在本机解析，不消耗积分'), findsOneWidget);
    expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
    // 确认前保留磁盘副本，避免将整本 PDF 长时间放在内存里。
    expect(pdfFile.existsSync(), isTrue);

    await tester.ensureVisible(find.text('导入为材料'));
    await tester.tap(find.text('导入为材料'));
    await waitFor(tester, find.byType(MaterialDetailPage), rounds: 200);

    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials, hasLength(1));
    expect(materials!.single.sourceKind, MaterialSourceKind.pdf);
    expect(materials.single.pageCount, greaterThan(0));
    expect(materials.single.title, '概率讲义');
    expect(pdfFile.existsSync(), isFalse);
  });

  testWidgets('分屏失焦时取消 PDF 拖拽导入不写材料并清理分享缓存', (tester) async {
    final pdfFile = copyPdfFixture('dropped-cancel.pdf');
    await pumpShell(tester);
    await waitFor(tester, find.byType(HomeShell));
    canPresentDrag = () async => true;
    await setLifecycle(tester, [AppLifecycleState.inactive]);

    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'deliveryId': 'pdf-drop-cancel',
        'source': 'drag',
        'file': {
          'path': pdfFile.path,
          'name': '取消导入.pdf',
          'mimeType': 'application/pdf',
        },
      }),
    );
    await waitFor(tester, find.text('导入 PDF 材料'));
    await tester.tap(find.text('取消'));
    await settle(tester);
    await setLifecycle(tester, [AppLifecycleState.resumed]);

    expect(pdfFile.existsSync(), isFalse);
    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials, isEmpty);
  });

  testWidgets('分屏读取 PDF 期间锁屏，解锁回到前台后才确认', (tester) async {
    final pdfFile = copyPdfFixture('dropped-lock.pdf');
    await pumpShell(tester);
    await setLifecycle(tester, [AppLifecycleState.inactive]);
    var visible = true;
    var checkedAfterRead = false;
    canPresentDrag = () async {
      if (visible) {
        visible = false;
        return true;
      }
      checkedAfterRead = true;
      return false;
    };
    await tester.runAsync(
      () => emitChannelCall('onShare', {
        'source': 'drag',
        'deliveryId': 'pdf-lock',
        'file': {'path': pdfFile.path, 'name': '待确认.pdf'},
      }),
    );
    await settle(tester);
    expect(find.text('导入 PDF 材料'), findsNothing);
    expect(checkedAfterRead, isTrue);
    await setLifecycle(tester, [AppLifecycleState.resumed]);
    await waitFor(tester, find.text('导入 PDF 材料'));
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(pdfFile.existsSync(), isFalse);
    expect(
      await tester.runAsync(() => scope!.library.material.list()),
      isEmpty,
    );
  });

  testWidgets('重复投递同一份 PDF 只导入一次', (tester) async {
    final pdfFile = copyPdfFixture('dropped-duplicate.pdf');
    // 第二次广播换用另一个缓存副本：原生每次投递都会复制到新路径，投递编号相同
    // 时仍应被通道按编号丢弃；如果去重失效，第二个确认面板会带着这份副本出现。
    final duplicateFile = copyPdfFixture('dropped-duplicate-2.pdf');
    await pumpShell(tester);
    await waitFor(tester, find.byType(HomeShell));

    Map<String, Object?> payload(String path) => {
      'deliveryId': 'pdf-duplicate-1',
      'source': 'drag',
      'file': {'path': path, 'name': '重复导入.pdf', 'mimeType': 'application/pdf'},
    };
    await tester.runAsync(
      () => emitChannelCall('onShare', payload(pdfFile.path)),
    );
    await waitFor(tester, find.text('导入 PDF 材料'));
    await tester.runAsync(
      () => emitChannelCall('onShare', payload(duplicateFile.path)),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('导入 PDF 材料'), findsOneWidget, reason: '相同投递编号不得再开第二个面板');

    await tester.ensureVisible(find.text('导入为材料'));
    await tester.tap(find.text('导入为材料'));
    await waitFor(tester, find.byType(MaterialDetailPage), rounds: 200);
    // 第一份导入完成之后，同一个投递编号的副本不得再次弹出确认面板。
    for (var round = 0; round < 10; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
    expect(find.text('导入 PDF 材料'), findsNothing, reason: '重复投递不得再次确认');

    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials, hasLength(1));
    expect(materials!.single.sourceKind, MaterialSourceKind.pdf);
    expect(duplicateFile.existsSync(), isTrue, reason: '重复投递的副本没有被读取');
  });
}
