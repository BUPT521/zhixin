import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'capture_entry.dart';
import 'theme.dart';
import 'zhixin_composer.dart';
import 'zhixin_glass.dart';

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
                hint: conversationClosed ? '这条讨论已结束，发消息会重新打开' : '输入问题或添加内容',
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
class DiscussionScrollToBottomButton extends StatefulWidget {
  const DiscussionScrollToBottomButton({
    super.key,
    required this.visible,
    required this.onPressed,
  });

  final bool visible;
  final VoidCallback onPressed;

  @override
  State<DiscussionScrollToBottomButton> createState() =>
      _DiscussionScrollToBottomButtonState();
}

class _DiscussionScrollToBottomButtonState
    extends State<DiscussionScrollToBottomButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.visible ? 1.0 : 0.0,
  )..addStatusListener(_onStatus);

  late final Animation<double> _scale = Tween<double>(
    begin: 0.85,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));

  bool _mounted = false;

  @override
  void initState() {
    super.initState();
    _mounted = widget.visible;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = context.zhixin;
    final duration = context.motionOf(theme.motion.fast);
    _controller.duration = duration;
    _controller.reverseDuration = duration;
    if (duration == Duration.zero) {
      _controller.value = widget.visible ? 1.0 : 0.0;
      _mounted = widget.visible;
    }
  }

  @override
  void didUpdateWidget(covariant DiscussionScrollToBottomButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible == widget.visible) return;
    final theme = context.zhixin;
    final duration = context.motionOf(theme.motion.fast);
    _controller.duration = duration;
    _controller.reverseDuration = duration;
    if (widget.visible) {
      if (!_mounted) setState(() => _mounted = true);
      if (duration == Duration.zero) {
        _controller.value = 1.0;
      } else {
        _controller.forward();
      }
    } else if (duration == Duration.zero) {
      _controller.value = 0.0;
      if (_mounted) setState(() => _mounted = false);
    } else {
      _controller.reverse();
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.visible && mounted) {
      setState(() => _mounted = false);
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_mounted) return const SizedBox.shrink();
    final colors = context.zhixin.colors;
    final reduceTransparency = context.reduceTransparency;

    final pill = Semantics(
      button: true,
      label: '回到底部',
      child: ZhixinLiquidGlass(
        subtleShadow: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: widget.onPressed,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 38,
              height: 38,
              child: Center(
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
    );

    Widget content = ScaleTransition(scale: _scale, child: pill);
    // 半透明模糊材质禁止外包 Opacity / FadeTransition，避免逐帧离屏 SaveLayer 闪烁。
    if (reduceTransparency) {
      content = FadeTransition(opacity: _controller, child: content);
    }
    return IgnorePointer(ignoring: !widget.visible, child: content);
  }
}
