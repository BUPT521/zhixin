import 'dart:io';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../plugins/share/share_intake_plugin.dart';
import 'capture_entry.dart' show kCaptureLimit;
import 'failure_feedback.dart';
import 'navigation.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_sheet.dart';
import 'zhixin_toast.dart';

/// 接收一次系统分享并在主界面展示确认面板：可带入新讨论，文本分享也可保存为材料。
Future<void> handleIncomingShare(
  BuildContext context,
  SharePayload payload,
) async {
  if (payload.isEmpty || !context.mounted) return;
  final runtime = AppScope.of(context).services.plugins.runtime;
  if (!runtime.isEnabled(shareIntakeManifest.id)) {
    showToast(context, '「分享到知新」插件已停用，可以在“我的 → 插件”中启用后再接收系统分享。');
    return;
  }
  final outcome = await showZhixinSheet<_ShareIntakeOutcome>(
    context: context,
    title: '分享到知新',
    detents: const [0.58, 0.90],
    builder: (sheetContext) => _ShareIntakeSheetBody(payload: payload),
  );
  if (outcome == null || !context.mounted) return;
  switch (outcome) {
    case _ShareToDiscussion(:final text, :final imagePaths):
      await openNewDiscussion(
        context,
        initialText: text,
        initialImages: [for (final path in imagePaths) XFile(path)],
      );
    case _ShareToMaterial(:final materialId):
      showToast(context, '已保存为材料');
      await openMaterial(context, materialId);
  }
}

sealed class _ShareIntakeOutcome {
  const _ShareIntakeOutcome();
}

final class _ShareToDiscussion extends _ShareIntakeOutcome {
  const _ShareToDiscussion({required this.text, required this.imagePaths});

  final String text;
  final List<String> imagePaths;
}

final class _ShareToMaterial extends _ShareIntakeOutcome {
  const _ShareToMaterial(this.materialId);

  final String materialId;
}

String _suggestShareTitle(String text) {
  for (final line in text.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final runes = trimmed.runes;
    if (runes.length <= 32) return trimmed;
    return String.fromCharCodes(runes.take(32));
  }
  return '分享的材料';
}

class _ShareIntakeSheetBody extends StatefulWidget {
  const _ShareIntakeSheetBody({required this.payload});

  final SharePayload payload;

  @override
  State<_ShareIntakeSheetBody> createState() => _ShareIntakeSheetBodyState();
}

class _ShareIntakeSheetBodyState extends State<_ShareIntakeSheetBody> {
  late final TextEditingController _title = TextEditingController(
    text: widget.payload.hasText
        ? _suggestShareTitle(widget.payload.trimmedText)
        : '',
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  List<String> get _usableImages =>
      widget.payload.imagePaths.take(kCaptureLimit).toList(growable: false);

  void _openDiscussion() {
    Navigator.of(context).pop(
      _ShareToDiscussion(
        text: widget.payload.trimmedText,
        imagePaths: _usableImages,
      ),
    );
  }

  Future<void> _saveMaterial() async {
    if (_saving || !widget.payload.hasText) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '先填一个材料标题再保存。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final id = await AppScope.of(context).services.plugins.shareIntake
          .importAsMaterial(
            title: title,
            content: widget.payload.trimmedText,
            sourceRef: '系统分享',
          );
      if (!mounted) return;
      Navigator.of(context).pop(_ShareToMaterial(id));
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = describeFailure(
          context,
          error,
          stack,
          action: '保存分享内容为材料',
          kind: 'share_import_material',
          kept: '分享的内容还在面板里，还没有写入材料库',
          next: '可以检查标题后重试，或直接带入新讨论',
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final payload = widget.payload;
    final images = _usableImages;
    final droppedCount = payload.imagePaths.length - images.length;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (payload.hasText) ...[
            Container(
              constraints: const BoxConstraints(maxHeight: 160),
              padding: EdgeInsets.all(theme.space.md),
              decoration: ShapeDecoration(
                color: theme.colors.card,
                shape: RoundedSuperellipseBorder(
                  borderRadius: theme.radius.card,
                  side: BorderSide(color: theme.colors.outlineVariant),
                ),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  payload.trimmedText,
                  style: theme.text.bodyMedium,
                ),
              ),
            ),
            SizedBox(height: theme.space.md),
          ],
          if (images.isNotEmpty) ...[
            Wrap(
              spacing: theme.space.sm,
              runSpacing: theme.space.sm,
              children: [
                for (final path in images)
                  Semantics(
                    image: true,
                    label: '待带入的图片',
                    child: ClipRSuperellipse(
                      borderRadius: theme.radius.tag,
                      child: Image.file(
                        File(path),
                        width: 64,
                        height: 64,
                        // 缩略图按显示尺寸解码：分享进来的是相机原图，全尺寸解码
                        // 一张就要几十兆，四张图一列就够把内存顶上去。
                        cacheWidth:
                            (64 * MediaQuery.devicePixelRatioOf(context))
                                .round(),
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(
                          width: 64,
                          height: 64,
                          color: theme.colors.card,
                          alignment: Alignment.center,
                          child: const Icon(FLucideIcons.image, size: 22),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (droppedCount > 0) ...[
              SizedBox(height: theme.space.xs),
              Text(
                '单次讨论最多带入 $kCaptureLimit 张图片，已保留前 $kCaptureLimit 张。',
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ],
            SizedBox(height: theme.space.md),
          ],
          if (payload.hasText) ...[
            forui.FTextField(
              control: .managed(controller: _title),
              enabled: !_saving,
              label: const Text('保存为材料时的标题'),
              hint: '输入材料标题',
            ),
            SizedBox(height: theme.space.md),
          ],
          if (_error != null) ...[
            InlineNotice(message: _error!),
            SizedBox(height: theme.space.sm),
          ],
          forui.FButton(
            mainAxisSize: MainAxisSize.max,
            onPress: _saving ? null : _openDiscussion,
            prefix: const Icon(FLucideIcons.messageSquarePlus),
            child: const Text('带入新讨论'),
          ),
          if (payload.hasText) ...[
            SizedBox(height: theme.space.sm),
            forui.FButton(
              variant: forui.FButtonVariant.outline,
              mainAxisSize: MainAxisSize.max,
              onPress: _saving ? null : _saveMaterial,
              prefix: _saving
                  ? const forui.FCircularProgress(
                      size: forui.FCircularProgressSizeVariant.sm,
                    )
                  : const Icon(FLucideIcons.bookPlus),
              child: AnimatedLabel(_saving ? '正在保存材料' : '导入为材料'),
            ),
          ],
        ],
      ),
    );
  }
}
