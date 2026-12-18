import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../domain/models/diagnostics.dart';
import '../../domain/rules/text.dart';
import '../../domain/rules/time_format.dart';
import '../atomic_file.dart';
import '../db/raw_executor.dart';

/// 本机崩溃记录：一个 JSON 文件，记启动次数与最近几次未捕获错误；配置了 DSN 时
/// 同一份脱敏后的说明与调用栈也上报自建 Sentry。
///
/// 本机文件不进数据包；文件写不进去时静默放弃，不能因为记录
/// 崩溃而让应用起不来。清空全部学习数据时保留这个文件，用户可在设置里单独清。
class CrashLog {
  CrashLog({
    required this.filesDir,
    DateTime Function()? clock,
    this.keep = 20,
    this.reportCapture,
  }) : _clock = clock ?? DateTime.now;

  static const String fileName = 'diagnostics.json';

  /// 是否把脱敏后的错误交给 Sentry；设置页可以关闭，下次启动仍生效。
  static bool reportEnabled = false;

  /// 是否已经同意当前版本的《用户须知》与《隐私政策》；未同意时 [record] 与
  /// [prepareCrashReport] 都不上报，本机写盘不变。启动时由组合根按同意状态设置，
  /// 默认允许，单独使用 [CrashLog] 的测试不用先改它。
  static bool consentAllowed = true;

  final String filesDir;

  /// 最多保留几条错误，超出后丢最旧的。
  final int keep;
  final DateTime Function() _clock;

  /// 测试替换的上报出口；生产留空，走 Sentry。
  final Future<void> Function(
    Object error,
    StackTrace? stack, {
    required String kind,
  })?
  reportCapture;

  /// 一条错误里最多保留多少字符，避免调用栈把文件撑大。
  static const int maxMessageLength = 300;
  static const int maxStackLength = 3000;
  static const String _reportSeqKey = 'reportSeq';

  String get path => p.join(filesDir, fileName);

  /// 读当前汇总；文件缺失或损坏时当作空记录，不抛异常。
  CrashSummary summary() {
    final data = _read();
    final raw = data['crashes'];
    final crashes = <CrashEntry>[];
    if (raw is List) {
      for (final item in raw) {
        final entry = _entryFrom(item);
        if (entry != null) crashes.add(entry);
      }
    }
    crashes.sort((a, b) => b.at.compareTo(a.at));
    return CrashSummary(launches: _intOf(data['launches']), crashes: crashes);
  }

  /// 每次启动加一；与 [record] 一样在应用启动时调用。
  void recordLaunch() {
    final data = _read();
    data['launches'] = _intOf(data['launches']) + 1;
    _write(data);
  }

  /// 记一条错误。崩溃时进程可能马上结束，所以同步写盘，写完再返回。
  ///
  /// 符合上报条件的条目会同时在文件里记下待上报序号：本次上报成功才清除，
  /// 通道尚未初始化或交给上报 SDK 失败时保留，由下次启动初始化后调用
  /// [replayPendingReports] 补报；Android 原生层已接收的离线事件由 SDK 自己
  /// 缓存并在网络恢复后重发。上报关闭或未同意时只写本机记录，不留待报。
  void record(
    Object error,
    StackTrace? stack, {
    String kind = 'platform',
    bool report = true,
  }) {
    final data = _read();
    final eligible = report && reportEnabled && consentAllowed;
    int? reportId;
    if (eligible) {
      final current = data[_reportSeqKey];
      final next =
          (current is int
              ? current
              : int.tryParse(current?.toString() ?? '') ?? 0) +
          1;
      data[_reportSeqKey] = next;
      reportId = next;
    }
    final raw = data['crashes'];
    final crashes = <Object?>[
      if (raw is List) ...raw,
      {
        'at': formatDateTime(_clock()),
        'kind': kind,
        'message': _clip(describe(error), maxMessageLength),
        'stack': _clip(_sanitize(stack?.toString() ?? ''), maxStackLength),
        if (reportId != null) ...{
          'reportId': reportId,
          'reportPending': true,
          'reportType': error.runtimeType.toString(),
          'reportCode': _errorCode(error),
        },
      },
    ];
    data['crashes'] = crashes.length > keep
        ? crashes.sublist(crashes.length - keep)
        : crashes;
    _write(data);
    if (reportId != null) {
      unawaited(
        _deliver(
          reportId,
          kind,
          error.runtimeType.toString(),
          _errorCode(error),
          stack,
        ),
      );
    }
  }

  /// 错误说明只取程序定义的类别和 SQLite 数字错误码。
  static String describe(Object error) => switch (unwrapDatabaseError(error)) {
    SqliteException(:final extendedResultCode) =>
      'SqliteException($extendedResultCode)',
    _ => _sanitize(error.toString()),
  };

  /// 补报本机文件里还没有成功发出的条目。
  ///
  /// 只在允许上报且已经同意当前须知时运行；每条交给上报 SDK 成功后立即清除
  /// 待报标记，中途失败的下次启动还能继续，不会重复发送已经成功的条目。
  Future<void> replayPendingReports() async {
    if (!reportEnabled || !consentAllowed) return;
    final raw = _read()['crashes'];
    if (raw is! List) return;
    final pending = <Map<String, Object?>>[];
    for (final item in raw) {
      if (item is Map && item['reportPending'] == true) {
        pending.add(Map<String, Object?>.from(item));
      }
    }
    for (final item in pending) {
      final reportId = item['reportId'];
      if (reportId is! int) continue;
      final kind = item['kind']?.toString() ?? 'platform';
      final type = item['reportType']?.toString() ?? 'Exception';
      final rawCode = item['reportCode'];
      final code = rawCode is int ? rawCode : null;
      final stackText = item['stack']?.toString() ?? '';
      final stack = stackText.isEmpty ? null : StackTrace.fromString(stackText);
      if (await _report(kind, type, code, stack)) {
        _markReported(reportId);
      }
    }
  }

  Future<void> _deliver(
    int reportId,
    String kind,
    String type,
    int? code,
    StackTrace? stack,
  ) async {
    if (await _report(kind, type, code, stack)) _markReported(reportId);
  }

  /// 错误说明只取程序定义的类别和 SQLite 数字错误码。
  Future<bool> _report(
    String kind,
    String type,
    int? code,
    StackTrace? stack,
  ) async {
    final diagnostic = _DiagnosticError(kind, type, code);
    final capture = reportCapture;
    if (capture != null) {
      try {
        await capture(diagnostic, stack, kind: kind);
        return true;
      } catch (_) {
        // 上报失败不能影响本机记录，留在本机等下次补报。
        return false;
      }
    }
    try {
      final id = await Sentry.captureException(diagnostic, stackTrace: stack);
      return id != SentryId.empty();
    } catch (_) {
      // 上报失败不能影响本机记录，留在本机等下次补报。
      return false;
    }
  }

  void _markReported(int reportId) {
    final data = _read();
    final raw = data['crashes'];
    if (raw is! List) return;
    var changed = false;
    for (final item in raw) {
      if (item is Map &&
          item['reportId'] == reportId &&
          item['reportPending'] == true) {
        item['reportPending'] = false;
        changed = true;
      }
    }
    if (changed) _write(data);
  }

  /// 只清错误，保留启动次数，崩溃率的分母不变。
  void clear() {
    final data = _read();
    data['crashes'] = <Object?>[];
    _write(data);
  }

  /// 导出给测试排查用的字节；文件读不到时给当前汇总，不导出空文件。
  Uint8List bytes() {
    try {
      final file = File(path);
      if (file.existsSync()) return file.readAsBytesSync();
    } catch (_) {
      // 读不到就退回下面的汇总。
    }
    return Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'launches': summary().launches,
          'crashes': const <Object?>[],
        }),
      ),
    );
  }

  Map<String, Object?> _read() {
    final text = AtomicFile(path).readTextSync();
    if (text == null) return <String, Object?>{};
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, Object?>) return <String, Object?>{};
      return decoded;
    } catch (_) {
      return <String, Object?>{};
    }
  }

  /// 先写临时文件再替换，写到一半被杀时旧的记录还在。
  ///
  /// 与设置类小文件共用 [AtomicFile] 的同步写入与同一种临时文件后缀：崩溃时
  /// 进程可能马上结束，等不了异步排队。
  void _write(Map<String, Object?> data) {
    try {
      AtomicFile(path).writeTextSync(jsonEncode(data));
    } catch (_) {
      // 记录诊断信息失败不影响应用使用。
    }
  }

  CrashEntry? _entryFrom(Object? item) {
    if (item is! Map) return null;
    final at = DateTime.tryParse(item['at']?.toString() ?? '');
    if (at == null) return null;
    return CrashEntry(
      at: at,
      kind: item['kind']?.toString() ?? 'platform',
      message: item['message']?.toString() ?? '',
      stack: item['stack']?.toString() ?? '',
    );
  }

  int _intOf(Object? value) {
    if (value is int) return value;
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  String _clip(String value, int max) => truncateCodePoints(value, max);

  /// 诊断只用于排障：去掉 SQL 文本、参数、绑定值、本机绝对路径与密钥，避免
  /// 学习正文、用户文件位置与访问令牌进入日志。服务地址保留，`https://` 这类
  /// 写法不当作路径。
  static String _sanitize(String value) {
    var text = value;
    text = text.replaceAll(
      RegExp(r"sql\s*'(?:[^']|'')*'", caseSensitive: false),
      "sql '[已清除]'",
    );
    text = text.replaceAll(
      RegExp(r'parameters:\s*\[[^\]]*\]', caseSensitive: false),
      'parameters: [已清除]',
    );
    text = text.replaceAll(
      RegExp(r'\bargs\s*\[[^\]]*\]', caseSensitive: false),
      'args [已清除]',
    );
    text = text.replaceAll(RegExp(r'file://\S+'), '[路径已清除]');
    text = text.replaceAll(RegExp(r'[A-Za-z]:\\[^\s，。；、)）\]】]+'), '[路径已清除]');
    text = text.replaceAll(
      RegExp(r'(?<![:\w/])/(?:[^\s/]+/)+[^\s，。；、)）\]】]+'),
      '[路径已清除]',
    );
    // 服务端错误原样带出 key 时也不要留在诊断记录里。
    text = text.replaceAll(RegExp(r'\bsk-[A-Za-z0-9_\-]{4,}'), '[密钥已清除]');
    text = text.replaceAll(
      RegExp(r'Bearer\s+\S+', caseSensitive: false),
      'Bearer [密钥已清除]',
    );
    text = text.replaceAll(
      RegExp(r'api[_-]?key\s*[=:]\s*\S+', caseSensitive: false),
      'api_key=[密钥已清除]',
    );
    return text;
  }
}

int? _errorCode(Object? error) {
  if (error == null) return null;
  final unwrapped = unwrapDatabaseError(error);
  return unwrapped is SqliteException ? unwrapped.extendedResultCode : null;
}

class _DiagnosticError implements Exception {
  const _DiagnosticError(this.kind, this.type, this.code);

  final String kind;
  final String type;
  final int? code;
}

/// 同时处理应用主动记录和 SDK 自动捕获的 Dart 异常。
SentryEvent? prepareCrashReport(SentryEvent event, Hint hint) {
  final exceptions = event.exceptions;
  if (!CrashLog.reportEnabled ||
      !CrashLog.consentAllowed ||
      exceptions == null ||
      exceptions.isEmpty) {
    return null;
  }
  final error = event.throwable;
  final recorded = error is _DiagnosticError ? error : null;
  final code = recorded?.code ?? _errorCode(error);
  hint.attachments.clear();
  return SentryEvent(
    eventId: event.eventId,
    timestamp: event.timestamp,
    platform: event.platform,
    release: event.release,
    dist: event.dist,
    environment: event.environment,
    level: event.level,
    sdk: event.sdk,
    exceptions: [
      for (final exception in exceptions)
        SentryException(
          type: recorded?.type ?? exception.type,
          value: [
            recorded?.kind ?? '未捕获的应用异常',
            if (code != null) 'SQLite $code',
          ].join(' · '),
          mechanism: exception.mechanism == null
              ? null
              : Mechanism(
                  type: exception.mechanism!.type,
                  handled: exception.mechanism!.handled,
                ),
          stackTrace: _reportStack(exception.stackTrace),
        ),
    ],
  );
}

SentryStackTrace? _reportStack(SentryStackTrace? stack) {
  if (stack == null) return null;
  final frames = [
    for (final frame in stack.frames)
      if (frame.absPath case final String source
          when source.startsWith('package:') || source.startsWith('dart:'))
        SentryStackFrame(
          absPath: source,
          fileName: frame.fileName,
          function: frame.function,
          lineNo: frame.lineNo,
          colNo: frame.colNo,
          inApp: frame.inApp,
        ),
  ];
  return frames.isEmpty ? null : SentryStackTrace(frames: frames);
}
