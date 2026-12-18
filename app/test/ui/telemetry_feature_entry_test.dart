import 'package:flutter_test/flutter_test.dart';
import 'package:file_picker/file_picker.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/active_report_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/features/cloud_backup_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/memory_page.dart';
import 'package:zhixin/ui/features/navigation.dart' show openPlanItem;
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/plan_page.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 八项功能的使用位统一按“进入功能入口”记录（ADR-0139）。逐项从真实入口进入，
/// 核对只记下对应功能；以后移动页面或把记录挪回成功回调时，这些用例会失败。
void main() {
  registerWorkspaceTests();

  late FakeServer server;
  late FilePickerPlatform previousFilePicker;
  setUp(() {
    useFakeSecureStorage();
    server = FakeServer();
    previousFilePicker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _CancelFilePicker();
  });
  tearDown(() {
    FilePickerPlatform.instance = previousFilePicker;
  });

  /// 装上只记录功能入口调用的上报替身，不读写本机统计文件，也不发网络请求。
  void installRecorder(List<String> entries) {
    final current = scope!.services;
    final account = current.account;
    scope!.testing.replaceServices(
      AppServices(
        chat: current.chat,
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: current.settings,
        data: current.data,
        account: AccountServices(
          account: account.account,
          backups: account.backups,
          sync: account.sync,
          activeReport: _RecordingActiveReport(account.activeReport, entries),
          updates: account.updates,
          feedback: account.feedback,
        ),
      ),
    );
  }

  Future<void> openWithRecorder(
    WidgetTester tester,
    List<String> entries, {
    DateTime Function()? clock,
    Size size = const Size(390, 1400),
  }) async {
    await openApp(tester, clock: clock, size: size);
    installRecorder(entries);
  }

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

  Future<void> signIn(WidgetTester tester) async {
    await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.register(
        identifier: 'telemetry-entry@example.com',
        password: 'password123',
        code: '123456',
      );
      await account.setAutoSync(false);
    });
    await tester.tap(find.text(tabMine).last);
    await settle(tester);
    await pumpUntil(tester, find.text('立即同步'));
  }

  testWidgets('打开查找页记 search', (tester) async {
    final entries = <String>[];
    await openWithRecorder(tester, entries);

    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);

    expect(find.byType(SearchPage), findsOneWidget);
    expect(entries, ['search']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('进入学习库页签每次记一次 records', (tester) async {
    final entries = <String>[];
    await openWithRecorder(tester, entries);
    expect(entries, isEmpty, reason: '今天页不是学习库入口');

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    expect(find.byType(RecordsPage), findsOneWidget);
    expect(entries, ['records']);

    await tester.tap(find.text(tabNow).last);
    await settle(tester);
    entries.clear();
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    expect(entries, ['records'], reason: '离开再进入学习库是一次新的入口');
    expect(tester.takeException(), isNull);
  });

  testWidgets('打开讨论页记 ai_chat，不要求发送消息', (tester) async {
    final entries = <String>[];
    final now = DateTime(2026, 12, 17, 20);
    await openWithRecorder(tester, entries, clock: () => now);
    final conversationId = (await tester.runAsync(() async {
      final id = await scope!.testing.conversations.create(title: '只打开不发送的讨论');
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '之前留下的一条消息',
      );
      return id;
    }))!;
    await settle(tester);
    final entry = find.byKey(
      ValueKey('now-continue-discussion-$conversationId'),
    );
    await pumpUntil(tester, entry);

    await tester.tap(entry);
    await settle(tester);

    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(entries, ['ai_chat']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('打开材料详情记 materials', (tester) async {
    final entries = <String>[];
    final now = DateTime(2026, 12, 17, 20);
    await openWithRecorder(tester, entries, clock: () => now);
    await tester.runAsync(
      () => scope!.testing.materials.create(title: '测量学讲义'),
    );
    await settle(tester);

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await settle(tester);
    await pumpUntil(tester, find.text('测量学讲义'));
    entries.clear();

    await tester.tap(find.text('测量学讲义'));
    await settle(tester);

    expect(find.byType(MaterialDetailPage), findsOneWidget);
    expect(entries, ['materials']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从我的页打开记忆记 memory', (tester) async {
    final entries = <String>[];
    await openWithRecorder(tester, entries);

    await openMineEntry(tester, '学习记忆');

    expect(find.byType(MemoryPage), findsOneWidget);
    expect(entries, ['memory']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从今天页打开事项详情记 review_plan', (tester) async {
    final entries = <String>[];
    final now = DateTime(2026, 12, 17, 9);
    await openWithRecorder(tester, entries, clock: () => now);
    final itemId = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '整理矩阵的秩',
        dueAt: DateTime(2026, 12, 17, 23),
      ),
    ))!;
    await settle(tester);
    final entry = find.byKey(ValueKey('now-plan-item-$itemId'));
    await pumpUntil(tester, entry);

    await tester.tap(entry);
    await settle(tester);

    expect(find.byType(PlanPage), findsOneWidget);
    expect(entries, ['review_plan']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从计划事项入口打开复习也记 review_plan', (tester) async {
    final entries = <String>[];
    await openWithRecorder(tester, entries);
    final context = tester.element(find.byType(NowPage));

    await tester.runAsync(
      () => openPlanItem(
        context,
        const PlanItem(id: 'plan-without-binding', title: '还没有绑定内容的事项'),
      ),
    );
    await settle(tester);

    expect(entries, ['review_plan']);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点下本地导出入口记 import_export，不要求文件写出成功', (tester) async {
    final entries = <String>[];
    await openWithRecorder(tester, entries);

    await openMineEntry(tester, '导出本地备份');

    expect(entries, ['import_export']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('打开加密导出入口记 import_export，取消口令仍已进入入口', (tester) async {
    final entries = <String>[];
    await openWithRecorder(tester, entries);

    await openMineEntry(tester, '导出加密备份');

    expect(entries, ['import_export']);
    expect(find.byType(ZhixinDialogLayout), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await settle(tester);
    expect(find.byType(ZhixinDialogLayout), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点下本地恢复入口记 import_export，不要求恢复成功', (tester) async {
    final entries = <String>[];
    await openWithRecorder(tester, entries);

    await openMineEntry(tester, '从本地备份恢复');

    expect(entries, ['import_export']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('打开云端备份页记 sync_backup', (tester) async {
    final entries = <String>[];
    await openApp(
      tester,
      size: const Size(390, 1400),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    installRecorder(entries);
    await signIn(tester);

    await openMineEntry(tester, '云端备份');

    expect(find.byType(CloudBackupPage), findsOneWidget);
    expect(entries, ['sync_backup']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从我的页发起立即同步记 sync_backup', (tester) async {
    final entries = <String>[];
    await openApp(
      tester,
      size: const Size(390, 1400),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    installRecorder(entries);
    await signIn(tester);

    await tester.tap(find.text('立即同步'));
    await tester.pump();

    expect(entries, ['sync_backup']);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });
}

/// 只记录页面进入功能入口时调用的固定编号，不触碰本机统计文件与网络。
class _RecordingActiveReport extends ActiveReportService {
  _RecordingActiveReport(ActiveReportService inner, this.entries)
    : super(
        store: inner.store,
        signedIn: inner.signedIn,
        serverBaseUrl: inner.serverBaseUrl,
        crashLog: inner.crashLog,
        appVersion: inner.appVersion,
        platform: inner.platform,
      );

  final List<String> entries;

  @override
  Future<void> recordFeature(String feature) async {
    entries.add(feature);
  }
}

/// 本地恢复入口只需要确认记录发生，文件选择器在测试里直接按取消返回。
class _CancelFilePicker extends FilePickerPlatform {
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
  }) async => null;
}
