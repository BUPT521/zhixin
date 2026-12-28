import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/features/about_page.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/camera_capture_page.dart';
import 'package:zhixin/ui/features/cloud_backup_page.dart';
import 'package:zhixin/ui/features/developer_page.dart';
import 'package:zhixin/ui/features/discussion_draft.dart';
import 'package:zhixin/ui/features/embedding_settings_page.dart';
import 'package:zhixin/ui/features/feedback_page.dart';
import 'package:zhixin/ui/features/legal_document.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/memory_page.dart';
import 'package:zhixin/ui/features/model_api_keys_page.dart';
import 'package:zhixin/ui/features/navigation.dart';
import 'package:zhixin/ui/features/question_crop_page.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/features/settings_page.dart';
import 'package:zhixin/ui/features/trash_page.dart';
import 'package:zhixin/ui/shared/space_switch_guard.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 导航入口：每个页面只经由 `navigation.dart` 打开，入口把参数原样带过去，
/// 取图与框选以全屏对话框打开，宽屏右栏的页面由同一处直接构造。
void main() {
  registerWorkspaceTests();

  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    navigator = GlobalKey<NavigatorState>();
    useFakeSecureStorage();
  });

  Future<void> pumpEntries(
    WidgetTester tester,
    List<({String label, Future<void> Function(BuildContext context) open})>
    entries,
  ) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 1200),
      home: _EntriesHost(entries: entries),
    );
    await tester.pump();
  }

  /// 点一个入口，等路由推进之后核对落到的页面，再退回来。
  Future<void> openAndExpect(
    WidgetTester tester,
    String label,
    Type page, {
    bool fullscreenDialog = false,
  }) async {
    await tester.tap(find.byKey(ValueKey(label)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(page), findsOneWidget, reason: '入口「$label」');
    if (fullscreenDialog) {
      final route = ModalRoute.of(tester.element(find.byType(page)));
      expect(
        (route! as PageRoute<void>).fullscreenDialog,
        isTrue,
        reason: '入口「$label」以全屏对话框打开',
      );
    }
    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('设置与关于类入口各自推到对应页面', (tester) async {
    await pumpEntries(tester, [
      (label: '设置', open: openSettings),
      (label: '开发者模式', open: openDeveloperSettings),
      (label: '模型密钥', open: openModelApiKeys),
      (label: '语义索引', open: openEmbeddingSettings),
      (label: '反馈', open: openFeedback),
      (label: '关于', open: openAbout),
    ]);

    await openAndExpect(tester, '设置', SettingsPage);
    await openAndExpect(tester, '开发者模式', DeveloperPage);
    await openAndExpect(tester, '模型密钥', ModelApiKeysPage);
    await openAndExpect(tester, '语义索引', EmbeddingSettingsPage);
    await openAndExpect(tester, '反馈', FeedbackPage);
    await openAndExpect(tester, '关于', AboutPage);
    expect(tester.takeException(), isNull);
  });

  testWidgets('内容、备份与账号入口各自推到对应页面', (tester) async {
    await pumpEntries(tester, [
      (label: '学习记忆', open: openMemory),
      (label: '回收站', open: openTrash),
      (label: '云端备份', open: openCloudBackup),
      (label: '账号', open: (context) => openAccount(context)),
      (label: '重新登录', open: (context) => openAccount(context, reset: true)),
      (
        label: '用户须知',
        open: (context) => openUserTerms(context, allowAgree: false),
      ),
      (label: '隐私政策', open: openPrivacyPolicy),
    ]);

    await openAndExpect(tester, '学习记忆', MemoryPage);
    await openAndExpect(tester, '回收站', TrashPage);
    await openAndExpect(tester, '云端备份', CloudBackupPage);
    await openAndExpect(tester, '账号', AccountPage);
    // 找回密码的入口直接落在同一页上，初始表单不同；这里只核对没有另开一页。
    await openAndExpect(tester, '重新登录', AccountPage);
    await openAndExpect(tester, '用户须知', LegalDocumentPage);
    await openAndExpect(tester, '隐私政策', LegalDocumentPage);
    expect(tester.takeException(), isNull);
  });

  testWidgets('查找入口没有传回调时仍打开查找页', (tester) async {
    await pumpEntries(tester, [(label: '查找', open: openSearchPage)]);

    await openAndExpect(tester, '查找', SearchPage);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取图与框选入口以全屏对话框打开', (tester) async {
    await pumpEntries(tester, [
      (label: '相机', open: openCameraCapture),
      (
        label: '框选',
        open: (context) => openQuestionCrop(
          context,
          sourcePath: 'missing-source.png',
          outputDir: 'missing-output',
          allowRetake: true,
        ),
      ),
    ]);

    await openAndExpect(
      tester,
      '相机',
      CameraCapturePage,
      fullscreenDialog: true,
    );
    await openAndExpect(tester, '框选', QuestionCropPage, fullscreenDialog: true);
    expect(tester.takeException(), isNull);
  });

  test('宽屏右栏的页面入口直接构造对应的页面', () {
    expect(questionDetailPane('q-1'), isA<SpaceSwitchGuard>());
    expect(
      questionDetailPane('q-1', freshAttempt: true),
      isA<SpaceSwitchGuard>(),
    );
    expect(materialDetailPane('m-1'), isA<SpaceSwitchGuard>());
    expect(discussionDetailPane('c-1'), isA<SpaceSwitchGuard>());

    final draft = QuestionEntryDraft();
    addTearDown(draft.dispose);
    var jumped = 0;
    final reader = sourceReader(
      'm-1',
      page: 2,
      quote: '原文一句',
      verified: true,
      jump: 3,
      draft: draft,
      onPage: (page) => jumped = page,
    );
    expect(reader, isA<MaterialDetailPage>());
    // 同一份材料换一次定位要重建阅读区，键由材料编号与跳转序号组成。
    expect(reader.key, const ValueKey(('m-1', 3)));
    final widget = reader as MaterialDetailPage;
    expect(widget.materialId, 'm-1');
    expect(widget.pageFrom, 2);
    expect(widget.pageTo, isNull);
    expect(widget.citationQuote, '原文一句');
    expect(widget.citationVerified, isTrue);
    widget.onPage?.call(4);
    expect(jumped, 4);
  });
}

/// 把一组导航入口摆成一列按钮，点按就在应用根的 context 下调对应的入口。
class _EntriesHost extends StatelessWidget {
  const _EntriesHost({required this.entries});

  final List<({String label, Future<void> Function(BuildContext context) open})>
  entries;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: ListView(
        children: [
          for (final entry in entries)
            TextButton(
              key: ValueKey(entry.label),
              onPressed: () => unawaited(entry.open(context)),
              child: Text(entry.label),
            ),
        ],
      ),
    ),
  );
}
