import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'capture_entry.dart';
import '../design/theme.dart';
import '../design/zhixin_composer.dart';
import '../design/zhixin_glass.dart';

/// 讨论页底部悬浮输入条：实色白胶囊承载输入框，来源说明与待发图片在输入行
/// 上方展开。首页与讨论页共用同一种输入条表面，打开讨论时输入区不换材质。
class DiscussionComposer extends StatelessWidget {
  const DiscussionComposer({
    super.key,
    required this.controller,
    this.page,
    required this.broughtSourcesCount,
    required this.pickedPhotos,
    required this.pickingPhotos,
    required this.sending,
    required this.onClearBroughtSources,
    required this.onPickPhotos,
    required this.onRemovePhoto,
    required this.onSend,
    required this.onStop,
  });

  final TextEditingController controller;

  /// 材料上下文：从材料页进入或在讨论里选过材料时，在输入行上方写
  /// “关于《材料名》第 N 页”；没有材料上下文时不占位置。
  final ({String title, int pageNo})? page;

  final int broughtSourcesCount;
  final List<XFile> pickedPhotos;
  final bool pickingPhotos;
  final bool sending;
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
    final page = this.page;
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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExpandReveal(
                visible: page != null,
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
                        FLucideIcons.bookOpen,
                        size: 14,
                        color: colors.primary,
                      ),
                      SizedBox(width: theme.space.xs),
                      Expanded(
                        child: page == null
                            ? const SizedBox.shrink()
                            : ComposerPageLabel(
                                key: const ValueKey(
                                  'discussion-composer-context',
                                ),
                                source: page,
                              ),
                      ),
                    ],
                  ),
                ),
              ),
              ExpandReveal(
                visible: hasSources,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    theme.space.xs,
                    0,
                    theme.space.xs,
                    theme.space.tight,
                  ),
                  // 大字号下先让操作换行，避免按钮把来源说明挤成逐字竖排。
                  child: OverflowBar(
                    alignment: MainAxisAlignment.spaceBetween,
                    overflowAlignment: OverflowBarAlignment.end,
                    spacing: theme.space.xs,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            FLucideIcons.listChecks,
                            size: 16,
                            color: colors.primary,
                          ),
                          SizedBox(width: theme.space.xs),
                          Flexible(
                            child: Text(
                              '已加入 $broughtSourcesCount 条来源，发送后清除。',
                              style: theme.text.bodySmall,
                            ),
                          ),
                        ],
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
                hint: hasPhotos ? '可直接发图，也可补充说明' : '输入问题或添加内容',
                onSend: pickingPhotos ? null : onSend,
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

  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: const ZhixinMotion().springSnappy,
    reverseCurve: const ZhixinMotion().exit,
  );

  late final Animation<double> _scale = Tween<double>(
    begin: 0.68,
    end: 1.0,
  ).animate(_curve);

  bool _mounted = false;

  @override
  void initState() {
    super.initState();
    _mounted = widget.visible;
  }

  void _syncDurations(BuildContext context) {
    final motion = context.zhixin.motion;
    _controller.duration = context.motionOf(motion.standard);
    _controller.reverseDuration = context.motionOf(motion.fast);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDurations(context);
    if (_controller.duration == Duration.zero) {
      _controller.value = widget.visible ? 1.0 : 0.0;
      _mounted = widget.visible;
    }
  }

  @override
  void didUpdateWidget(covariant DiscussionScrollToBottomButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible == widget.visible) return;
    _syncDurations(context);
    final duration = widget.visible
        ? _controller.duration
        : _controller.reverseDuration;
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
    _curve.dispose();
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
      // 玻璃按钮按下鼓起并从指尖亮起，与顶栏的圆形玻璃按钮同一种反馈。
      child: PressFeedback.glass(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: SizedBox.square(
            dimension: 44,
            child: Center(
              child: ZhixinLiquidGlass(
                subtleShadow: true,
                interactive: true,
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
