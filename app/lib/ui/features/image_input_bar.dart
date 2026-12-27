import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import 'capture_entry.dart';
import 'image_text_controller.dart';

/// 空白时直接选图，选好后给正文留出空间。识别、重试和继续添加共用缩略图旁的位置。
class ImageInputBar extends StatelessWidget {
  const ImageInputBar({
    super.key,
    required this.input,
    required this.photos,
    required this.onPick,
    required this.onRemove,
    required this.onRetry,
    this.limit,
    this.keyPrefix = 'capture',
    this.imageLabel,
    this.onSkip,
  });

  final ImageTextController input;
  final List<XFile> photos;
  final ValueChanged<ImageSource>? onPick;
  final ValueChanged<int>? onRemove;
  final ValueChanged<String>? onRetry;
  final int? limit;
  final String keyPrefix;
  final String? imageLabel;
  final VoidCallback? onSkip;

  @override
  Widget build(BuildContext context) {
    if (photos.isEmpty) {
      return CaptureButtons(keyPrefix: keyPrefix, onPick: onPick);
    }
    return CapturePhotoStrip(
      photos: photos,
      keyPrefix: keyPrefix,
      onRemove: onRemove,
      label: imageLabel,
      size: 60,
      actions: _actions(context),
    );
  }

  List<Widget> _actions(BuildContext context) {
    if (input.reading) {
      return [ReadingImage(onSkip: onSkip ?? input.stopReading)];
    }
    final full = limit != null && photos.length >= limit!;
    final theme = context.zhixin;
    return [
      if (!full && onPick != null)
        CaptureButtons(keyPrefix: keyPrefix, compact: true, onPick: onPick),
      if (input.failedKey case final key?)
        forui.FButton(
          mainAxisSize: MainAxisSize.min,
          variant: forui.FButtonVariant.ghost,
          onPress: onRetry == null ? null : () => onRetry!(key),
          prefix: const Icon(FLucideIcons.refreshCw, size: 16),
          child: const Text('重新识别'),
        )
      else if (full && limit! > 1)
        Text(
          '${photos.length} / $limit',
          semanticsLabel: '已达到 $limit 张图片上限',
          style: theme.text.caption.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
    ];
  }
}

class ReadingImage extends StatelessWidget {
  const ReadingImage({super.key, required this.onSkip});
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Semantics(
        liveRegion: true,
        child: Text('正在识别…', style: context.zhixin.text.bodySmall),
      ),
      forui.FButton(
        variant: forui.FButtonVariant.ghost,
        mainAxisSize: MainAxisSize.min,
        onPress: onSkip,
        child: const Text('跳过'),
      ),
    ],
  );
}
