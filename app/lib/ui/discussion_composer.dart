import 'dart:ui' show ImageFilter;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'capture_entry.dart';
import 'theme.dart';
import 'voice_input_button.dart';
import 'zhixin_icon_button.dart';

/// 讨论页底部悬浮输入条：贴合 iOS 视觉体系的毛玻璃/高质感悬浮圆角框。
///
/// 聚焦时平滑插值描边色，带入来源与待发图片在输入行上方自然展开，
/// 发送与停止生成集中在右侧主按钮上。
class DiscussionComposer extends StatefulWidget {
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
  State<DiscussionComposer> createState() => _DiscussionComposerState();
}

class _DiscussionComposerState extends State<DiscussionComposer> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final light = Theme.of(context).brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final hasSources = widget.broughtSourcesCount > 0;
    final hasPhotos = widget.pickedPhotos.isNotEmpty;

    final surfaceColor = reduceTransparency
        ? colors.card
        : colors.card.withValues(alpha: light ? 0.90 : 0.86);

    final borderColor = _focused
        ? colors.primary
        : colors.outlineVariant.withValues(alpha: light ? 0.9 : 0.75);

    Widget panel = AnimatedContainer(
      duration: context.motionOf(theme.motion.fast),
      curve: theme.motion.move,
      padding: EdgeInsets.fromLTRB(
        theme.space.xs + 2,
        theme.space.xs + 2,
        theme.space.xs + 2,
        theme.space.xs + 2,
      ),
      decoration: ShapeDecoration(
        color: surfaceColor,
        shape: RoundedSuperellipseBorder(
          borderRadius: theme.radius.feature,
          side: BorderSide(color: borderColor, width: _focused ? 1.2 : 0.8),
        ),
        shadows: light
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.06),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ]
            : const [],
      ),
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
                      '已加入 ${widget.broughtSourcesCount} 条来源，发送后清除。',
                      style: theme.text.bodySmall,
                    ),
                  ),
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    size: forui.FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: widget.onClearBroughtSources,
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
                photos: widget.pickedPhotos,
                onRemove: widget.onRemovePhoto,
              ),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              ZhixinIconButton(
                tooltip: '添加图片',
                variant: forui.FButtonVariant.ghost,
                onPressed: widget.sending || widget.pickingPhotos
                    ? null
                    : widget.onPickPhotos,
                icon: FLucideIcons.imagePlus,
              ),
              SizedBox(width: theme.space.xs),
              Expanded(
                child: forui.FTextField(
                  control: .managed(controller: widget.controller),
                  minLines: 1,
                  maxLines: 5,
                  textInputAction: TextInputAction.newline,
                  hint: widget.conversationClosed
                      ? '这条讨论已结束，发消息会重新打开'
                      : '输入问题或添加图片',
                  style: .delta(
                    border: .delta([.all(InputBorder.none)]),
                    color: .delta([.all(Colors.transparent)]),
                  ),
                  suffixBuilder: (_, style, _) => VoiceInputButton(
                    controller: widget.controller,
                    iconSize: 20,
                    style: style.clearButtonStyle,
                  ),
                ),
              ),
              SizedBox(width: theme.space.xs),
              ZhixinIconButton(
                tooltip: widget.sending ? '停止生成' : '发送',
                variant: forui.FButtonVariant.primary,
                size: forui.FButtonSizeVariant.lg,
                iconSize: widget.sending ? 18 : 20,
                onPressed: widget.sending ? widget.onStop : widget.onSend,
                icon: widget.sending
                    ? FLucideIcons.square
                    : FLucideIcons.arrowUp,
              ),
            ],
          ),
        ],
      ),
    );

    if (!reduceTransparency) {
      panel = ClipRSuperellipse(
        borderRadius: theme.radius.feature,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: panel,
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Padding(
        padding: theme.space.pageInsets(
          top: theme.space.xs,
          bottom: theme.space.sm,
        ),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (value) => setState(() => _focused = value),
          child: panel,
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
