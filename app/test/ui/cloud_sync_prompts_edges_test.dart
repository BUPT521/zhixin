// 云端同步确认流程的边界分支：恢复后确认与身份切换、首次同步中断与异机冲突、
// 世代推进时缺少接收入口、以及设备改名键盘提交。

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/repository/sync_repository.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/features/cloud_sync_prompts.dart';

class _FakeAccount extends Fake implements AccountService {
  int epoch = 1;
  final List<bool> autoSyncWrites = <bool>[];

  @override
  int get identityEpoch => epoch;

  @override
  Future<void> setAutoSync(bool value) async {
    autoSyncWrites.add(value);
  }
}

class _FakeSyncRepo extends Fake implements SyncRepository {
  ({int lastSeq, int generation}) cursorValue = (lastSeq: 0, generation: 0);

  @override
  Future<({int lastSeq, int generation})> cursor() async => cursorValue;
}

class _FakeSync extends Fake implements SyncService {
  _FakeSync({required this.fakeAccount, required this.fakeRepo});

  final _FakeAccount fakeAccount;
  final _FakeSyncRepo fakeRepo;

  late SyncStatus nextStatus;
  ServerSyncState nextState = const ServerSyncState(
    head: 0,
    generation: 0,
    schemaVersion: 1,
    protocolVersion: 2,
  );
  int? prepareEpoch;
  void Function()? onPrepare;
  bool firstPushMatches = true;
  SyncGenerationChanged? generationError;
  SyncResult syncNowResult = const SyncResult(pushedCommits: 1);
  SyncResult restoreResult = const SyncResult(pushedCommits: 2);
  int confirmRestoreCalls = 0;
  int scheduleCalls = 0;
  int syncNowCalls = 0;
  bool? lastConfirmBaseline;
  Future<SyncResult?> Function(
    RebaselineConfirmation confirmation,
    Future<bool> Function(String packagePath) saveBackup,
  )?
  receiveHandler;

  @override
  AccountService get account => fakeAccount;

  @override
  SyncRepository get repo => fakeRepo;

  @override
  Future<SyncResult?> Function(
    RebaselineConfirmation confirmation,
    Future<bool> Function(String packagePath) saveBackup,
  )?
  get receiveCloud => receiveHandler;

  @override
  Future<SyncStatus> status() async => nextStatus;

  @override
  Future<RebaselineConfirmation> prepareRebaseline() async {
    onPrepare?.call();
    return (
      epoch: prepareEpoch ?? fakeAccount.epoch,
      databaseEpoch: 0,
      state: nextState,
    );
  }

  @override
  Future<bool> firstPushMatchesCloud(ServerSyncState state) async =>
      firstPushMatches;

  @override
  Future<SyncResult> confirmRestore(RebaselineConfirmation confirmation) async {
    confirmRestoreCalls++;
    return restoreResult;
  }

  @override
  Future<SyncResult> syncNow({bool confirmBaseline = false}) async {
    syncNowCalls++;
    lastConfirmBaseline = confirmBaseline;
    if (generationError case final error?) {
      await fakeAccount.setAutoSync(false);
      throw error;
    }
    return syncNowResult;
  }

  @override
  Future<void> schedule({
    Duration delay = SyncService.defaultScheduleDelay,
    bool keepBackoff = false,
  }) async {
    scheduleCalls++;
  }
}

SyncStatus _status({
  bool autoSync = true,
  int pendingCommits = 0,
  int pendingAssets = 0,
  int conflictCount = 0,
  bool baselineNeedsConfirmation = false,
  bool firstPushInterrupted = false,
  bool restoreNeedsConfirmation = false,
}) => SyncStatus(
  signedIn: true,
  accountLabel: 'user@example.com',
  autoSync: autoSync,
  syncing: false,
  pendingCommits: pendingCommits,
  pendingAssets: pendingAssets,
  conflictCount: conflictCount,
  localHead: 1,
  serverHead: 0,
  needsBootstrap: false,
  baselineNeedsConfirmation: baselineNeedsConfirmation,
  firstPushInterrupted: firstPushInterrupted,
  restoreNeedsConfirmation: restoreNeedsConfirmation,
);

void main() {
  late _FakeAccount account;
  late _FakeSyncRepo repo;
  late _FakeSync sync;
  SyncResult? result;
  Object? caught;

  setUp(() {
    account = _FakeAccount();
    repo = _FakeSyncRepo();
    sync = _FakeSync(fakeAccount: account, fakeRepo: repo);
    result = null;
    caught = null;
  });

  Future<void> pumpRunner(
    WidgetTester tester,
    Future<void> Function(BuildContext context) action,
  ) async {
    await tester.pumpWidget(
      forui.FTheme(
        data: zhixinForuiTheme,
        child: MaterialApp(
          theme: zhixinTheme,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  try {
                    await action(context);
                  } catch (error) {
                    caught = error;
                  }
                },
                child: const Text('触发'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('触发'));
    await tester.pumpAndSettle();
  }

  Finder dialogButton(String label) => find.descendant(
    of: find.byType(ZhixinDialogLayout),
    matching: find.widgetWithText(forui.FButton, label),
  );

  testWidgets('恢复待确认时点替换云端执行 confirmRestore，期间换账号抛身份变化', (tester) async {
    sync.nextStatus = _status(restoreNeedsConfirmation: true);

    await pumpRunner(
      tester,
      (context) async => result = await runCloudSync(context, sync),
    );
    await tester.tap(dialogButton('替换云端记录'));
    await tester.pumpAndSettle();

    expect(caught, isNull);
    expect(sync.confirmRestoreCalls, 1);
    expect(result?.pushedCommits, 2);

    // 确认框打开期间切换账号：即使点了替换，也不再执行 confirmRestore。
    sync.confirmRestoreCalls = 0;
    result = null;
    await tester.tap(find.text('触发'));
    await tester.pumpAndSettle();
    account.epoch = 2;
    await tester.tap(dialogButton('替换云端记录'));
    await tester.pumpAndSettle();

    expect(caught, isA<SyncIdentityChanged>());
    expect(sync.confirmRestoreCalls, 0);
  });

  testWidgets('首次同步中断且云端匹配本机快照时提示继续，取消会暂停自动同步', (tester) async {
    sync
      ..nextStatus = _status(
        baselineNeedsConfirmation: true,
        firstPushInterrupted: true,
      )
      ..nextState = const ServerSyncState(
        head: 3,
        generation: 1,
        schemaVersion: 1,
        protocolVersion: 2,
      )
      ..firstPushMatches = true;

    await pumpRunner(
      tester,
      (context) async => result = await runCloudSync(context, sync),
    );
    expect(find.text('继续首次同步'), findsOneWidget);
    expect(find.textContaining('上次上传中断'), findsOneWidget);

    await tester.tap(dialogButton('取消'));
    await tester.pumpAndSettle();

    expect(result, isNull);
    expect(account.autoSyncWrites, [false]);
    expect(sync.syncNowCalls, 0);
  });

  for (final save in [false, true]) {
    final outcome = save ? '保存成功后恢复自动同步' : '取消保存时不接收且保持暂停';
    testWidgets('首次同步中断但云端不是本机快照时走备份接收，$outcome', (tester) async {
      const channel = MethodChannel('com.zhixin.app/data_package');
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const path = 'verified/before-sync.zhixin.zip';
      final saves = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        saves.add(call);
        return save ? 'content://test/backup.zip' : null;
      });
      var receivedCalls = 0;
      sync
        ..nextStatus = _status(
          autoSync: true,
          baselineNeedsConfirmation: true,
          firstPushInterrupted: true,
        )
        ..nextState = const ServerSyncState(
          head: 5,
          generation: 1,
          schemaVersion: 1,
          protocolVersion: 2,
        )
        ..firstPushMatches = false
        ..receiveHandler = (confirmation, saveBackup) async {
          receivedCalls++;
          if (!await saveBackup(path)) return null;
          return const SyncResult(pulledCommits: 5);
        };

      await pumpRunner(
        tester,
        (context) async => result = await runCloudSync(context, sync),
      );
      expect(find.text('备份本机并接收云端记录'), findsOneWidget);
      expect(
        find.textContaining(
          '先保存未加密的本机备份，再用云端记录替换本机数据。未上传的改动不会合并，撤销记录会清空。取消后自动同步暂停。',
        ),
        findsOneWidget,
      );

      await tester.tap(dialogButton('备份并接收'));
      await tester.pumpAndSettle();

      expect(caught, isNull);
      expect(receivedCalls, 1);
      expect(saves.single.method, 'save');
      expect(saves.single.arguments, {
        'path': path,
        'fileName': 'zhixin-before-sync.zhixin.zip',
      }, reason: '直接交给系统保存已校验的包，不再复制整个备份');
      expect(result?.pulledCommits, save ? 5 : null);
      expect(account.autoSyncWrites, [false, if (save) true]);
      expect(sync.scheduleCalls, save ? 1 : 0);
    });
  }

  testWidgets('云端世代高于本机且未挂接收回调时暂停同步并抛世代变化', (tester) async {
    repo.cursorValue = (lastSeq: 1, generation: 1);
    sync
      ..nextStatus = _status(autoSync: true)
      ..generationError = const SyncGenerationChanged()
      ..nextState = const ServerSyncState(
        head: 4,
        generation: 2,
        schemaVersion: 1,
        protocolVersion: 2,
      )
      ..receiveHandler = null;

    await pumpRunner(
      tester,
      (context) async => result = await runCloudSync(context, sync),
    );

    expect(caught, isA<SyncGenerationChanged>());
    expect(account.autoSyncWrites, [false]);
  });

  testWidgets('普通同步遇到云端重建时仍须确认，取消不替换本机数据', (tester) async {
    repo.cursorValue = (lastSeq: 1, generation: 1);
    var received = false;
    sync
      ..nextStatus = _status(pendingCommits: 2)
      ..generationError = const SyncGenerationChanged(
        SyncGenerationCause.resetRequired,
      )
      ..nextState = const ServerSyncState(
        head: 1,
        generation: 2,
        schemaVersion: 1,
        protocolVersion: 2,
      )
      ..receiveHandler = (_, _) async {
        received = true;
        return const SyncResult();
      };
    await pumpRunner(
      tester,
      (context) async => result = await runCloudSync(context, sync),
    );
    expect(find.text('备份本机并接收云端记录'), findsOneWidget);
    await tester.tap(dialogButton('取消'));
    await tester.pumpAndSettle();
    expect(received, isFalse);
    expect(result, isNull);
    expect(caught, isNull);
    expect(account.autoSyncWrites, [false]);
  });

  testWidgets('本轮结束仍有待推、待下载或冲突时，回执列出未完成内容', (tester) async {
    sync.nextStatus = _status(
      pendingCommits: 2,
      pendingAssets: 1,
      conflictCount: 3,
    );
    String? notice;
    await pumpRunner(
      tester,
      (context) async => notice = await runCloudSyncNotice(context, sync),
    );
    expect(caught, isNull);
    expect(notice, '还有 2 条记录待上传，1 个附件待下载，3 条同步冲突待处理。');
  });

  testWidgets('待传条数为零的首次同步给出空云端说明，确认后带 confirmBaseline 执行', (tester) async {
    sync
      ..nextStatus = _status(baselineNeedsConfirmation: true, pendingCommits: 0)
      ..nextState = const ServerSyncState(
        head: 0,
        generation: 0,
        schemaVersion: 1,
        protocolVersion: 2,
      );

    await pumpRunner(
      tester,
      (context) async => result = await runCloudSync(context, sync),
    );
    expect(find.text('首次同步'), findsOneWidget);
    expect(find.textContaining('云端为空，是否上传本机全部记录'), findsOneWidget);

    await tester.tap(dialogButton('上传并同步'));
    await tester.pumpAndSettle();

    expect(caught, isNull);
    expect(sync.syncNowCalls, 1);
    expect(sync.lastConfirmBaseline, isTrue);
    expect(result?.pushedCommits, 1);
  });

  testWidgets('设备改名支持键盘提交，开启自动同步的空账号标签回退为当前账号', (tester) async {
    String? alias;
    await pumpRunner(tester, (context) async {
      alias = await promptDeviceAlias(context, currentAlias: '平板');
    });
    final field = find.descendant(
      of: find.byType(ZhixinDialogLayout),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '书房平板');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(alias, '书房平板');

    await pumpRunner(tester, (context) async {
      await confirmEnableAutoSync(context, accountLabel: '');
    });
    expect(find.textContaining('自动向当前账号同步改动'), findsOneWidget);
    await tester.tap(dialogButton('取消'));
    await tester.pumpAndSettle();
  });
}
