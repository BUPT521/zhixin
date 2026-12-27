import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_glass.dart';

/// 已选内容和提问共用同一层外框。只有带入内容时才在输入行上方留出浅色区域。
class ComposerContextBand extends StatelessWidget {
  const ComposerContextBand({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 2, 2, 4),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: theme.colors.primarySoft,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 6),
          child: child,
        ),
      ),
    );
  }
}

/// 页码始终在标题前面。长标题只占一行，读屏仍能读完整材料名。
class ComposerPageLabel extends StatelessWidget {
  const ComposerPageLabel({super.key, required this.source});

  final ({String title, int pageNo}) source;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final page = '第 ${source.pageNo} 页';
    return Semantics(
      label: '关于《${source.title}》$page',
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final scale = MediaQuery.textScalerOf(context);
            final compact = bounds.maxWidth < scale.scale(126);
            final position = Text(
              page,
              maxLines: 1,
              style: theme.text.labelMedium.copyWith(color: colors.primary),
            );
            if (bounds.maxWidth < scale.scale(80)) {
              return Align(
                alignment: AlignmentDirectional.centerStart,
                child: FittedBox(fit: BoxFit.scaleDown, child: position),
              );
            }
            return Row(
              children: [
                if (!compact) ...[
                  Icon(FLucideIcons.bookOpen, size: 15, color: colors.primary),
                  SizedBox(width: theme.space.tight),
                ],
                position,
                SizedBox(width: theme.space.sm),
                Container(width: 1, height: 12, color: colors.outlineVariant),
                SizedBox(width: theme.space.sm),
                Expanded(
                  child: Text(
                    source.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.bodySmall.copyWith(
                      color: colors.onSurface,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 提问输入条的外框：支持纯色画布与悬浮液态玻璃胶囊两种表面。
///
/// 首页与讨论页的底部输入条都悬浮在滚动内容上方，现在都用纯色白胶囊：底色是
/// 页面底色，输入条靠圆角、投影与内部留白从内容上浮起来，不叠一层毛玻璃。
/// 若确需玻璃表面，可设 [glass] 为真；减少透明度或高对比度模式下仍退回实色卡片。
///
/// 两种表面都不随聚焦改变外框：正在输入哪一条由光标、选区与键盘说明，外框再
/// 换一次颜色只是重复。
class ComposerFrame extends StatelessWidget {
  const ComposerFrame({super.key, required this.child, this.glass = false});

  /// 单行外框与表单等高，两端与圆形按钮同心，按钮的点按范围保持 44。
  static final BorderRadius _frameRadius = kFieldRadius;
  static const _inset =
      (ZhixinSpace.fieldHeight - ZhixinSpace.buttonHeight) / 2;

  /// 浅色实色胶囊的柔和外投影：固定实例，避免每次重建分配列表与颜色，
  /// 也让 [AnimatedContainer] 在装饰未变时按引用短路比较。
  static final List<BoxShadow> _lightShadows = List.unmodifiable([
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.07),
      blurRadius: 16,
      offset: const Offset(0, 4),
    ),
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.03),
      blurRadius: 4,
      offset: const Offset(0, 1),
    ),
  ]);

  final Widget child;

  /// 为真时以悬浮液态玻璃胶囊承载输入条；为假时维持纯色卡片。
  final bool glass;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final light = context.isLight;
    // 浅色用纯白卡片配合柔和投影浮起；深色用比内容卡片亮一档的输入表面，滚动卡片经过
    // 背后时仍能自然分层，不依赖描边。
    final surfaceColor = light ? colors.card : colors.field;
    // 隔离内部按钮按压缩放与图标切换动画，避免重绘外框超椭圆与柔和投影。
    final content = RepaintBoundary(child: child);

    final Widget panel;
    if (glass) {
      panel = ZhixinLiquidGlass(
        borderRadius: _frameRadius,
        child: Padding(padding: const EdgeInsets.all(_inset), child: content),
      );
    } else {
      // 描边取底面同色，看不出边，与表单里的输入框同一条规则；聚焦不换描边。
      // AnimatedContainer 已将宽度为 1 的描边计入内边距。
      panel = AnimatedContainer(
        duration: context.motionOf(theme.motion.fast),
        curve: theme.motion.move,
        // 内边距让行内按钮与外框同心。
        padding: const EdgeInsets.all(_inset - 1),
        decoration: ShapeDecoration(
          color: surfaceColor,
          shape: RoundedSuperellipseBorder(
            borderRadius: _frameRadius,
            side: BorderSide(color: surfaceColor, width: 1.0),
          ),
          shadows: light ? _lightShadows : const [],
        ),
        child: content,
      );
    }
    return panel;
  }
}

/// 首页、讨论和材料页共用的提问区。页面决定带哪些内容，输入行始终留在同一位置，
/// 移除最后一条引用或图片时保留焦点、选区与输入法组合文字。
class QuestionComposer extends StatelessWidget {
  const QuestionComposer({
    super.key,
    required this.input,
    this.contextItems = const [],
    this.photos,
  });

  static const horizontalInset = 20.0;
  final ComposerBar input;
  final List<Widget> contextItems;
  final Widget? photos;

  @override
  Widget build(BuildContext context) {
    final space = context.zhixin.space;
    return ComposerFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExpandReveal(
            visible: contextItems.isNotEmpty,
            child: ComposerContextBand(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: contextItems,
              ),
            ),
          ),
          ExpandReveal(
            visible: photos != null,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                space.sm,
                space.xs,
                space.sm,
                space.tight,
              ),
              child: photos,
            ),
          ),
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: input.onPickImage == null ? space.sm : 0,
            ),
            child: input,
          ),
        ],
      ),
    );
  }
}

/// 输入条里的一行：添加内容入口、无边框输入框与右侧圆形主动作按钮。
///
/// 首页与讨论页共用这同一行：左侧是 44 见方的透明加号入口，中间是单行 44 高、
/// 最多长到 [maxLines] 行的无边框输入框，右侧是与外框圆角同心的 44 见方主色圆形
/// 按钮。正在发送时右侧换成停止生成；未发送且传了 [onEmptyAction]、输入为空时
/// 显示空态动作（默认相机拍题），输入内容后换成发送箭头；[onSend] 为空或
/// [enabled] 为假时按钮不可点。
class ComposerBar extends StatelessWidget {
  const ComposerBar({
    super.key,
    required this.controller,
    this.hint = defaultHint,
    this.leadingKey,
    this.fieldKey,
    this.focusNode,
    this.enabled = true,
    this.requireText = false,
    this.maxLines = 5,
    this.textInputAction = TextInputAction.newline,
    this.onSubmit,
    this.onSend,
    this.sendKey,
    this.sending = false,
    this.saving = false,
    this.onStop,
    this.onPickImage,
    this.voiceInput,
    this.pickingImage = false,
    this.onEmptyAction,
    this.emptyIcon,
    this.sendIcon = FLucideIcons.arrowUp,
    this.emptyTooltip,
    this.emptyActionKey,
    this.sendTooltip = '发送',
    this.stopTooltip = '停止生成',
  });

  final TextEditingController controller;

  static const defaultHint = '输入你的问题';

  /// 有图片时，可以用占位语说明文字是可选的。
  final String hint;

  /// 左侧添加内容按钮、输入框、发送按钮与空态按钮的可选定位键。
  final Key? leadingKey;
  final Key? fieldKey;
  final Key? sendKey;
  final Key? emptyActionKey;

  final FocusNode? focusNode;

  /// 为假时整行控件不可交互；仍保留当前应该显示的按钮图标。
  final bool enabled;

  /// 材料页只发文字。讨论页允许空正文配图，首页还支持拍题。
  final bool requireText;
  final int maxLines;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onSubmit;

  /// 为空时发送按钮不可点。
  final VoidCallback? onSend;

  /// 正在发送回答：右侧按钮换成停止，点按走 [onStop]。
  final bool sending;
  final VoidCallback? onStop;

  /// 本机正在保存问题时仍可输入，但不能重复发送或停止并不存在的在线回答。
  final bool saving;

  /// 添加内容；为空时不显示这个入口。
  final VoidCallback? onPickImage;
  final Widget? voiceInput;

  /// 正在选图：添加内容入口先不可点，避免同时开两个相机。
  final bool pickingImage;

  /// 输入为空且未在发送时的右侧动作；传入后会在空态与发送态之间自动切换。
  final VoidCallback? onEmptyAction;
  final IconData? emptyIcon;
  final IconData sendIcon;
  final String? emptyTooltip;
  final String sendTooltip;
  final String stopTooltip;

  static const _fieldPadding = EdgeInsets.symmetric(
    horizontal: 4,
    vertical: 11.5,
  );

  // 左右动作会随附件、语音与发送状态变化，只按输入框分到的宽度切换全角提示。
  String _fittingHint(BuildContext context, double width) {
    if (hint != defaultHint && hint != '补充说明（可选）') return hint;
    final unit = MediaQuery.textScalerOf(context)
        .scale(context.zhixin.text.control.fontSize!);
    final available = width - _fieldPadding.horizontal;
    if (available >= unit * hint.length) return hint;
    if (hint == defaultHint) return available >= unit * 4 ? '输入问题' : '提问';
    return available >= unit * 5 ? '可补充说明' : '可选';
  }

  static final forui.FTextFieldStyleDelta _fieldStyle = .delta(
    constraints: const BoxConstraints(minHeight: 44),
    border: .delta([.all(InputBorder.none)]),
    color: .delta([.all(Colors.transparent)]),
    // 单行高度 15 * 1.4 = 21，配合 minHeight 44 取上下各 11.5，避免多余高度
    // 全落在底部导致占位字与正文整体偏上。
    contentPadding: const .value(_fieldPadding),
  );

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final onPickImage = this.onPickImage;
    final trailing = _ComposerTrailingButton(
      controller: controller,
      enabled: enabled,
      requireText: requireText,
      sending: sending,
      onSend: onSend,
      onStop: onStop,
      onEmptyAction: onEmptyAction,
      sendKey: sendKey,
      emptyActionKey: emptyActionKey,
      emptyIcon: emptyIcon,
      sendIcon: sendIcon,
      emptyTooltip: emptyTooltip,
      sendTooltip: sendTooltip,
      stopTooltip: stopTooltip,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (onPickImage != null) ...[
          _ComposerCircleButton(
            key: leadingKey,
            tooltip: '添加内容',
            icon: FLucideIcons.plus,
            iconSize: 20,
            onPressed: !enabled || sending || saving || pickingImage
                ? null
                : onPickImage,
            filled: false,
          ),
          SizedBox(width: theme.space.xs),
        ],
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => forui.FTextField(
              key: fieldKey,
              control: .managed(controller: controller),
              focusNode: focusNode,
              enabled: enabled,
              minLines: 1,
              maxLines: maxLines,
              textAlignVertical: TextAlignVertical.center,
              textInputAction: textInputAction,
              onSubmit: enabled ? onSubmit : null,
              hint: _fittingHint(context, constraints.maxWidth),
              style: _fieldStyle,
            ),
          ),
        ),
        SizedBox(width: theme.space.xs),
        ?voiceInput,
        if (saving)
          Semantics(
            label: '正在保存问题',
            excludeSemantics: true,
            child: SizedBox.square(
              dimension: 44,
              child: Center(
                child: SizedBox.square(
                  dimension: 20,
                  child: MediaQuery.disableAnimationsOf(context)
                      ? const Icon(FLucideIcons.ellipsis, size: 20)
                      : forui.FCircularProgress(),
                ),
              ),
            ),
          )
        else
          trailing,
      ],
    );
  }
}

/// 右侧主动作按钮：仅在输入“空/非空”状态实际翻转时重建，光标移动、选区变化、
/// 拼音组合或非空文本继续输入时不扫描整段草稿也不触发按钮子树重建。
class _ComposerTrailingButton extends StatefulWidget {
  const _ComposerTrailingButton({
    required this.controller,
    required this.enabled,
    required this.requireText,
    required this.sending,
    required this.onSend,
    required this.onStop,
    required this.onEmptyAction,
    required this.sendKey,
    required this.emptyActionKey,
    required this.emptyIcon,
    required this.sendIcon,
    required this.emptyTooltip,
    required this.sendTooltip,
    required this.stopTooltip,
  });

  final TextEditingController controller;
  final bool enabled;
  final bool requireText;
  final bool sending;
  final VoidCallback? onSend;
  final VoidCallback? onStop;
  final VoidCallback? onEmptyAction;
  final Key? sendKey;
  final Key? emptyActionKey;
  final IconData? emptyIcon;
  final IconData sendIcon;
  final String? emptyTooltip;
  final String sendTooltip;
  final String stopTooltip;

  @override
  State<_ComposerTrailingButton> createState() =>
      _ComposerTrailingButtonState();
}

class _ComposerTrailingButtonState extends State<_ComposerTrailingButton> {
  String _lastText = '';
  bool _isEmpty = true;

  bool _tracks(_ComposerTrailingButton button) =>
      !button.sending && (button.requireText || button.onEmptyAction != null);

  bool get _tracksEmpty => _tracks(widget);

  static bool _isBlank(String text) {
    if (text.isEmpty) return true;
    final first = text.codeUnitAt(0);
    // 可见 ASCII 与常用汉字必然非空白，避免在长草稿输入时扫描整串。
    if ((first > 0x20 && first < 0x7F) ||
        (first >= 0x4E00 && first <= 0x9FFF)) {
      return false;
    }
    return text.trim().isEmpty;
  }

  void _syncFromController() {
    _lastText = widget.controller.text;
    _isEmpty = _isBlank(_lastText);
  }

  void _onTextChanged() {
    final text = widget.controller.text;
    if (text == _lastText) return;
    _lastText = text;
    final nextEmpty = _isBlank(text);
    if (nextEmpty == _isEmpty) return;
    setState(() => _isEmpty = nextEmpty);
  }

  @override
  void initState() {
    super.initState();
    if (_tracksEmpty) {
      _syncFromController();
      widget.controller.addListener(_onTextChanged);
    }
  }

  @override
  void didUpdateWidget(covariant _ComposerTrailingButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasTracking = _tracks(oldWidget);
    final nowTracking = _tracksEmpty;
    if (oldWidget.controller != widget.controller ||
        wasTracking != nowTracking) {
      if (wasTracking) {
        oldWidget.controller.removeListener(_onTextChanged);
      }
      if (nowTracking) {
        _syncFromController();
        widget.controller.addListener(_onTextChanged);
      }
    }
  }

  @override
  void dispose() {
    if (_tracksEmpty) {
      widget.controller.removeListener(_onTextChanged);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final isStop = widget.sending;
    final isEmpty = !isStop && _isEmpty && widget.onEmptyAction != null;
    final key = isStop
        ? null
        : (isEmpty ? widget.emptyActionKey : widget.sendKey);
    final tooltip = isStop
        ? widget.stopTooltip
        : (isEmpty ? (widget.emptyTooltip ?? '拍题') : widget.sendTooltip);
    final icon = isStop
        ? FLucideIcons.square
        : (isEmpty
              ? (widget.emptyIcon ?? FLucideIcons.camera)
              : widget.sendIcon);
    final iconSize = isStop ? 16.0 : 20.0;
    final onPressed =
        !widget.enabled || (!isStop && widget.requireText && _isEmpty)
        ? null
        : (isStop
              ? widget.onStop
              : (isEmpty ? widget.onEmptyAction : widget.onSend));
    return _ComposerCircleButton(
      key: key,
      tooltip: tooltip,
      icon: icon,
      iconSize: iconSize,
      onPressed: onPressed,
      filled: true,
      animateIcon: true,
      animationDuration: context.motionOf(theme.motion.fast),
      switchInCurve: theme.motion.springSnappy,
      switchOutCurve: theme.motion.exit,
    );
  }
}

/// 输入条里的一枚圆形图标按钮，固定 44 见方，与外框的半圆端同心。
class _ComposerCircleButton extends StatelessWidget {
  const _ComposerCircleButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.onPressed,
    required this.filled,
    this.animateIcon = false,
    this.animationDuration = Duration.zero,
    this.switchInCurve = Curves.linear,
    this.switchOutCurve = Curves.linear,
  });

  static final Tween<double> _iconScaleTween = Tween<double>(
    begin: 0.72,
    end: 1.0,
  );

  static Widget _buildIconTransition(
    Widget child,
    Animation<double> animation,
  ) => FadeTransition(
    opacity: animation,
    child: ScaleTransition(
      scale: _iconScaleTween.animate(animation),
      child: child,
    ),
  );

  final String tooltip;
  final IconData icon;
  final double iconSize;
  final VoidCallback? onPressed;
  final bool filled;
  final bool animateIcon;
  final Duration animationDuration;
  final Curve switchInCurve;
  final Curve switchOutCurve;

  @override
  Widget build(BuildContext context) {
    final colors = context.zhixin.colors;
    final fColors = forui.FTheme.of(context).colors;
    final enabled = onPressed != null;
    final backgroundColor = filled
        ? (enabled ? colors.primary : fColors.disable(colors.primary))
        : Colors.transparent;
    final iconColor = filled
        ? (enabled ? colors.onPrimary : fColors.disable(colors.onPrimary))
        : (enabled
              ? colors.onSurfaceVariant
              : colors.onSurfaceVariant.withValues(alpha: 0.38));
    final animate = animateIcon && animationDuration > Duration.zero;
    final glyph = Icon(
      icon,
      key: animate ? ValueKey(icon) : null,
      size: iconSize,
      color: iconColor,
    );
    final child = animate
        ? AnimatedSwitcher(
            duration: animationDuration,
            switchInCurve: switchInCurve,
            switchOutCurve: switchOutCurve,
            transitionBuilder: _buildIconTransition,
            child: glyph,
          )
        : glyph;
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      label: tooltip,
      onTap: onPressed,
      excludeSemantics: true,
      child: PressFeedback.scale(
        enabled: enabled,
        child: Material(
          color: backgroundColor,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            child: SizedBox(width: 44, height: 44, child: Center(child: child)),
          ),
        ),
      ),
    );
  }
}
