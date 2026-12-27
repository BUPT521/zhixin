import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../ai/llm_protocol.dart' show LlmImage;
import '../data/cloud/server_client.dart' show RequestCancelToken;
import '../domain/models/model_usage.dart';
import '../domain/models/server_models.dart' show ServerProblem;
import '../domain/rules/attachments.dart';
import '../domain/rules/content_identity.dart';
import 'account_service.dart';
import 'attachment_service.dart' show readUploadImage;
import 'service_runtime.dart';

/// 图片和 PDF 使用同一个解析器、页价和服务端缓存。只缓存当前空间最近识别的原文，
/// 不在磁盘另存对话的识别结果，也不把更正过的文字写回缓存。
class ImageOcrService {
  ImageOcrService({
    required this.account,
    required this.runtime,
    required this.allowImages,
  });

  final AccountService account;
  final ServiceRuntime runtime;
  final Future<bool> Function() allowImages;
  final _recent = <(int, int, String), String>{};

  Future<String> file(
    String path, {
    required Future<void> cancelled,
    void Function()? onRetryableFailure,
  }) => _recognize(
    () => readUploadImage(File(path)),
    cancelled: cancelled,
    onRetryableFailure: onRetryableFailure,
  );

  Future<String> attachment(
    LlmImage image,
    Future<void> Function() validate,
    Future<void> cancelled,
  ) => _recognize(
    () async => image.bytes,
    cancelled: cancelled,
    validate: validate,
  );

  Future<String> _recognize(
    Future<Uint8List?> Function() load, {
    required Future<void> cancelled,
    Future<void> Function()? validate,
    void Function()? onRetryableFailure,
  }) async {
    final epoch = runtime.dataEpoch;
    final identity = account.identityEpoch;
    final cancel = RequestCancelToken();
    unawaited(cancelled.then((_) => cancel.cancel()));
    bool current() =>
        !cancel.isCancelled &&
        !account.disposed &&
        account.networkAllowed &&
        account.identityEpoch == identity &&
        runtime.dataEpoch == epoch;
    try {
      if (!current() || !await allowImages() || !current()) return '';
      final bytes = await load();
      if (!current() ||
          bytes == null ||
          bytes.isEmpty ||
          bytes.length > maxUploadImageBytes) {
        return '';
      }
      final key = (epoch, identity, contentHash(bytes));
      final hit = _recent[key];
      if (hit != null) return hit;
      final task = UsageTask('pdf');
      // 账号只允许免费积分或需要单次确认时，不替用户授权使用购买积分。
      final result = await account.call((client, token) async {
        if (!current() || !await allowImages()) throw const AccountSignedOut();
        await validate?.call();
        if (!current()) throw const AccountSignedOut();
        return client.parseImage(
          token,
          bytes,
          taskHeaders: task.headers('1'),
          cancelToken: cancel,
        );
      });
      if (!current() || !await allowImages() || !current()) return '';
      final page = result.pages.where((p) => p.pageNo == 1).firstOrNull;
      final text = page?.content.trim() ?? '';
      if (text.isNotEmpty && text.length <= 65536) {
        _recent[key] = text;
        if (_recent.length > 32) _recent.remove(_recent.keys.first);
      }
      return text;
    } on ServerProblem catch (error) {
      if (current() && (error.code == 'offline' || error.status >= 500)) {
        onRetryableFailure?.call();
      }
      return '';
    } catch (_) {
      // 断网、额度不足或没有识别出文字时，原图仍然可以保存或按原授权提问。
      return '';
    }
  }
}
