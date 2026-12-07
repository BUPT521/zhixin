import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'capture_entry.dart';
import 'theme.dart';
import 'zhixin_composer.dart';

/// 讨论页底部悬浮输入条：采用液态玻璃胶囊承载输入框，来源说明与待发图片在
/// 输入行上方展开，下方聊天消息流上滑时可从输入条背后透出。
class DiscussionComposer extends StatelessWidget {
  const DiscussionComposer({
    super.key,
    required this.controller,
    required this.broughtSourcesCount,
    required this.pickedPhotos,
    required this.pickingPhotos,
    required this.sending,
    required this.conversationClosed,
    required this.onClearBroughtSources,
    required this.onPickPhotos,
    required this.onRemovePhoto,
    required this.onSend,
    required this.onStop,
  });

  final TextEditingController controller;
  final int broughtSourcesCount;
  final List<XFile> pickedPhotos;
  final bool pickingPhotos;
  final bool sending;
  final bool conversationClosed;
  final VoidCallback onClearBroughtSources;
  final VoidCallback onPickPhotos;
  final ValueChanged<int> onRemovePhoto;
  final VoidCallback onSend;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final hasSources = broughtSourcesCount > 0;
    final hasPhotos = pickedPhotos.isNotEmpty;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          theme.space.page,
          theme.space.xs,
          theme.space.page,
          bottomSafe > 0 ? 6.0 : theme.space.sm,
        ),
        child: ComposerFrame(
          glass: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExpandReveal(
                visible: hasSources,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    theme.space.xs,
                    0,
                    theme.space.xs,
                    theme.space.tight,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        FLucideIcons.listChecks,
                        size: 16,
                        color: colors.primary,
                      ),
                      SizedBox(width: theme.space.xs),
                      Expanded(
                        child: Text(
                          '已加入 $broughtSourcesCount 条来源，发送后清除。',
                          style: theme.text.bodySmall,
                        ),
                      ),
                      forui.FButton(
                        variant: forui.FButtonVariant.ghost,
                        size: forui.FButtonSizeVariant.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPress: onClearBroughtSources,
                        child: const Text('不带入'),
                      ),
                    ],
                  ),
                ),
              ),
              ExpandReveal(
                visible: hasPhotos,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    theme.space.xs,
                    0,
                    theme.space.xs,
                    theme.space.tight,
                  ),
                  child: CapturePhotoStrip(
                    photos: pickedPhotos,
                    onRemove: onRemovePhoto,
                  ),
                ),
              ),
              ComposerBar(
                controller: controller,
                hint: conversationClosed ? '这条讨论已结束，发消息会重新打开' : '输入问题或添加图片',
                onSend: onSend,
                sending: sending,
                onStop: onStop,
                onPickImage: onPickPhotos,
                pickingImage: pickingPhotos,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 往上翻看历史消息时浮在输入条上方的“回到最新”小按钮。
class DiscussionScrollToBottomButton extends StatelessWidget {
  const DiscussionScrollToBottomButton({
    super.key,
    required this.visible,
    required this.onPressed,
  });

  final bool visible;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        duration: context.motionOf(theme.motion.fast),
        curve: theme.motion.move,
        opacity: visible ? 1 : 0,
        child: AnimatedScale(
          duration: context.motionOf(theme.motion.fast),
          curve: theme.motion.move,
          scale: visible ? 1 : 0.88,
          child: Semantics(
            button: true,
            label: '回到底部',
            child: Material(
              color: colors.card,
              elevation: 2,
              shadowColor: Colors.black.withValues(alpha: 0.14),
              shape: CircleBorder(
                side: BorderSide(color: colors.outlineVariant, width: 0.8),
              ),
              child: InkWell(
                onTap: onPressed,
                customBorder: const CircleBorder(),
                child: SizedBox(
                  width: 38,
                  height: 38,
                  child: Icon(
                    FLucideIcons.arrowDown,
                    size: 18,
                    color: colors.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
