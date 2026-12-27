import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import 'capture_entry.dart' show deleteTemporaryCapture, sharedUploadPath;

/// 一个正文框对应一份识别记录。图片可以有多张，每次只读一张。
/// 只记录自动填入的段落，移除图片不会恢复旧草稿或覆盖手改内容。
class ImageTextController extends TextEditingController {
  ImageTextController({super.text});

  final _inserted = <String, String>{};
  final _failed = <String>{};
  String? get failedKey => _failed.firstOrNull;
  ({String key, Completer<void> cancel})? _pending;
  bool get reading => _pending != null;

  Future<void> readImage(
    BuildContext context,
    String path, {
    String? imageId,
    bool shared = false,
  }) async {
    if (reading) return;
    final key = imageId ?? path;
    final library = AppScope.of(context).library;
    final epoch = library.material.dataEpoch;
    final ocr = library.imageOcr;
    _failed.remove(key);
    if (ocr == null) return;
    final cancel = Completer<void>();
    _pending = (key: key, cancel: cancel);
    bool current() =>
        !cancel.isCompleted &&
        context.mounted &&
        library.material.dataEpoch == epoch;

    Future<String> read() async {
      final upload = shared ? await sharedUploadPath(path) : path;
      try {
        if (!current()) return '';
        return await ocr.file(
          upload,
          cancelled: cancel.future,
          onRetryableFailure: () {
            if (current()) _failed.add(key);
          },
        );
      } finally {
        if (upload != path) await deleteTemporaryCapture(upload);
      }
    }

    try {
      final result = await Future.any([read(), cancel.future.then((_) => '')]);
      if (current()) append(key, result);
    } finally {
      if (_pending?.cancel == cancel) _pending = null;
    }
  }

  void append(String key, String result) {
    final block = result.trim();
    if (block.isEmpty) return;
    final current = text;
    if ('\n$current\n'.contains('\n$block\n')) {
      // 相同图片的识别段只显示一次，最后一张移除时才清掉这段文字。
      if (_inserted.containsValue(block)) _inserted[key] = block;
      return;
    }
    final next = current.isEmpty ? block : '$current\n$block';
    _inserted[key] = block;
    // 输入法正在组词时，保留原来的光标和组词范围。
    value = current.isNotEmpty && selection.isValid
        ? value.copyWith(text: next)
        : TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          );
  }

  void remove(String key) {
    _failed.remove(key);
    if (key == _pending?.key) stopReading();
    final block = _inserted.remove(key);
    if (block == null || _inserted.containsValue(block)) return;
    final current = text;
    // 只匹配完整段落。识别到 x=1 时不能误认作另一张图片里的 x=10。
    final lines = '\n$current\n';
    final paragraph = '\n$block\n';
    final start = lines.indexOf(paragraph);
    if (start < 0 || start != lines.lastIndexOf(paragraph)) return;
    final end = start + block.length;
    // 连同一侧的换行一起移除，输入法的选区与组词范围交给编辑器平移。
    final range = TextRange(
      start: start > 0 ? start - 1 : start,
      end: start == 0 && end < current.length ? end + 1 : end,
    );
    value = value.replaced(range, '');
  }

  void stopReading() {
    _pending?.cancel.complete();
    _pending = null;
  }

  void clearImages() {
    stopReading();
    _inserted.clear();
    _failed.clear();
  }

  @override
  void dispose() {
    stopReading();
    super.dispose();
  }
}
