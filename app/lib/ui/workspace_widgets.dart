import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'after_transition_build.dart';
import 'theme.dart';
import 'zhixin_header.dart';
import 'zhixin_icon_button.dart';

export 'zhixin_header.dart' show PageWidth;

/// 监听内容区垂直滚动偏移并驱动 [ZhixinHeader] 折叠与毛玻璃效果的公共骨架。
class _ScrollTrackedScaffold extends StatefulWidget {
  const _ScrollTrackedScaffold({
    this.header,
    required this.child,
    this.resizeToAvoidBottomInset = true,
    this.primaryScrollController,
  });

  final Widget? header;
  final Widget child;
  final bool resizeToAvoidBottomInset;
  final ScrollController? primaryScrollController;

  @override
  State<_ScrollTrackedScaffold> createState() => _ScrollTrackedScaffoldState();
}

class _ScrollTrackedScaffoldState extends State<_ScrollTrackedScaffold>
    with SingleTickerProviderStateMixin {
  static const double _collapseDistance = 40.0;
  final ValueNotifier<double> _scrollProgress = ValueNotifier<double>(0.0);
  AnimationController? _syncController;
  double _syncFrom = 0.0;
  double _syncTo = 0.0;

  @override
  void dispose() {
    _syncController?.dispose();
    _scrollProgress.dispose();
    super.dispose();
  }

  void _syncProgress(double scrollOffset) {
    final target = (scrollOffset / _collapseDistance).clamp(0.0, 1.0);
    if ((target - _scrollProgress.value).abs() <= 0.005) return;
    final duration = context.motionOf(const ZhixinMotion().emphasized);
    if (duration == Duration.zero) {
      _syncController?.stop();
      _scrollProgress.value = target;
      return;
    }
    _syncFrom = _scrollProgress.value;
    _syncTo = target;
    final controller = _syncController ??= AnimationController(vsync: this)
      ..addListener(_onSyncTick);
    controller
      ..duration = duration
      ..forward(from: 0);
  }

  void _onSyncTick() {
    final controller = _syncController;
    if (controller == null) return;
    final t = const ZhixinMotion().springSnappy.transform(controller.value);
    _scrollProgress.value = _syncFrom + (_syncTo - _syncFrom) * t;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (_syncController?.isAnimating ?? false) {
      _syncController!.stop();
    }
    final next = (notification.metrics.pixels / _collapseDistance).clamp(
      0.0,
      1.0,
    );
    if ((next - _scrollProgress.value).abs() > 0.005) {
      _scrollProgress.value = next;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final header = widget.header;
    // 这里只读 padding 的顶部一项：键盘只改底部 insets，顶部留白在键盘动画期间
    // 不变，这一层因此不会逐帧重建；键盘高度交给 [_PageContentInsets]。
    final topPadding = MediaQuery.paddingOf(context).top;
    final topClearance = header == null
        ? topPadding
        : topPadding + ZhixinHeader.clearanceForContext(context, header);
    final body = PrimaryScrollScope(
      controller: widget.primaryScrollController,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: _PageContentInsets(
          topClearance: topClearance,
          child: widget.child,
        ),
      ),
    );
    final hasBackdropGroup = BackdropGroup.of(context) != null;
    final stack = header == null
        ? body
        : Stack(
            children: [
              Positioned.fill(child: body),
              Positioned(top: 0, left: 0, right: 0, child: header),
            ],
          );
    return ZhixinHeaderScrollScope(
      progress: _scrollProgress,
      onSync: _syncProgress,
      child: forui.FScaffold(
        resizeToAvoidBottomInset: widget.resizeToAvoidBottomInset,
        child: !hasBackdropGroup && header != null
            ? BackdropGroup(child: stack)
            : stack,
      ),
    );
  }
}

/// 详情页内容看到的键盘数据：键盘动画期间每一帧都相等，页面因此不逐帧重建。
///
/// 键盘高度只在这一层读。详情页的让位交给外层 `FScaffold` 的
/// `resizeToAvoidBottomInset`（内容区随键盘缩体），页面里的组件不需要再看
/// `viewInsets`；把 `viewInsets` 归零之后，这一份数据在键盘起落的过程中不变，
/// 订阅到它的列表、输入条与卡片就不会跟着每一帧重建。
class _PageContentInsets extends StatelessWidget {
  const _PageContentInsets({required this.topClearance, required this.child});

  /// 顶栏与状态栏合计占掉的顶部留白。
  final double topClearance;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        padding: media.padding.copyWith(top: topClearance),
        viewInsets: EdgeInsets.zero,
      ),
      child: child,
    );
  }
}

/// 详情页内容与三栏采用相同的最大宽度；页面自建列表控制器时可通过
/// [primaryScrollController] 接入 iOS 状态栏点击回顶。
class DetailScaffold extends StatelessWidget {
  const DetailScaffold({
    super.key,
    this.header,
    this.primaryScrollController,
    this.safeBottom = true,
    required this.child,
  });

  final Widget? header;
  final ScrollController? primaryScrollController;

  /// 是否消费底部系统安全区；自带底部悬浮输入条的页面传假，使列表与胶囊透到
  /// Home Indicator 后方。
  final bool safeBottom;
  final Widget child;

  @override
  Widget build(BuildContext context) => _ScrollTrackedScaffold(
    header: header,
    primaryScrollController: primaryScrollController,
    child: SafeArea(
      top: false,
      bottom: safeBottom,
      child: PageWidth(child: child),
    ),
  );
}

/// 详情页首读的骨架与正文切换：加载期间保留标题栏，内容区按卡片高度摆骨架，
/// 读完之后正文淡入，骨架与正文的替换不在同一帧里整块换掉。
///
/// 设置、开发者、账号与云端备份四页原先各写一份同样的 `Builder`、`FadeIn`
/// 与骨架列表，只有底部留白不同；插件与人格两页还把骨架列表与
/// [AfterTransitionBuild] 各写了一遍。现在只留这一处，各页的过渡与骨架高度
/// 由同一条规则决定。
class DetailLoadingView extends StatelessWidget {
  const DetailLoadingView({
    super.key,
    required this.loading,
    required this.controller,
    required this.builder,
    this.bottom,
    this.skeleton = const ListSkeleton(rows: 3, rowHeight: 96),
    this.waitForTransition = false,
  });

  /// 是否还在首读；为真时显示骨架，为假时淡入 [builder] 建出的正文。
  final bool loading;

  /// 骨架列表与正文共用的滚动控制器。
  final ScrollController controller;

  /// 读完之后的正文；首读期间不构建，与原先各页的写法一致。
  final WidgetBuilder builder;

  /// 骨架列表的底部留白；为空时按页面级留白。
  final double? bottom;

  /// 加载期间的骨架；默认与这几类详情页的卡片同高。
  final Widget skeleton;

  /// 首读之后等路由推入过渡落定再建正文；没有可等的过渡时只延后一帧。
  ///
  /// 插件与人格两页的首帧建树偏重，过渡期间先摆骨架；其余详情页不打开这一项，
  /// 读完立刻显示正文。
  final bool waitForTransition;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    Widget placeholder(BuildContext context) => ListView(
      controller: controller,
      padding: theme.space.scrollInsets(context, bottom: bottom),
      children: [skeleton],
    );
    return Builder(
      builder: (context) {
        if (loading) return placeholder(context);
        // 首读与推入过渡可能重叠：骨架先摆到过渡落定，正文随后整块淡入。
        if (waitForTransition) {
          return AfterTransitionBuild(
            placeholder: placeholder,
            builder: (context) => FadeIn(rise: false, child: builder(context)),
          );
        }
        return FadeIn(
          trigger: loading,
          playOnInit: false,
          rise: false,
          child: builder(context),
        );
      },
    );
  }
}

/// 记录与安排共用的页框：上面一行为分段页签，下面放当前页签的内容。
///
/// 两页的边距与页签位置因此只写一份：换页签时页签本身不移动，内容只在下面换。
/// 搜索与筛选入口都在标题栏右侧，页签上方不再单独留一行。
class TabbedPageFrame extends StatelessWidget {
  const TabbedPageFrame({super.key, required this.tabBar, required this.child});

  /// 分段页签，由页面给出。
  final Widget tabBar;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return SafeArea(
      bottom: false,
      child: PageWidth(
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                theme.space.page,
                theme.space.md,
                theme.space.page,
                0,
              ),
              child: tabBar,
            ),
            SizedBox(height: theme.space.sm),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

/// 等页面进入过渡结束后再给搜索框请求焦点；若期间已经有浮层打开或框体已
/// 聚焦则跳过，免得键盘与过渡动画或筛选菜单打架。
Future<void> focusSearchAfterTransition(
  BuildContext context,
  FocusNode focusNode, {
  bool Function()? skip,
}) async {
  if (!context.mounted) return;
  await context.afterTransition();
  if (!context.mounted || focusNode.hasFocus || (skip?.call() ?? false)) return;
  focusNode.requestFocus();
}

/// 共用搜索框：支持独立查找页、页签内就地查找与主栏只读入口三种用法。
///
/// 左侧固定放大镜图标，右侧在非空且可编辑时显示清除按钮；内部监听 [controller]
/// 切换清除按钮显隐，调用方不必为按钮状态整页重建。
class ZhixinSearchField extends StatelessWidget {
  const ZhixinSearchField({
    super.key,
    required this.controller,
    required this.hint,
    this.focusNode,
    this.readOnly = false,
    this.onTap,
    this.onChanged,
    this.onSubmitted,
    this.onCleared,
    this.clearTooltip = '清除查询',
    this.clearButtonKey,
  });

  final TextEditingController controller;
  final String hint;
  final FocusNode? focusNode;
  final bool readOnly;
  final VoidCallback? onTap;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onCleared;
  final String clearTooltip;
  final Key? clearButtonKey;

  void _clear() {
    controller.clear();
    final clear = onCleared;
    if (clear != null) {
      clear();
    } else {
      onSubmitted?.call('');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 搜索框多数落在页面底色上，输入框多数落在卡片里：两面正好相反。这里把
    // 底面取成卡片色，灰底页面上才浮得出来；表单里的输入框用主题给的那一档
    // 填充面，嵌在卡片里。两种框都只在错误态画描边，聚焦不换底色也不换描边。
    // 形状与高度走主题里的同一档：搜索框和表单输入框在页面上只有一种外观。
    final color = theme.colors;
    InputBorder border(Color side) => OutlineInputBorder(
      borderSide: BorderSide(color: side),
      borderRadius: theme.radius.field,
    );
    return forui.FTextField(
      style: forui.FTextFieldStyleDelta.delta(
        color: forui.FVariantsValueDelta.delta([.all(color.card)]),
        border: forui.FVariantsValueDelta.delta([
          .all(border(color.card)),
          .exact({forui.FTextFieldVariant.error}, border(color.error)),
        ]),
      ),
      focusNode: focusNode,
      control: .managed(
        controller: controller,
        onChange: readOnly || onChanged == null
            ? null
            : (value) => onChanged!(value.text),
      ),
      readOnly: readOnly,
      onTap: onTap,
      textInputAction: TextInputAction.search,
      onSubmit: readOnly ? null : onSubmitted,
      hint: hint,
      prefixBuilder: (context, style, variants) =>
          forui.FTextField.prefixIconBuilder(
            context,
            style,
            variants,
            const Icon(FLucideIcons.search, size: 16),
          ),
      suffixBuilder: readOnly
          ? null
          : (_, style, _) => ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) => value.text.isEmpty
                  ? const SizedBox.shrink()
                  : ZhixinIconButton(
                      key: clearButtonKey,
                      tooltip: clearTooltip,
                      onPressed: _clear,
                      icon: FLucideIcons.x,
                      size: forui.FButtonSizeVariant.sm,
                      style: style.clearButtonStyle,
                    ),
            ),
    );
  }
}

/// 三栏页面（现在、记录、安排）的骨架。
///
/// 三栏外面还有一层带底栏的 [forui.FScaffold]，键盘弹出时它已经按键盘高度把
/// 内容区缩小了一次；页面自己的骨架若再缩一次，内容高度会被扣掉两个键盘高度，
/// 输入区与发送按钮因此被裁掉，键盘上方只剩一条空白。所以这里固定不再按键盘
/// 缩放，需要弹出键盘的详情页仍用 [DetailScaffold] 的默认行为。
class TabScaffold extends StatelessWidget {
  const TabScaffold({
    super.key,
    this.header,
    this.primaryScrollController,
    required this.child,
  });

  final Widget? header;

  /// 页面自建列表控制器时传进来，状态栏点击回顶因此对四个主栏同样生效。
  ///
  /// 一页里同时挂着多个可滚动区域时（记录的材料页签、安排的两个页签），只把
  /// 当前页签的控制器交给这一层，另一页签的列表用自己显式的控制器，免得同一个
  /// 控制器挂上两个位置之后回顶失效。
  final ScrollController? primaryScrollController;

  final Widget child;

  @override
  Widget build(BuildContext context) => _ScrollTrackedScaffold(
    header: header,
    primaryScrollController: primaryScrollController,
    resizeToAvoidBottomInset: false,
    child: SafeArea(top: false, bottom: false, child: child),
  );
}

/// 一节内容的标题：左侧标题与一句说明，右侧可放一个文字动作。
///
/// [first] 为真时去掉上方留白，用在页面第一节。说明只写这一节为什么这样
/// 排或怎么用，读者一看就懂的就不写。
class SectionHeading extends StatelessWidget {
  const SectionHeading({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
    this.first = false,
  });
  final String title;
  final String? subtitle;
  final Widget? action;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.only(
        top: first ? 0 : theme.space.sectionTop,
        // 带文字动作时标题贴近下面所属的卡片，没有动作时按普通节标题留白。
        bottom: action == null ? theme.space.sm : theme.space.xs,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: theme.text.labelLarge.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      subtitle!,
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

/// 区块标题右侧的文字动作：只有主色文字（可带小图标），不画按钮。
///
/// 可点区域高 [height]，比 44 的按钮矮一截，一行标题不再被动作撑高；两侧各外扩
/// 半个内边距，可点在 44 见方以内，而文字与标题栏动作的图标、版心右边界对齐。
class SectionLink extends StatelessWidget {
  const SectionLink({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  static const double height = 40;
  static const double _hitPadding = 10;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final color = onPressed == null
        ? theme.colors.onSurfaceVariant
        : theme.colors.primary;
    return Transform.translate(
      offset: const Offset(_hitPadding, 0),
      child: forui.FTappable.static(
        onPress: onPressed,
        behavior: HitTestBehavior.opaque,
        // 文字动作按下压暗一档：缩放会让一行标题的排版权重跟着抖。
        child: PressFeedback.dim(
          enabled: onPressed != null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: height),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _hitPadding),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 16, color: color),
                    SizedBox(width: theme.space.xs),
                  ],
                  Text(
                    label,
                    style: theme.text.labelLarge.copyWith(
                      fontSize: 12.5,
                      color: color,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 品牌标记：启动页上的那株幼苗，默认颜色与原生启动图一致。
///
/// 图形取自启动页的 `android/.../ic_splash_sprout.xml`（108 见方的视口），与桌面
/// 图标的 `ic_launcher_foreground.xml` 同形：叶片与茎用一色，土块取它的三成半透明。
/// 不传 [ink] 时取品牌蓝，接得上手机上的启动图；用在跟随主题色的位置时（首页没有
/// 启用人格时的头像）由调用方传入主题里的颜色。
class ZhixinMark extends StatelessWidget {
  const ZhixinMark({super.key, this.size = 36, this.ink});

  /// 幼苗的高度；宽度按图形比例约为它的 0.72。
  final double size;

  /// 叶片与茎的颜色，土块取它的三成半透明；为空时取品牌蓝。
  final Color? ink;

  @override
  Widget build(BuildContext context) {
    final brightness = forui.FTheme.of(context).colors.brightness;
    final ink = this.ink ?? ZhixinAccent.blue.primaryFor(brightness);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _SproutPainter(ink: ink, soil: ink.withValues(alpha: 0.35)),
      ),
    );
  }
}

/// 应用图标里的幼苗：两片叶、茎与土块，路径与启动图标的矢量文件一致。
/// 茎在土块上缘截断，半透明的土块盖住茎的下端，芽不压在土块上面；土块
/// 从上缘提亮到下缘压暗，像一块半透明的玻璃，顶缘不画白线。
class _SproutPainter extends CustomPainter {
  const _SproutPainter({required this.ink, required this.soil});

  final Color ink;
  final Color soil;

  /// 幼苗在 108 视口里的包围盒；缩放时以它的中心对齐标记中心。
  static const Rect _bounds = Rect.fromLTRB(33.75, 26, 74.25, 82);

  /// 土块的上缘，茎画到这一行为止。
  static const double _soilTop = 63;

  /// 土块的下缘。
  static const double _soilBottom = 82;

  /// 土块上缘提亮与下缘压暗各占的高度。
  static const double _glassBand = 8;

  static final Path _leftLeaf = Path()
    ..moveTo(53.75, 45)
    ..cubicTo(43.75, 45, 36.75, 39, 35.75, 30)
    ..cubicTo(45.75, 30, 52.75, 36, 53.75, 45)
    ..close();

  static final Path _rightLeaf = Path()
    ..moveTo(53.75, 44)
    ..cubicTo(64.75, 44, 72.75, 37, 74.25, 26)
    ..cubicTo(62.75, 26, 54.75, 33, 53.75, 44)
    ..close();

  static final Path _stem = Path()
    ..addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(51.75, 43, 55.75, 66),
        const Radius.circular(2),
      ),
    );

  static final Path _soil = Path()
    ..addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(33.75, 63, 73.75, 82),
        const Radius.circular(4.5),
      ),
    );

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.height / _bounds.height;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    canvas.translate(-_bounds.center.dx, -_bounds.center.dy);
    final paint = Paint()..color = ink;
    canvas.drawPath(_leftLeaf, paint);
    canvas.drawPath(_rightLeaf, paint);
    // 土块是半透明的，茎整段画完会从土块上透出来，看着像芽压在花盆上；
    // 按土块上缘截断，与 `ic_splash_sprout.xml` 的裁切一致。
    canvas.save();
    canvas.clipRect(
      Rect.fromLTRB(_bounds.left, _bounds.top, _bounds.right, _soilTop),
    );
    canvas.drawPath(_stem, paint);
    canvas.restore();
    paint.color = soil;
    canvas.drawPath(_soil, paint);
    _paintSoilGlass(canvas);
    canvas.restore();
  }

  /// 土块的玻璃质感：整块上缘提亮、下缘压暗，像一块半透明玻璃，顶缘不画
  /// 白线；取值与 `ic_splash_sprout.xml` 里的渐变一致。
  void _paintSoilGlass(Canvas canvas) {
    final sheen = Rect.fromLTRB(
      _bounds.left,
      _soilTop,
      _bounds.right,
      _soilTop + _glassBand,
    );
    final shade = Rect.fromLTRB(
      _bounds.left,
      _soilBottom - _glassBand,
      _bounds.right,
      _soilBottom,
    );
    canvas.save();
    canvas.clipPath(_soil);
    canvas.drawRect(
      sheen,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x38FFFFFF), Color(0x08FFFFFF), Color(0x00FFFFFF)],
          stops: [0.0, 0.5, 1.0],
        ).createShader(sheen),
    );
    canvas.drawRect(
      shade,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0x0F000000)],
        ).createShader(shade),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SproutPainter oldDelegate) =>
      oldDelegate.ink != ink || oldDelegate.soil != soil;
}

/// 状态标签的语气：主色表示进行中或可继续，留意色表示草稿与优先，
/// 中性表示类别与归属，暗淡表示已结束或已取消。
enum TagTone { accent, attention, neutral, muted }

/// 一枚只表示状态的小标签，不接收点击；颜色只表达状态，不表达程度。
class StatusTag extends StatelessWidget {
  const StatusTag(
    this.label, {
    super.key,
    this.tone = TagTone.neutral,
    this.icon,
    this.animated = true,
  });
  final String label;
  final TagTone tone;
  final IconData? icon;

  /// 标签文字会不会变化；不会变化时直接画文字，不挂切换动画的层。
  final bool animated;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final (background, foreground) = switch (tone) {
      TagTone.accent => (colors.primarySoft, colors.primary),
      TagTone.attention => (
        colors.attentionContainer,
        colors.onAttentionContainer,
      ),
      TagTone.neutral => (colors.surfaceContainerHigh, colors.onSurface),
      TagTone.muted => (Colors.transparent, colors.onSurfaceVariant),
    };
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: background,
        shape: RoundedSuperellipseBorder(
          borderRadius: theme.radius.tag,
          side: tone == TagTone.muted
              ? BorderSide(color: colors.outlineVariant)
              : BorderSide.none,
        ),
      ),
      child: Padding(
        // 竖向 2 是标签与文字之间的光学微调，横向取 space.sm。
        padding: EdgeInsets.symmetric(horizontal: theme.space.sm, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: foreground),
              SizedBox(width: theme.space.xs),
            ],
            Flexible(
              // 标签在同步状态、进度与作答状态之间换说法，宽度与文字一起过渡；
              // 同一段文字反复重建时不播动画。
              child: animated
                  ? AnimatedLabel(
                      label,
                      maxLines: 1,
                      style: theme.text.labelMedium.copyWith(color: foreground),
                    )
                  : Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.labelMedium.copyWith(color: foreground),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一行状态标签，放不下时换行。
class TagRow extends StatelessWidget {
  const TagRow({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: context.zhixin.space.tight,
    runSpacing: context.zhixin.space.xs,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: children,
  );
}

/// 列表卡片左侧的类型图标：浅底方块里放图标，进行中的用主色，已结束的暗淡。
class LeadingIcon extends StatelessWidget {
  const LeadingIcon(
    this.icon, {
    super.key,
    this.tone = TagTone.accent,
    this.size = defaultSize,
  });

  /// 列表卡片左侧类型图标的默认边长；[GroupCard.dividerIndent] 按它让开图标。
  static const double defaultSize = 36;

  /// 行首放这个图标时，[GroupCard.dividerIndent] 应让开的宽度。
  ///
  /// 分隔线从标题文字起排：行内边距、图标边长与图标后的间距都由这里算一次，
  /// 各页不再各写一遍加法；换成非默认边长的图标时由 [size] 给出实际值。
  static double indent(ZhixinTheme theme, {double size = defaultSize}) =>
      _rowIndent(theme, size);

  /// [indent] 的上下文版本：只有页面拿到 `BuildContext` 时用。
  static double indentOf(BuildContext context, {double size = defaultSize}) =>
      indent(context.zhixin, size: size);

  final IconData icon;
  final TagTone tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final (background, foreground) = switch (tone) {
      TagTone.accent => (colors.primaryContainer, colors.onPrimaryContainer),
      TagTone.attention => (
        colors.attentionContainer,
        colors.onAttentionContainer,
      ),
      TagTone.neutral => (colors.surfaceContainerHigh, colors.onSurface),
      TagTone.muted => (colors.surfaceContainerHigh, colors.onSurfaceVariant),
    };
    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        color: background,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
      ),
      child: Icon(icon, size: 20, color: foreground),
    );
  }
}

/// 分组卡片的分隔线让开行首内容时的宽度：行内边距 + 行首宽度 + 图标后的间距。
///
/// 行首是 [GroupRow] 的单色图标或 [LeadingIcon] 的方块，两者共用这一条加法，
/// 分隔线从标题文字起排。
double _rowIndent(ZhixinTheme theme, double leading) =>
    theme.space.lg + leading + theme.space.md;

/// 分组行与浮层菜单行共用的内边距：没有说明时上下各留 14，有说明时取 `space.md`。
///
/// 两种行在视觉上属于同一套，内边距原先各写一份；这里只写一次，两处换一行
/// 说明或改一档留白时一起变。
EdgeInsetsGeometry _rowPadding(
  ZhixinTheme theme, {
  required bool hasSubtitle,
}) => EdgeInsets.symmetric(
  horizontal: theme.space.lg,
  vertical: hasSubtitle ? theme.space.md : 14,
);

/// 一组同类入口：共用一张卡片，行与行之间用极细分隔线，行本身不再各带边框。
///
/// 浅色下白卡在微灰画布上自然浮起，配极轻阴影不再画硬框；深色下靠近黑卡片
/// 与纯黑画布的明度差分出边界，同样不画外框。
/// 列表页的整段列表也收进这一层：行用 [GroupRow] 或自绘的整行控件，行间不再留
/// 间距，记录、材料、安排、记忆与查找结果的列表因此和其它分组入口是同一种容器。
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.children, this.dividerIndent});

  final List<Widget> children;

  /// 分隔线左侧让开的宽度；为空时按 [GroupRow] 的单色图标计算。
  ///
  /// 行首换成 [LeadingIcon] 这类更大的图标时由调用方给出实际宽度，分隔线从标题
  /// 文字起排。
  final double? dividerIndent;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final rows = <Widget>[];
    // 只按已经显示的行算分隔线：收起的 [GroupReveal] 不占位置，也不在上下留下
    // 一条没有内容可分的线。
    var shown = 0;
    for (final child in children) {
      if (child is GroupReveal) {
        rows.add(
          ExpandReveal(
            visible: child.visible,
            child: Column(
              children: [
                if (shown > 0)
                  HairlineDivider(
                    indent:
                        dividerIndent ?? _rowIndent(theme, GroupRow.iconSize),
                    color: theme.colors.outlineVariant,
                  ),
                child.child,
              ],
            ),
          ),
        );
        if (child.visible) shown++;
        continue;
      }
      if (shown > 0) {
        // 分隔线从标题文字起排：让开左侧图标与图标后的间距。
        rows.add(
          HairlineDivider(
            indent: dividerIndent ?? _rowIndent(theme, GroupRow.iconSize),
            color: theme.colors.outlineVariant,
          ),
        );
      }
      rows.add(child);
      shown++;
    }
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: _cardShell(context),
        child: ClipRSuperellipse(
          borderRadius: theme.radius.card,
          // 卡片只按行数取高：放进面板的 Flexible 或页面的 Column 时，
          // 铺满剩余高度会把两行的抽屉撑到整屏，下面留一大片空白。
          child: Column(mainAxisSize: MainAxisSize.min, children: rows),
        ),
      ),
    );
  }
}

/// 卡片外框：浅色下白卡配极轻投影、不画描边，深色下靠近黑卡片与纯黑画布的明度差分出边界。
///
/// [GroupCard]、[GroupCardSlice] 与首读骨架 [ListSkeleton] 共用这一种写法，
/// 骨架读完原位换成真卡片时，换的只是卡片里的内容，外框不变。深色同样不画描边，
/// 与浅色、与普通卡片 [forui.FCard] 一致。
ShapeDecoration _cardShell(BuildContext context) {
  final theme = context.zhixin;
  final light = context.isLight;
  return ShapeDecoration(
    color: theme.colors.card,
    shape: RoundedSuperellipseBorder(
      borderRadius: theme.radius.card,
      side: BorderSide.none,
    ),
    shadows: light
        ? [
            BoxShadow(
              color: theme.colors.onSurface.withValues(alpha: 0.03),
              blurRadius: 10,
              offset: const Offset(0, 2),
            ),
          ]
        : null,
  );
}

/// 分组卡片里等数据回来才出现的一行：出现时按高度展开，收起时连同上方的分隔线
/// 一起收掉，下面的行不会多出一条线。
///
/// 给 [GroupCard.children] 直接写 `if (条件) GroupRow(...)` 时，整行是一次插进去
/// 的，卡片高度跟着一下变化，下面的行会跳一下；套一层 [GroupReveal] 之后，
/// [GroupCard] 只在它显示着的时候画分隔线。
class GroupReveal extends StatelessWidget {
  const GroupReveal({super.key, required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ExpandReveal(visible: visible, child: child);
}

/// 分组卡片的按行切片，供 `ListView.builder` 或 `SliverList.builder` 在长列表中按视口
/// 懒加载构建各行，同时保持与整张 [GroupCard] 一致的圆角、投影与分隔线。
class GroupCardSlice extends StatelessWidget {
  const GroupCardSlice({
    super.key,
    required this.index,
    required this.count,
    required this.child,
    this.dividerIndent,
  });

  final int index;
  final int count;
  final Widget child;
  final double? dividerIndent;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final isFirst = index == 0;
    final isLast = index == count - 1;
    final body = isFirst
        ? child
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HairlineDivider(
                indent: dividerIndent ?? _rowIndent(theme, GroupRow.iconSize),
                color: theme.colors.outlineVariant,
              ),
              child,
            ],
          );

    if (isFirst && isLast) {
      return DecoratedBox(
        decoration: _cardShell(context),
        child: ClipRSuperellipse(borderRadius: theme.radius.card, child: body),
      );
    }

    final clipRadius = isFirst
        ? BorderRadius.only(
            topLeft: theme.radius.card.topLeft,
            topRight: theme.radius.card.topRight,
          )
        : isLast
        ? BorderRadius.only(
            bottomLeft: theme.radius.card.bottomLeft,
            bottomRight: theme.radius.card.bottomRight,
          )
        : BorderRadius.zero;

    final painted = CustomPaint(
      painter: _GroupCardSlicePainter(
        isFirst: isFirst,
        isLast: isLast,
        cardColor: theme.colors.card,
        borderRadius: theme.radius.card,
        textDirection: Directionality.of(context),
      ),
      child: isFirst || isLast
          ? ClipRSuperellipse(borderRadius: clipRadius, child: body)
          : body,
    );
    return painted;
  }
}

/// 分组卡片的惰性 Sliver 版本：只构建当前视口可见行，视觉与 [GroupCard] 一致。
class SliverGroupCard extends StatelessWidget {
  const SliverGroupCard({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.dividerIndent,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double? dividerIndent;

  @override
  Widget build(BuildContext context) {
    if (itemCount <= 0) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return SliverList.builder(
      itemCount: itemCount,
      itemBuilder: (context, index) => GroupCardSlice(
        index: index,
        count: itemCount,
        dividerIndent: dividerIndent,
        child: itemBuilder(context, index),
      ),
    );
  }
}

class _GroupCardSlicePainter extends CustomPainter {
  const _GroupCardSlicePainter({
    required this.isFirst,
    required this.isLast,
    required this.cardColor,
    required this.borderRadius,
    required this.textDirection,
  });

  final bool isFirst;
  final bool isLast;
  final Color cardColor;
  final BorderRadius borderRadius;
  final TextDirection textDirection;

  static const double _seamPad = 24.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final fillPaint = Paint()..color = cardColor;
    // 切片只填卡片底色，不画外框：首尾两行按圆角裁出上沿或下沿，中间各行是
    // 矩形。行与行之间由每行上方的发丝线分开，相邻两片的填充色相接，看不出接缝。
    if (!isFirst && !isLast) {
      canvas.drawRect(Offset.zero & size, fillPaint);
      return;
    }

    final clipRect = Rect.fromLTRB(0, 0, size.width, size.height);
    final extendedRect = Rect.fromLTRB(
      0,
      isFirst ? 0 : -_seamPad,
      size.width,
      isLast ? size.height : size.height + _seamPad,
    );
    final rse = borderRadius
        .resolve(textDirection)
        .toRSuperellipse(extendedRect);
    canvas.save();
    canvas.clipRect(clipRect);
    canvas.drawRSuperellipse(rse, fillPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _GroupCardSlicePainter oldDelegate) =>
      oldDelegate.isFirst != isFirst ||
      oldDelegate.isLast != isLast ||
      oldDelegate.cardColor != cardColor ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection;
}

/// 分组里的一行入口：单色图标、标题、可选说明或右侧摘要值，行尾箭头，整行可点。
///
/// 行首图标与行尾箭头都可以省略：浮层里的菜单项只有文字和对勾，步骤预览这类
/// 只读行没有可点动作，两者都不该留下一个空的图标位或箭头位。
class GroupRow extends StatelessWidget {
  const GroupRow({
    super.key,
    this.icon,
    this.leading,
    required this.title,
    this.titleWidget,
    this.subtitle,
    this.subtitleWidget,
    this.trailingText,
    required this.onPress,
    this.suffix,
    this.destructive = false,
    this.mutedWhenDisabled = true,
    this.iconColor,
    this.chevron = true,
  });

  /// 单色小图标；与 [leading] 二选一，给了 [leading] 时忽略这一个，都不给时
  /// 标题从行首起排。
  final IconData? icon;

  /// 自绘的行首控件，例如浅底方块里的 [LeadingIcon]；比 [icon] 大，需要时由
  /// 调用方给出。
  final Widget? leading;

  final String title;

  /// 标题的替代控件，例如只给标题套共享元素转场时传 `ZhixinHero(child: Text(...))`；
  /// 文字样式由这一行统一给出，控件里的 `Text` 不必再写一份。
  final Widget? titleWidget;
  final String? subtitle;

  /// 说明的替代控件，例如状态标签与摘要行；文字样式由这一行统一给出。
  final Widget? subtitleWidget;

  /// 行尾箭头左侧的简短状态值，例如版本号或数量。
  final String? trailingText;

  /// 为空时整行不可点，标题改用次要文字色。
  final VoidCallback? onPress;

  /// 行尾控件的替代；为空时用箭头。
  final Widget? suffix;

  /// 危险操作：图标与标题改用错误色。
  final bool destructive;

  /// 不可点时标题是否改用次要文字色；默认改用。
  ///
  /// 这一行本来就没有主点按、只靠行尾菜单或左右滑动操作时传假，标题保持正文色；
  /// 因为正忙而暂时不可点的行仍用默认值，看得出当前点不了。
  final bool mutedWhenDisabled;

  /// 图标颜色；为空时用次要文字色，需要按状态着色时由调用方给出。
  final Color? iconColor;

  /// 行尾是否画箭头；带 [suffix] 时以 [suffix] 为准，这一项被忽略。
  final bool chevron;

  /// 行首单色图标的边长；[GroupCard.dividerIndent] 按它让开图标。
  static const double iconSize = 20;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.colors.onSurfaceVariant;
    final titleColor = destructive
        ? theme.colors.error
        : onPress == null && mutedWhenDisabled
        ? muted
        : null;
    final leadingWidget =
        leading ??
        (icon == null
            ? null
            : Icon(
                icon,
                size: iconSize,
                color: destructive ? theme.colors.error : iconColor ?? muted,
              ));
    final subtitleContent =
        subtitleWidget ??
        (subtitle == null
            ? null
            : Text(
                subtitle!,
                style: theme.text.bodySmall.copyWith(color: muted),
              ));
    return PressFeedback.tint(
      enabled: onPress != null,
      suppressible: true,
      color: theme.colors.pressed,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          onTap: onPress,
          child: Padding(
            padding: _rowPadding(theme, hasSubtitle: subtitleContent != null),
            child: Row(
              children: [
                if (leadingWidget != null) ...[
                  leadingWidget,
                  SizedBox(width: theme.space.md),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (titleWidget case final titleWidget?)
                        DefaultTextStyle.merge(
                          style: theme.text.bodyLarge.copyWith(
                            color: titleColor,
                          ),
                          child: titleWidget,
                        )
                      else
                        Text(
                          title,
                          style: theme.text.bodyLarge.copyWith(
                            color: titleColor,
                          ),
                        ),
                      if (subtitleContent != null) ...[
                        SizedBox(height: theme.space.xs),
                        DefaultTextStyle.merge(
                          style: theme.text.bodySmall.copyWith(color: muted),
                          child: subtitleContent,
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailingText case final value?) ...[
                  SizedBox(width: theme.space.sm),
                  Text(
                    value,
                    style: theme.text.bodySmall.copyWith(color: muted),
                  ),
                ],
                if (suffix case final suffix?) ...[
                  SizedBox(width: theme.space.sm),
                  suffix is forui.FButton
                      ? SuppressRowHighlight(
                          enabled: suffix.onPress != null,
                          child: suffix,
                        )
                      : suffix,
                ] else if (chevron) ...[
                  SizedBox(width: theme.space.sm),
                  Icon(FLucideIcons.chevronRight, size: 16, color: muted),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 浮层菜单里的一行：排版与 [GroupRow] 相同，点按、焦点与键盘操作仍交给
/// Forui 的菜单项承担，因为浮层的分组、焦点域与关闭都由 [forui.FTileGroup]
/// 统一管理，换成自绘的行会丢掉菜单的焦点顺序与返回键处理。
///
/// 行首默认没有图标，行尾只在选中时画对勾；[titleStyle] 供筛选菜单的组标题
/// 换成小一号的说明文字。
class GroupMenuRow extends StatelessWidget with forui.FTileMixin {
  const GroupMenuRow({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.selected = false,
    this.enabled = true,
    this.onPress,
    this.titleStyle,
    this.subtitleStyle,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final bool selected;
  final bool enabled;
  final VoidCallback? onPress;
  final TextStyle? titleStyle;
  final TextStyle? subtitleStyle;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.colors.onSurfaceVariant;
    final titleColor = enabled ? null : muted;
    final titleTextStyle = (titleStyle ?? theme.text.bodyLarge).copyWith(
      color: titleColor,
    );
    final subtitleTextStyle =
        subtitleStyle ?? theme.text.bodySmall.copyWith(color: muted);
    return forui.FTile.raw(
      enabled: enabled,
      selected: selected,
      onPress: enabled ? onPress : null,
      // 行内自己留出与 GroupRow 相同的边距，Forui 的 raw 内容边距清零。
      style: forui.FItemStyleDelta.delta(
        rawContentStyle: forui.FRawItemContentStyleDelta.delta(
          padding: forui.EdgeInsetsGeometryDelta.value(EdgeInsets.zero),
        ),
      ),
      child: Padding(
        padding: _rowPadding(theme, hasSubtitle: subtitle != null),
        child: Row(
          children: [
            if (leading case final leading?) ...[
              leading,
              SizedBox(width: theme.space.md),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: titleTextStyle),
                  if (subtitle case final subtitle?) ...[
                    SizedBox(height: theme.space.xs),
                    Text(subtitle, style: subtitleTextStyle),
                  ],
                ],
              ),
            ),
            if (selected) ...[
              SizedBox(width: theme.space.sm),
              Icon(FLucideIcons.check, size: 16, color: theme.colors.primary),
            ],
          ],
        ),
      ),
    );
  }
}

/// 没有内容时的说明：说清这里会放什么，并给出下一步。内容区的左右留白与
/// 列表项同取 [kCardInset]，说明文字与列表里的文字从同一处起排。
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    this.icon,
    this.illustration,
    required this.title,
    required this.description,
    this.action,
  }) : assert((icon == null) != (illustration == null));

  final IconData? icon;
  final Widget? illustration;
  final String title;
  final String description;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: kCardInset,
        vertical: theme.space.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          illustration ??
              Icon(icon, size: 28, color: theme.colors.onSurfaceVariant),
          SizedBox(height: theme.space.md),
          Text(
            title,
            style: theme.text.titleMedium,
            textAlign: TextAlign.center,
          ),
          SizedBox(height: theme.space.xs),
          Text(
            description,
            textAlign: TextAlign.center,
            style: theme.text.bodyMedium.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
          if (action != null) ...[SizedBox(height: theme.space.md), action!],
        ],
      ),
    );
  }
}

/// 列表为空时的一张说明卡：列表里的一行换成 [EmptyState]，外面套上与列表项
/// 同一种圆角与填充色的卡片。
///
/// 外面再包一层撑满宽度的盒子，放在可滚动的列表里时不会按文字的固有宽度缩窄；
/// 记录、材料、事项与目标四类列表的空态因此同宽、同位置。
class EmptyCard extends StatelessWidget {
  const EmptyCard({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.action,
  });

  /// 筛选之后一条都不剩时的空态卡：说法与其他空态卡一样，另给一枚“清除筛选”
  /// 描边小按钮，用户不必回到筛选面板里逐项改回来。
  ///
  /// 列表、查找结果与详情页的整块空态都套这张卡；浮层与对话流里不套卡，仍用
  /// [EmptyState]。
  EmptyCard.filtered({
    Key? key,
    required String title,
    required String description,
    required VoidCallback onClear,
    IconData icon = FLucideIcons.filterX,
  }) : this(
         key: key,
         icon: icon,
         title: title,
         description: description,
         action: forui.FButton(
           variant: forui.FButtonVariant.outline,
           size: forui.FButtonSizeVariant.sm,
           mainAxisSize: MainAxisSize.min,
           onPress: onClear,
           child: const Text('清除筛选'),
         ),
       );

  final IconData icon;
  final String title;
  final String description;
  final Widget? action;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: forui.FCard(
      child: EmptyState(
        icon: icon,
        title: title,
        description: description,
        action: action,
      ),
    ),
  );
}

/// 一段局部的空列表说明：比 [EmptyState] 轻，不占一张卡片，只写一句这里会放
/// 什么。用在页面里某一节的小列表为空时；整块内容为空仍用 [EmptyCard]。
class EmptyHint extends StatelessWidget {
  const EmptyHint({super.key, required this.message, this.icon});

  final String message;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.only(bottom: theme.space.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon case final icon?) ...[
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(icon, size: 16, color: theme.colors.onSurfaceVariant),
            ),
            SizedBox(width: theme.space.xs),
          ],
          Expanded(
            child: Text(
              message,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 就地说明的语气：失败用错误描边与警示图标，信息用卡片描边、不带图标。
enum NoticeTone { failure, info }

/// 某一段读取或操作失败、或者要停一会儿的说明：就地说明保留状态与下一步，
/// 不把整页换成一个错误。
///
/// 讨论与学习页的失败提示原先另有一份实现，图标尺寸与内边距已经分叉；现在
/// 只有这一处。需要按钮时由 [onRetry] 给，需要多个动作时由 [actions] 给。
/// 一次性的结果不进这里，见 [showToast]。
///
/// 一次说明多半是首读或操作之后才读到，插进版面时按高度展开并淡入，下面的内容
/// 跟着让位，不再整块跳一下；已经说明着的内容换一句话时不重播这段。
class InlineNotice extends StatelessWidget {
  const InlineNotice({
    super.key,
    required this.message,
    this.onRetry,
    this.retryLabel = '重试',
    this.actions = const [],
    this.margin,
    this.tone = NoticeTone.failure,
  });
  final String message;
  final VoidCallback? onRetry;
  final String retryLabel;
  final List<Widget> actions;

  /// 说明块外面的留白；为空时底部留一档间距。
  final EdgeInsetsGeometry? margin;

  /// 说明的语气；不改配色与图标时默认按失败处理。
  final NoticeTone tone;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final failed = tone == NoticeTone.failure;
    final notice = Padding(
      padding: margin ?? EdgeInsets.only(bottom: theme.space.sm),
      child: DecoratedBox(
        // 说明块底是卡片色，压在页面上已经分得出来；只有失败态保留一圈错误色
        // 描边，中性说明不画边。
        decoration: ShapeDecoration(
          color: theme.colors.card,
          shape: RoundedSuperellipseBorder(
            borderRadius: theme.radius.card,
            side: failed
                ? BorderSide(color: theme.colors.error.withValues(alpha: 0.4))
                : BorderSide.none,
          ),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            theme.space.md,
            theme.space.md,
            theme.space.sm,
            actions.isEmpty ? theme.space.sm : theme.space.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (failed) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        FLucideIcons.circleAlert,
                        size: 18,
                        color: theme.colors.error,
                      ),
                    ),
                    SizedBox(width: theme.space.sm),
                  ],
                  Expanded(child: Text(message, style: theme.text.bodyMedium)),
                  if (onRetry != null)
                    forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      size: forui.FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: onRetry,
                      child: Text(retryLabel),
                    ),
                ],
              ),
              if (actions.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: theme.space.xs),
                  child: Wrap(
                    spacing: theme.space.sm,
                    runSpacing: theme.space.xs,
                    children: actions,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return ExpandReveal(visible: true, animateOnInit: true, child: notice);
  }
}

/// 同一张卡片里两组内容之间的分隔线：1 像素高，上下各留一档间距。
///
/// 设置页、引导页与购买面板原先各写一份同样的 `Padding` 加 `ColoredBox`；
/// 默认上下各留 `space.md`，紧凑的分组传 `space.sm`。线色取
/// [ZhixinColors.outlineVariant]，与对话框、面板的描边同一档。
class CardDivider extends StatelessWidget {
  const CardDivider({super.key, this.gap});

  /// 上下各留的间距；为空时取 `space.md`。
  final double? gap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: gap ?? theme.space.md),
      child: SizedBox(
        height: 1,
        child: ColoredBox(color: theme.colors.outlineVariant),
      ),
    );
  }
}

/// 发丝分隔线：对齐 1 个物理像素高，用于分组列表的行间与浮层里的动作分隔，颜色默认
/// 取容器描边色。避免固定 0.5 逻辑像素在 2.75x/3x 屏上落成非整数物理像素导致滚动
/// 闪烁。卡片内两组内容之间的分段仍用 [CardDivider]。
class HairlineDivider extends StatelessWidget {
  const HairlineDivider({
    super.key,
    this.indent = 0,
    this.endIndent = 0,
    this.color,
  });

  final double indent;
  final double endIndent;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final hairline = dpr > 0 ? 1.0 / dpr : 0.5;
    return Divider(
      height: hairline,
      thickness: hairline,
      indent: indent,
      endIndent: endIndent,
      color: color ?? context.zhixin.colors.outlineVariant,
    );
  }
}

/// 一段区域内正在进行的异步操作：操作区上方一条细进度条。
///
/// 页面与分节级的等待统一用这一条 `FProgress`，不再在内容区里另摆一个转圈；
/// 按钮里与列表行尾的等待仍用 `FCircularProgress`，大小跟着所在控件走。上下默认
/// 留一档间距，紧跟在标题下面的可以传 [padding] 收掉。
///
/// 出现与收起按高度展开：它插在表单、标题与列表之间，直接换行会让下面的内容
/// 整块跳一档；系统要求减少动态效果时直接到终态。
class BusyLine extends StatelessWidget {
  const BusyLine({super.key, this.visible = true, this.padding});

  /// 为假时不占位置；用于按状态给一行 `if` 之外的写法。
  final bool visible;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    // 进度线出现与消失都按高度展开：它插在内容区上方，直接换行会让下面的标题、
    // 表单与列表整块跳一下。系统要求减少动态效果时 ExpandReveal 直接到终态。
    return ExpandReveal(
      visible: visible,
      animateOnInit: true,
      child: Padding(
        padding:
            padding ?? EdgeInsets.symmetric(vertical: context.zhixin.space.sm),
        child: const forui.FProgress(),
      ),
    );
  }
}

/// 列表滚到离底部一屏以内时自动读下一页。
///
/// 包在可滚动列表外面，监听它冒上来的滚动通知：接近底部时触发一次
/// [onLoadMore]，等这一页读完（[enabled] 变回假再变真）才重新武装；列表还没
/// 长到能滚动时，布局尺寸变化补一次判断，首屏只有几条结果时也会接着读。
/// 底部的 [LoadMoreFooter] 仍然保留，读取失败或用户不想等时可以点。
class AutoLoadMore extends StatefulWidget {
  const AutoLoadMore({
    super.key,
    required this.enabled,
    required this.onLoadMore,
    required this.child,
  });

  /// 是否还有下一页可读且当前没有在读；由调用方按分页状态给出。
  final bool enabled;

  final VoidCallback onLoadMore;
  final Widget child;

  /// 距底部多近开始读下一页。
  static const double threshold = 240;

  @override
  State<AutoLoadMore> createState() => _AutoLoadMoreState();
}

class _AutoLoadMoreState extends State<AutoLoadMore> {
  bool _armed = true;
  bool _pending = false;

  @override
  void didUpdateWidget(covariant AutoLoadMore oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 一页读完、可以读下一页时重新武装；正在读时不再重复触发。
    if (!oldWidget.enabled && widget.enabled) _armed = true;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    _evaluate(notification.metrics);
    return false;
  }

  bool _onMetrics(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    _evaluate(notification.metrics);
    return false;
  }

  void _evaluate(ScrollMetrics metrics) {
    if (!metrics.hasContentDimensions || metrics.axis != Axis.vertical) return;
    if (!widget.enabled) {
      _armed = true;
      return;
    }
    final threshold = AutoLoadMore.threshold;
    if (metrics.extentAfter > threshold) {
      if (metrics.extentAfter > threshold * 2) _armed = true;
      return;
    }
    if (!_armed || _pending) return;
    _armed = false;
    _pending = true;
    // 触发发生在滚动通知里，放到下一帧再读，避免在布局或滚动途中改列表。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (mounted && widget.enabled) widget.onLoadMore();
    });
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _onMetrics,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: widget.child,
      ),
    );
  }
}

/// 列表底部“读取更多”的统一样式：正在读时转圈，否则给一个文字按钮。
class LoadMoreFooter extends StatelessWidget {
  const LoadMoreFooter({
    super.key,
    required this.label,
    required this.loading,
    required this.onPressed,
  });
  final String label;
  final bool loading;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: context.zhixin.space.md),
    child: Center(
      child: loading
          ? const forui.FCircularProgress(size: .sm)
          : forui.FButton(
              variant: forui.FButtonVariant.outline,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: onPressed,
              child: Text(label),
            ),
    ),
  );
}

/// 没有版面可以占位的等待所用的圈：相机预览与照片解码。
///
/// 页面首读一律用 [ListSkeleton]，读完原位换成内容；应用启动用 [StartupSplash]，
/// 只有上面这两处等待的内容还没有形状，才居中转圈。
///
/// 圈定在 [diameter]：Forui 的 `FCircularProgress` 默认取正文字号，手机上只有
/// 18，看上去只是一个图标，读不出“正在读取”。按钮、列表行与照片上的指示仍用
/// `sm`、`xs`，大小跟着所在控件走，只有这类整屏等待放大并取主色。
class PageLoading extends StatelessWidget {
  const PageLoading({super.key});

  /// 圆的直径，与 Material 圆形进度条的默认直径一致，两种组件互换时页面
  /// 的分量相当。
  static const double diameter = 36;

  @override
  Widget build(BuildContext context) => Center(
    child: forui.FCircularProgress(
      style: .delta(
        iconStyle: .delta(size: diameter, color: context.zhixin.colors.primary),
      ),
    ),
  );
}

/// 应用作用域整屏等待的页：底色与那株幼苗都按原生启动图画，看上去只是启动图多停了一会儿。
///
/// 第一帧最多压一秒半（`firstFrameLimit`），开库比这更慢时才露出这一页，所以它
/// 要紧接在启动图后面，不能先转一圈再进首页。底色取页面底色，原生启动图也取
/// 同一底色（浅色 `#F0F1F2`、深色 `#000000`）；幼苗的高度按 Android 12 及以上的
/// 启动图算，那一版把 108 见方的矢量画到 288 见方，幼苗在其中占 56，画出来就是
/// [markHeight]，位置取屏幕正中。首页出现时底色不变，只有内容从中间排开。
///
/// 它同时是换空间时的等待页：登录之后换到账号空间、退出登录与删号之后换回本机
/// 空间，都会重新装配一次应用作用域、重新打开一个库，这一段同样没有版面可摆，
/// 停的也是这一页，所以启动与换账号看到的是同一幅画面。
class StartupSplash extends StatelessWidget {
  const StartupSplash({super.key});

  /// 幼苗的高度，与原生启动图里的大小相同：288 见方的启动图乘上幼苗占的 56/108。
  static const double markHeight = 288 * 56 / 108;

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: ColoredBox(
      color: context.zhixin.colors.surface,
      child: const Center(child: ZhixinMark(size: markHeight)),
    ),
  );
}

/// 首读时的占位骨架：几张与真实卡片同高的静态卡片，读完原位换成内容。
///
/// 卡片里按高度摆出标题、正文与标签的灰条，看上去是一张还没填字的卡片，
/// 而不是一个空框；高一些的卡片在标题右侧同时摆一块标签，末尾收一条更短的
/// 页脚，分量与列表里的那一行相当。每张的条长略有不同，几张叠在一起不像复制
/// 出来的。灰条取 [ZhixinColors.skeleton]，深浅两套外观下都看得见。
///
/// 不做闪光或呼吸动画：动效口径里不循环，而且不断变化的占位更妨碍阅读。
/// 高度固定，替换前后页面高度不变，下面的内容不会跟着移动。
class ListSkeleton extends StatelessWidget {
  const ListSkeleton({
    super.key,
    this.rows = 3,
    this.rowHeight = 88,
    this.padding = EdgeInsets.zero,
  });

  final int rows;
  final double rowHeight;
  final EdgeInsetsGeometry padding;

  /// 各张卡片标题条占卡片内宽的比例，几张叠在一起不像复制出来的。
  static const _titleWidths = [0.46, 0.62, 0.38, 0.54];

  /// 正文各行的长度，一张卡片里接着往下排。
  static const _lineWidths = [0.92, 0.84, 0.9, 0.74, 0.8];

  static const _titleHeight = 14.0;
  static const _lineHeight = 10.0;
  static const _chipHeight = 18.0;
  static const _chipWidth = 52.0;
  static const _metaHeight = 8.0;
  static const _metaWidth = 0.34;

  /// 标题与正文、正文各行之间的间隔。
  static const _gap = 8.0;

  /// 一张卡片最多摆几行正文：再高也按五行收住，占位不比真实内容还满。
  static const _maxLines = 5;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 矮卡片收紧上下内边距，至少留得下标题与一行正文。
    final vertical = rowHeight < 80 ? theme.space.md : theme.space.lg;
    final inner = rowHeight - vertical * 2;
    return Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var row = 0; row < rows; row++)
            Padding(
              padding: EdgeInsets.only(bottom: theme.space.sm),
              child: Semantics(
                label: '正在读取',
                child: Container(
                  height: rowHeight,
                  padding: EdgeInsets.symmetric(
                    horizontal: theme.space.lg,
                    vertical: vertical,
                  ),
                  decoration: _cardShell(context),
                  child: ExcludeSemantics(child: _bars(theme, row, inner)),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 按卡片内高从上往下摆条：标题与标签一行，正文接着往下排，还有余量时收一条
  /// 页脚；放不下的不摆，宁可空着也不把卡片撑开。
  Widget _bars(ZhixinTheme theme, int row, double inner) {
    final color = theme.colors.skeleton;
    final items = <Widget>[];
    var left = inner;

    void push(double height, Widget bar, {double gap = _gap}) {
      if (items.isNotEmpty) {
        items.add(SizedBox(height: gap));
        left -= gap;
      }
      items.add(SizedBox(height: height, child: bar));
      left -= height;
    }

    // 标题一行；放得下标签时右侧同时摆一块，位置与记录、设置这些卡片里标题旁的
    // 状态标签相同。
    final withChip = left >= _chipHeight + _gap + _lineHeight;
    final header = withChip ? _chipHeight : _titleHeight;
    if (left >= header) {
      push(
        header,
        _header(
          color,
          withChip: withChip,
          factor: _titleWidths[row % _titleWidths.length],
        ),
      );
    }

    for (var line = 0; line < _maxLines; line++) {
      if (left < _gap + _lineHeight) break;
      push(
        _lineHeight,
        _line(color, _lineWidths[(row + line) % _lineWidths.length]),
      );
    }

    // 高卡片还空着一截时收一条更短的页脚，像真实卡片末尾的条数与时间。
    if (left >= _gap + 4 + _metaHeight) {
      push(_metaHeight, _line(color, _metaWidth, radius: 3), gap: _gap + 4);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: items,
    );
  }

  /// 标题一行：标题条靠左，[withChip] 时右侧跟一块标签。
  Widget _header(
    Color color, {
    required bool withChip,
    required double factor,
  }) {
    final title = SizedBox(
      height: _titleHeight,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: FractionallySizedBox(
          widthFactor: factor,
          heightFactor: 1,
          child: _bar(color, radius: 4),
        ),
      ),
    );
    if (!withChip) return title;
    return Row(
      children: [
        Expanded(child: title),
        const SizedBox(width: _gap),
        SizedBox(
          width: _chipWidth,
          height: _chipHeight,
          child: _bar(color, radius: 6),
        ),
      ],
    );
  }

  /// 正文一行：靠左，长度按 [factor] 取卡片内宽的比例。
  Widget _line(Color color, double factor, {double radius = 4}) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: FractionallySizedBox(
      widthFactor: factor,
      heightFactor: 1,
      child: _bar(color, radius: radius),
    ),
  );

  Widget _bar(Color color, {required double radius}) => DecoratedBox(
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
    ),
  );
}
