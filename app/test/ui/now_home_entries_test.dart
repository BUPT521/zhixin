import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/features/camera_capture_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/features/study_surface.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 对话首屏的入口与状态：起步动作、输入条与加号的去向，待办空态与到期复习行，
/// 以及每分钟重算一次的问候。
void main() {
  registerWorkspaceTests();

  late FilePickerPlatform previousFilePicker;
  setUp(() {
    previousFilePicker = FilePickerPlatform.instance;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(StudySurface.channel, (call) async {
          return call.method == 'prepareCamera' ? 'camera' : null;
        });
  });
  tearDown(() {
    FilePickerPlatform.instance = previousFilePicker;
  });

  Finder composerInput() => find.descendant(
    of: find.byKey(const ValueKey('now-composer-input')),
    matching: find.byType(EditableText),
  );

  bool inputFocused(WidgetTester tester) =>
      tester.widget<EditableText>(composerInput()).focusNode.hasFocus;

  int tabIndex(WidgetTester tester) =>
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index;

  double scrollOffset(WidgetTester tester) => tester
      .widget<CustomScrollView>(find.byKey(const PageStorageKey('now-scroll')))
      .controller!
      .offset;

  /// 短提示只挂几秒；`settle` 结尾会把它推进到收起，所以看提示时只推进几帧。
  Future<void> pumpBrief(WidgetTester tester) async {
    for (var round = 0; round < 12; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }

  /// 取图与框选都在页面里连着走好几步，把相机页退回来之后首屏还在。
  Future<void> openCameraThenBack(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('now-start-photo')));
    await settle(tester);
    expect(find.byType(CameraCapturePage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(CameraCapturePage), findsNothing);
    expect(find.byType(NowPage), findsOneWidget);
  }

  testWidgets('空库的“拍一道题”打开相机，退回来仍停在首屏', (tester) async {
    await openApp(tester, size: const Size(390, 1200));

    expect(find.text('想从哪里开始？'), findsOneWidget);
    expect(find.text('拍照提问，可直接发图'), findsNothing);
    expect(find.text('在下方输入框提问'), findsNothing);
    await openCameraThenBack(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空库“导入材料”直接打开导入菜单，取消不创建材料', (tester) async {
    await openApp(tester, size: const Size(390, 1200));

    await tester.tap(find.byKey(const ValueKey('now-start-import')));
    await settle(tester);

    expect(tabIndex(tester), 1);
    final records = tester.widget<RecordsPage>(find.byType(RecordsPage));
    expect(records.request.value.tab, RecordsTab.materials);
    expect(find.byKey(const ValueKey('material-import-paste')), findsOneWidget);
    expect(find.byKey(const ValueKey('material-import-pdf')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text(emptyMaterials), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('有记录时直接打开导入，取消后保留原问题且不重复弹出', (tester) async {
    await openApp(tester, size: const Size(390, 920));
    await tester.runAsync(
      () => scope!.testing.conversations.create(title: '上次的讨论'),
    );
    await settle(tester);
    await tester.enterText(composerInput(), '等我找到原文再问');
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('now-guide-import')));
    await settle(tester);
    final paste = find.byKey(const ValueKey('material-import-paste'));
    expect(paste, findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    for (final label in [tabDialogue, tabLearning, tabDialogue]) {
      await tester.tap(
        find.descendant(
          of: find.byType(ZhixinBottomBar),
          matching: find.text(label),
        ),
      );
      await settle(tester);
      expect(paste, findsNothing);
    }
    expect(find.text('等我找到原文再问'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空库“直接问一个问题”与空输入条按发送都把焦点放回输入条', (tester) async {
    await openApp(tester, size: const Size(390, 1200));

    expect(inputFocused(tester), isFalse);
    await tester.tap(find.byKey(const ValueKey('now-start-ask')));
    await settle(tester);
    expect(inputFocused(tester), isTrue);

    await tester.tap(composerInput());
    await tester.enterText(composerInput(), '   ');
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);

    await tester.testTextInput.receiveAction(TextInputAction.send);
    await settle(tester);
    expect(inputFocused(tester), isTrue);
    expect(find.byType(DiscussionPage), findsNothing, reason: '只有空白字符不算一个问题');
    expect(tester.takeException(), isNull);
  });

  testWidgets('已有记录时提问只聚焦，不覆盖草稿或自动发送', (tester) async {
    await openApp(tester);
    await tester.runAsync(
      () => scope!.testing.conversations.create(title: '已有记录'),
    );
    await settle(tester);
    await tester.enterText(composerInput(), '保留这段没有发出的文字');
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(tester);
    expect(inputFocused(tester), isFalse);
    await tester.tap(find.byKey(const ValueKey('now-guide-ask')));
    await settle(tester);
    expect(inputFocused(tester), isTrue);
    expect(find.text('保留这段没有发出的文字'), findsOneWidget);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(
      await tester.runAsync(() => scope!.study.continueLast.load()),
      hasLength(1),
    );
  });

  testWidgets('快速提问返回后重新输入相同文字，旧问题落库不清除新草稿', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    const question = '这一步如何推导？';
    await tester.enterText(composerInput(), question);
    await tester.pump();

    // 暂停写入，让用户在首条消息保存完成之前返回并重写问题。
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
      await tester.tap(find.byKey(const ValueKey('now-composer-send')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(DiscussionPage), findsOneWidget);
      await tester.pump();
      expect(find.bySemanticsLabel('正在保存问题'), findsOneWidget);
      expect(find.bySemanticsLabel('停止生成'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(DiscussionPage), findsNothing);
      await tester.enterText(composerInput(), '');
      await tester.enterText(composerInput(), question);
    } finally {
      release.complete();
      await tester.runAsync(() => lock);
    }
    await settle(tester);
    // 返回后页面上没有生成按钮。等本轮的保存状态写回，核对迟到的写入也没有清空新草稿。
    final record = await tester.runAsync(
      () async => (await scope!.chat.discussion.records()).single,
    );
    final id = record!.id;
    final conversations = scope!.testing.conversations;
    for (var i = 0; i < 100; i++) {
      final done = await tester.runAsync(
        () async => (await conversations.messages(id)).length >= 2,
      );
      if (done == true) break;
      await tester.pump(const Duration(milliseconds: 20));
      await advanceAsync(
        tester,
        scope!.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
    final messages = await tester.runAsync(() => conversations.messages(id));
    expect(messages, hasLength(2));
    expect(messages!.first.content, question);
    expect(
      tester.widget<EditableText>(composerInput()).controller.text,
      question,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('加号抽屉取消时留在首屏，输入框里的文字不丢', (tester) async {
    await openApp(tester, size: const Size(390, 1200));

    await tester.enterText(composerInput(), '还没想好怎么问');
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('now-composer-add')));
    await settle(tester);
    expect(find.text('添加内容'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);

    // 点遮罩收起抽屉：这一次没有选来源，首屏与草稿都还在。
    await tester.tapAt(const Offset(20, 20));
    await settle(tester);
    expect(find.text('添加内容'), findsNothing);
    expect(
      tester.widget<EditableText>(composerInput()).controller.text,
      '还没想好怎么问',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('加号里选相册但取图失败时给一句换一张再试的说明', (tester) async {
    await openApp(tester, size: const Size(390, 1200));

    await tester.tap(find.byKey(const ValueKey('now-composer-add')));
    await settle(tester);
    await tester.tap(find.text('从相册选择'));
    await pumpBrief(tester);

    expect(find.text('这张图片没有读取成功，可以换一张再试。'), findsOneWidget);
    expect(find.byType(CameraCapturePage), findsNothing);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加号里选文件但选择器打不开时说明这次提问没有变动', (tester) async {
    FilePickerPlatform.instance = _ThrowingFilePicker();
    await openApp(tester, size: const Size(390, 1200));

    await tester.tap(find.byKey(const ValueKey('now-composer-add')));
    await settle(tester);
    await tester.tap(find.text('从文件选择'));
    await pumpBrief(tester);

    expect(find.text('打开文件选择器没有完成，请重试。'), findsOneWidget);
    expect(find.byType(NowPage), findsOneWidget);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('输入条右侧的相机按钮直接去取图', (tester) async {
    await openApp(tester, size: const Size(390, 1200));

    await tester.tap(find.byKey(const ValueKey('now-composer-camera')));
    await settle(tester);
    expect(find.byType(CameraCapturePage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(CameraCapturePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('库非空时引导卡里的“拍一道题”也打开相机', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    await tester.runAsync(() => scope!.library.material.create(title: '概率论讲义'));
    await settle(tester);

    expect(find.byKey(const ValueKey('now-dialogue-guide')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('now-guide-photo')));
    await settle(tester);
    expect(find.byType(CameraCapturePage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(CameraCapturePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('库非空但没有待办时可以直接添加，不提示补填', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    await tester.runAsync(() => scope!.library.material.create(title: '概率论讲义'));
    await settle(tester);

    expect(find.byKey(const ValueKey('now-todo-section')), findsOneWidget);
    expect(find.text('添加待办'), findsOneWidget);
    expect(find.byKey(const ValueKey('now-todo-add')), findsOneWidget);
    // 没有讨论时最近讨论整节不出现。
    expect(find.byKey(const ValueKey('now-recent-section')), findsNothing);
    tester.semantics.tap(find.semantics.byLabel('添加待办'));
    await settle(tester);
    expect(find.text('新建待办'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('到期的复习题按题目列进待办，点一行进题目页', (tester) async {
    final now = DateTime(2026, 11, 10, 10);
    await openApp(tester, size: const Size(390, 1200), clock: () => now);
    final questionId = await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '泰勒展开的余项');
      // 直接改到期时间：capture 写的是未到期的新题，这里造一道已经过了复习时间的。
      await updateRow(
        scope!.testing.db,
        'question',
        {
          'next_review_at': formatDateTime(
            now.subtract(const Duration(days: 2)),
          ),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      // 再收一道题：题目表有写入，首屏整份重读一次，上面改的到期时间才读得到。
      await scope!.chat.learning.capture(stem: '另一道还没到期的题');
      return id;
    });
    await settle(tester);

    expect(find.text('泰勒展开的余项'), findsOneWidget);
    expect(find.text('复习建议'), findsOneWidget);
    expect(find.text('建议复习日：11月8日'), findsOneWidget);
    expect(find.textContaining('过期'), findsNothing);
    expect(find.text('另一道还没到期的题'), findsNothing, reason: '没有到期的题不进待办');

    await tester.tap(find.text('泰勒展开的余项'));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      questionId,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('最近讨论的“全部”切到学习库的讨论页签', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    await tester.runAsync(
      () => scope!.testing.conversations.create(title: '泰勒展开的余项'),
    );
    await settle(tester);

    expect(find.byKey(const ValueKey('now-recent-section')), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('查看全部讨论')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    await tester.tap(find.byKey(const ValueKey('now-recent-all')));
    await settle(tester);

    expect(tabIndex(tester), 1);
    final records = tester.widget<RecordsPage>(find.byType(RecordsPage));
    expect(records.request.value.tab, RecordsTab.discussions);
    expect(tester.takeException(), isNull);
  });

  testWidgets('停在对话栏再点一次对话回到顶部，跨过一分钟仍照常重读', (tester) async {
    await openApp(tester, size: const Size(390, 700));
    await tester.runAsync(() async {
      for (var index = 0; index < 8; index++) {
        await scope!.testing.tasks.createItem(title: '待办 $index');
      }
    });
    await settle(tester);

    await tester.drag(
      find.byKey(const PageStorageKey('now-scroll')),
      const Offset(0, -160),
    );
    await settle(tester);
    expect(scrollOffset(tester), greaterThan(0));

    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text(tabDialogue),
      ),
    );
    await settle(tester);
    expect(scrollOffset(tester), 0);
    expect(tabIndex(tester), 0, reason: '再点当前栏只回到顶部，不换栏');

    // 定时重读只在应用回到前台时发生：先让生命周期停在 resumed，再跨过一分钟。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('学习库空态里的“去对话提问”切回对话栏', (tester) async {
    await openApp(tester, size: const Size(390, 1200));

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    expect(tabIndex(tester), 1);

    await tester.tap(find.text('去对话提问'));
    await settle(tester);
    expect(tabIndex(tester), 0);
    expect(find.text('想从哪里开始？'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// 打不开的选择器：交给页面的失败说明由这一支给出。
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
