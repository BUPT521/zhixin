import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/platform/voice_session.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/voice_input.dart';
import 'package:zhixin/ui/shared/voice_question.dart';

class _Socket extends Stream<dynamic> implements WebSocket {
  final incoming = StreamController<dynamic>();
  final sent = <dynamic>[];
  bool closed = false;

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => incoming.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  void add(dynamic data) => sent.add(data);
  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    await incoming.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Socket socket;
  late StreamController<Uint8List> mic;
  late TextEditingController draft;
  late VoiceSession session;
  setUp(() {
    socket = _Socket();
    mic = StreamController<Uint8List>.broadcast();
    draft = TextEditingController(text: '前后')
      ..selection = const TextSelection.collapsed(offset: 1);
    session = VoiceSession(
      connect: () async => socket,
      microphone: () => mic.stream,
    );
  });
  tearDown(() async {
    draft.dispose();
    await mic.close();
  });
  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  final sent = <String>[];
  Future<TestGesture> hold(WidgetTester tester, {bool review = false}) async {
    sent.clear();
    draft.clear();
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        builder: (context, child) =>
            forui.FTheme(data: zhixinForuiTheme, child: child!),
        home: Scaffold(
          body: Center(
            child: VoiceQuestionButton(
              controller: draft,
              review: review,
              onSend: () => sent.add(draft.text),
              createSession: () => session,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(VoiceQuestionButton));
    await tester.pumpAndSettle();
    expect(mic.hasListener, isFalse);
    expect(find.text('按住说话'), findsOneWidget);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('voice-hold'))),
    );
    await tester.pump();
    return gesture;
  }

  Future<void> speak(WidgetTester tester, TestGesture gesture) async {
    mic.add(Uint8List(5120));
    mic.add(Uint8List(5120));
    await tester.pump();
    expect(socket.sent, isEmpty);
    socket.incoming.add('{"type":"ready"}');
    socket.incoming.add('{"type":"partial","text":"为什么"}');
    await tester.pump();
    expect(socket.sent, hasLength(2));
    expect(sent, isEmpty);
    await gesture.up();
    await tester.pump();
    mic.add(Uint8List(5120));
    await tester.pump();
    expect(socket.sent.last, '{"type":"finish"}');
    expect(sent, isEmpty);
    socket.incoming.add('{"type":"final","text":"为什么会下雨？"}');
    await tester.pumpAndSettle();
  }

  testWidgets('按住就说，连接期间的开头仍在，松手仅发送一次最终问题', (tester) async {
    final gesture = await hold(tester);
    await speak(tester, gesture);
    expect(sent, ['为什么会下雨？']);
    expect(mic.hasListener, isFalse);
    expect(socket.closed, isTrue);
  });

  testWidgets('矮屏大字时按住区域位置稳定，网络中断不发送预览', (tester) async {
    tester.view.physicalSize = const Size(640, 320);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final gesture = await hold(tester);
    final pad = find.byKey(const ValueKey('voice-hold'));
    final initial = tester.getCenter(pad);
    mic.add(Uint8List(5120));
    mic.add(Uint8List(5120));
    await tester.pump();
    socket.incoming.add('{"type":"ready"}');
    socket.incoming.add('{"type":"partial","text":"${'很长的临时结果' * 40}"}');
    await tester.pumpAndSettle();
    expect(tester.getCenter(pad), initial);
    expect(pad.hitTestable(), findsOneWidget);
    await gesture.up();
    mic.add(Uint8List(5120));
    await tester.pump();
    socket.incoming.addError(const SocketException('interrupted'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(draft.text, isEmpty);
    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('短按误触及系统中断均不发送', (tester) async {
    final gesture = await hold(tester);
    session = VoiceSession(
      connect: () async => _Socket(),
      microphone: () => mic.stream,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.textContaining('说话时间太短'), findsOneWidget);
    expect(mic.hasListener, isFalse);
    final second = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('voice-hold'))),
    );
    await tester.pump();
    mic.add(Uint8List(5120));
    mic.add(Uint8List(5120));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await second.up();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(mic.hasListener, isFalse);
    expect(sent, isEmpty);
    expect(find.text('录音已中断。'), findsOneWidget);
  });

  testWidgets('上滑取消不等网络，清空开头，不发送问题', (tester) async {
    final gesture = await hold(tester);
    mic.add(Uint8List(5120));
    mic.add(Uint8List(5120));
    await gesture.moveBy(const Offset(0, -80));
    await tester.pump();
    expect(find.text('松开取消'), findsOneWidget);
    session = VoiceSession(
      connect: () async => _Socket(),
      microphone: () => mic.stream,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(socket.closed, isTrue);
    expect(socket.sent, isEmpty);
    expect(mic.hasListener, isFalse);
    expect(sent, isEmpty);
    expect(draft.text, isEmpty);
  });

  testWidgets('滑回后松手，需核对的首页引用仍等用户发送', (tester) async {
    final gesture = await hold(tester, review: true);
    await gesture.moveBy(const Offset(0, -90));
    await gesture.moveBy(const Offset(0, 85));
    await tester.pump();
    expect(find.text('松开核对'), findsOneWidget);
    await speak(tester, gesture);
    expect(draft.text, '为什么会下雨？');
    expect(sent, isEmpty);
  });

  testWidgets('按住满一分钟只停止采集，松手前仍可取消', (tester) async {
    final gesture = await hold(tester);
    socket.incoming.add('{"type":"ready"}');
    for (var i = 0; i < 375; i++) {
      mic.add(Uint8List(5120));
    }
    await tester.pump();
    socket.incoming.add('{"type":"final","text":"不应发送"}');
    await tester.pump();
    expect(mic.hasListener, isFalse);
    expect(sent, isEmpty);
    session = VoiceSession(
      connect: () async => _Socket(),
      microphone: () => mic.stream,
    );
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(draft.text, isEmpty);
  });

  testWidgets('录音期间身份变化，后续声音和文字不跨账号', (tester) async {
    var current = true;
    session = VoiceSession(
      connect: () async => socket,
      microphone: () => mic.stream,
      isCurrent: () => current,
    );
    final gesture = await hold(tester);
    socket.incoming.add('{"type":"ready"}');
    await tester.pump();
    current = false;
    mic.add(Uint8List(5120));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(socket.sent, isEmpty);
    expect(sent, isEmpty);
    expect(mic.hasListener, isFalse);
    expect(find.textContaining('账号或联网设置已变化'), findsOneWidget);
  });

  testWidgets('授权完成只显示按住说话，不自动收音', (tester) async {
    final checks = <bool>[];
    session = VoiceSession(
      prepareInput: (request) async {
        checks.add(request);
        return request;
      },
      connect: () async => socket,
      microphone: () => mic.stream,
    );
    await session.prepare();
    expect(session.phase, VoicePhase.permission);
    await session.prepare(request: true);
    expect(session.phase, VoicePhase.idle);
    expect(checks, [false, true]);
    expect(mic.hasListener, isFalse);
    session.dispose();
  });

  testWidgets('语音记录停止后返回一段文字供核对，不发送提问', (tester) async {
    String? text;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        builder: (_, child) =>
            forui.FTheme(data: zhixinForuiTheme, child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                text = await recordVoiceParagraph(
                  context,
                  createSession: () => session,
                );
              },
              child: const Text('口述'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, '口述');
    await tap(tester, '开始录音');
    socket.incoming.add('{"type":"ready"}');
    await tester.pump();
    mic.add(Uint8List(5120));
    await tester.pumpAndSettle();
    await tap(tester, '停止录音');
    mic.add(Uint8List(5120));
    await tester.pump();
    socket.incoming.add('{"type":"final","text":"口述内容。"}');
    await tester.pumpAndSettle();
    expect(text, '口述内容。');
    expect(find.text('语音记录'), findsNothing);
  });

  Future<void> start(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        builder: (context, child) =>
            forui.FTheme(data: zhixinForuiTheme, child: child!),
        home: Scaffold(
          body: Center(
            child: VoiceInputButton(
              controller: draft,
              createSession: () => session,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(VoiceInputButton));
    await tester.pumpAndSettle();
    expect(find.textContaining('火山引擎'), findsOneWidget);
    expect(session.active, isFalse);
    await tap(tester, '开始录音');
    expect(mic.hasListener, isFalse);
    socket.incoming.add('{"type":"ready"}');
    await tester.pump();
    expect(mic.hasListener, isTrue);
    mic.add(Uint8List(5120));
    await tester.pump();
    socket.incoming.add('{"type":"partial","text":"之"}');
    socket.incoming.add('{"type":"partial","text":"知新"}');
    await tester.pumpAndSettle();
    expect(find.text('知新'), findsOneWidget);
    expect(draft.text, '前后');
  }

  testWidgets('预览整段替换，停止后接收末尾音节，确认前不改原文', (tester) async {
    await start(tester);
    await tap(tester, '停止录音');
    mic.add(Uint8List(5120));
    await tester.pump();
    expect(mic.hasListener, isFalse);
    expect(socket.sent, hasLength(3));
    expect(socket.sent.last, '{"type":"finish"}');
    socket.incoming.add('{"type":"final","text":"知新。"}');
    await tester.pumpAndSettle();
    expect(draft.text, '前后');
    await tap(tester, '插入文字');
    expect(draft.text, '前知新。后');
    expect(draft.selection.baseOffset, 4);
    expect(socket.closed, isTrue);
  });

  testWidgets('取消立即停止收音，不向服务端请求定稿', (tester) async {
    await start(tester);
    await tap(tester, '取消');
    expect(draft.text, '前后');
    expect(mic.hasListener, isFalse);
    expect(socket.closed, isTrue);
    expect(socket.sent, hasLength(1));
  });

  testWidgets('中断后明确提示部分文字并允许确认替换选区', (tester) async {
    draft.selection = const TextSelection(baseOffset: 2, extentOffset: 1);
    await start(tester);
    socket.incoming.addError(const SocketException('interrupted'));
    await tester.pumpAndSettle();
    expect(find.textContaining('部分文字'), findsOneWidget);
    expect(mic.hasListener, isFalse);
    await tap(tester, '替换选中内容');
    expect(draft.text, '前知新');
  });

  testWidgets('到一分钟自动停止，静音不插入空结果', (tester) async {
    await start(tester);
    for (var i = 1; i < 375; i++) {
      mic.add(Uint8List(5120));
    }
    await tester.pump();
    expect(session.seconds, 60);
    expect(mic.hasListener, isFalse);
    expect(socket.sent.last, '{"type":"finish"}');
    socket.incoming.add('{"type":"error","code":"no_speech"}');
    await tester.pumpAndSettle();
    expect(find.textContaining('没有听清'), findsOneWidget);
    await tap(tester, '取消');
    expect(draft.text, '前后');
  });
}
