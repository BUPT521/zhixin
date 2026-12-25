import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_event_watcher.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/account_models.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

class _Streams extends http.BaseClient {
  final requests = <http.BaseRequest>[];
  final replies = <StreamController<List<int>>>[];
  int status = 200;
  int aborted = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final lines = StreamController<List<int>>();
    replies.add(lines);
    unawaited(
      (request as http.AbortableRequest).abortTrigger!.then((_) {
        aborted++;
        if (!lines.isClosed) unawaited(lines.close());
      }),
    );
    return http.StreamedResponse(
      lines.stream,
      status,
      headers: {
        'content-type': 'text/event-stream; charset=UTF-8',
        if (status == 429) 'retry-after': '9',
        if (status == 307) 'location': 'https://other.test/events',
      },
    );
  }

  void sendData(String raw) => replies.last.add(utf8.encode(raw));
}

class _Account implements AccountService {
  final streams = _Streams();
  late final client = ServerClient(
    baseUrl: 'https://example.test/mount',
    httpClient: streams,
  );
  final changes = StreamController<void>.broadcast();
  @override
  int identityEpoch = 1;
  @override
  bool networkAllowed = true;
  @override
  bool disposed = false;
  bool auto = true;
  bool signedIn = true;
  @override
  Stream<void> get syncSettingsChanges => changes.stream;
  @override
  Future<AccountSnapshot> snapshot() async => AccountSnapshot(
    serverBaseUrl: client.baseUrl,
    autoSync: auto,
    session: !signedIn
        ? null
        : AccountSession(
            userId: 'user-$identityEpoch',
            serverOrigin: 'https://example.test',
            accessToken: 'access-$identityEpoch',
            refreshToken: 'refresh',
            accessExpiresAt: DateTime(2099),
            refreshExpiresAt: DateTime(2099),
          ),
  );
  @override
  Future<T> call<T>(Future<T> Function(ServerClient, String) action) =>
      action(client, 'access-$identityEpoch');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sync implements SyncService {
  @override
  final _Account account = _Account();
  final changes = <(int, int)>[];
  final fallbacks = StreamController<void>();
  @override
  Future<void> onCloudChange({
    required int generation,
    required int head,
  }) async {
    changes.add((generation, head));
  }

  @override
  Future<void> refreshIfStale({
    Duration minAge = const Duration(seconds: 30),
    bool online = false,
  }) async {
    fallbacks.add(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('前台连接遵守联网、登录和自动同步开关，后台和身份切换撤销旧连接', (tester) async {
    final sync = _Sync(), account = sync.account;
    final streams = account.streams;
    final watcher = SyncEventWatcher(sync);
    account.networkAllowed = false;
    watcher.setActive(true);
    await tester.pump();
    account.networkAllowed = true;
    account.signedIn = false;
    account.changes.add(null);
    await tester.pump();
    account.signedIn = true;
    account.auto = false;
    account.changes.add(null);
    await tester.pump();
    expect(streams.requests, isEmpty);
    account.auto = true;
    account.changes.add(null);
    await tester.pump();
    watcher.setActive(true);
    final request = streams.requests.single;
    expect(request.url.toString(), 'https://example.test/mount/v2/sync/events');
    expect(request.followRedirects, isFalse);
    expect(request.headers['authorization'], 'Bearer access-1');
    expect(request.headers['x-schema-version'], '$zhixinSchemaVersion');
    expect(request.headers['accept'], 'text/event-stream');
    streams.sendData(': heartbeat\r\nevent: other\ndata: x\n\nevent: sy');
    streams.sendData(
      'nc\r\ndata: {"generation":1,"head":8}\r\n\r\nevent: sync\ndata: {"generation":2,"head":0}\n\n',
    );
    await tester.pump();
    expect(sync.changes, [(1, 8), (2, 0)]);
    streams.sendData('event: sync\ndata: {"generation":2,"head":10}\n\n');
    account.identityEpoch++;
    account.changes.add(null);
    await tester.pump();
    expect(sync.changes, [(1, 8), (2, 0)]);
    expect(streams.aborted, 1);
    expect(streams.requests.last.headers['authorization'], 'Bearer access-2');
    watcher.setActive(false);
    await tester.pump(const Duration(minutes: 1));
    expect(streams.aborted, 2);
    expect(streams.requests, hasLength(2));
    watcher.setActive(true);
    await tester.pump();
    expect(streams.requests, hasLength(3));
    account.auto = false;
    account.changes.add(null);
    await tester.pump();
    expect(streams.aborted, 3);
    watcher.dispose();
    await account.changes.close();
  });

  test('断流丢弃半帧、限流按服务端等待、静默连接超时降级并撤销重连', () async {
    final sync = _Sync(), streams = sync.account.streams;
    // 控制网络层和重连逻辑创建的计时器，等待每次异步流真正结束。
    final timers = <Duration, void Function()>{};
    final watcher = runZoned(
      () => SyncEventWatcher(sync)..setActive(true),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, delay, callback) {
          final timer = parent.createTimer(zone, delay, callback);
          timers[delay] = () {
            expect(timer.isActive, isTrue);
            timer.cancel();
            zone.run(callback);
          };
          return timer;
        },
      ),
    );
    addTearDown(watcher.dispose);
    final fallbacks = StreamIterator(sync.fallbacks.stream);
    await Future<void>.delayed(Duration.zero);
    streams.sendData('event: sync\ndata: {"generation":1,"head":4}\n');
    await streams.replies.last.close();
    expect(await fallbacks.moveNext(), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(sync.changes, isEmpty);
    streams.status = 429;
    timers[const Duration(seconds: 1)]!();
    expect(await fallbacks.moveNext(), isTrue);
    await Future<void>.delayed(Duration.zero);
    streams.status = 200;
    expect(streams.requests, hasLength(2));
    timers[const Duration(seconds: 9)]!();
    await Future<void>.delayed(Duration.zero);
    expect(streams.requests, hasLength(3));
    timers[const Duration(seconds: 45)]!();
    expect(await fallbacks.moveNext(), isTrue);
    watcher.dispose();
    await fallbacks.cancel();
    await sync.account.changes.close();
  });

  test('通知不跟随跳转，游标非整数及超长字段均被拒绝', () async {
    final account = _Account(), streams = account.streams;
    final cancel = RequestCancelToken();
    streams.status = 307;
    await expectLater(
      account.client.syncEvents('token', cancelToken: cancel).toList(),
      throwsA(isA<ServerProblem>().having((e) => e.status, 'status', 307)),
    );
    expect(streams.requests, hasLength(1));
    streams.status = 200;
    for (final raw in [
      'event: sync\ndata: {"generation":1,"head":1.2}\n\n',
      'x' * 2049,
    ]) {
      final result = expectLater(
        account.client.syncEvents('token', cancelToken: cancel).toList(),
        throwsFormatException,
      );
      await Future<void>.delayed(Duration.zero);
      streams.sendData(raw);
      await result;
    }
    cancel.cancel();
    await account.changes.close();
  });
}
