part of 'workspace_widgets.dart';

// 空态占位、分节进度、分页加载、启动页与首读骨架。

/// 没有内容时的说明：说清这里会放什么，并给出下一步。内容区的左右留白与
/// 列表项同取 [kCardInset]，说明文字与列表里的文字从同一处起排。
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    this.icon,
    this.illustration,
    required this.title,
    this.description,
    this.action,
  }) : assert((icon == null) != (illustration == null));

  final IconData? icon;
  final Widget? illustration;
  final String title;
  final String? description;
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
          if (description case final detail?) ...[
            SizedBox(height: theme.space.xs),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: theme.text.bodyMedium.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ],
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
/// 记录、材料、事项与标签四类列表的空态因此同宽、同位置。
class EmptyCard extends StatelessWidget {
  const EmptyCard({
    super.key,
    this.compactHeight,
    required this.icon,
    required this.title,
    this.description,
    this.action,
  });

  /// 筛选之后一条都不剩时的空态卡：说法与其他空态卡一样，另给一枚“清除筛选”
  /// 浅色小按钮，用户不必回到筛选面板里逐项改回来。
  ///
  /// 列表、查找结果与详情页的整块空态都套这张卡；浮层与对话流里不套卡，仍用
  /// [EmptyState]。
  EmptyCard.filtered({
    Key? key,
    double? compactHeight,
    required String title,
    String? description,
    required VoidCallback onClear,
    String clearLabel = '清除筛选',
    IconData icon = FLucideIcons.filterX,
  }) : this(
         key: key,
         compactHeight: compactHeight,
         icon: icon,
         title: title,
         description: description,
         action: forui.FButton(
           variant: forui.FButtonVariant.secondary,
           size: forui.FButtonSizeVariant.sm,
           mainAxisSize: MainAxisSize.min,
           onPress: onClear,
           child: Text(clearLabel),
         ),
       );

  /// 矮窗口中卡片首屏可用的高度。一般列表不传，沿用居中布局。
  final double? compactHeight;
  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: forui.FCard(
      child: compactHeight != null
          ? _compactCard(context, compactHeight!)
          : EmptyState(
              icon: icon,
              title: title,
              description: description,
              action: action,
            ),
    ),
  );

  Widget _compactCard(BuildContext context, double height) {
    final theme = context.zhixin;
    final scaler = MediaQuery.textScalerOf(context);
    final heading = theme.text.titleMedium;
    final body = theme.text.bodyMedium;
    // 先保留标题和按钮的完整点击区域，剩余高度够一行时再显示说明。
    final inset = ((height - ZhixinSpace.buttonHeight) / 2).clamp(
      0.0,
      theme.space.sm,
    );
    final showDescription =
        height - 2 * inset >=
        (scaler.scale(heading.fontSize!) * heading.height!).ceil() +
            (scaler.scale(body.fontSize!) * body.height!).ceil() +
            2;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: kCardInset, vertical: inset),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: heading),
                if (showDescription && description != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    description!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: body.copyWith(color: theme.colors.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
          if (action != null) ...[SizedBox(width: theme.space.sm), action!],
        ],
      ),
    );
  }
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

/// 进度条复用标题或操作区下方的间距。调用方只切换 [visible]，
/// 保持下方内容的位置，同时让 [HoldVisible] 能完成最短停留。
class BusyLine extends StatelessWidget {
  const BusyLine({super.key, required this.visible, this.height});

  final bool visible;
  final double? height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height ?? context.zhixin.space.sm,
    child: HoldVisible(
      visible: visible,
      builder: (context, shown) => shown
          ? Center(
              child: Semantics(label: '正在处理', child: const forui.FProgress()),
            )
          : const SizedBox.shrink(),
    ),
  );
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
///
/// 转圈同样按 [ZhixinMotion.loadingHold] 停满再换回按钮，翻得很快的一页不会
/// 只闪一下（ADR-0164）。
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
      child: HoldVisible(
        visible: loading,
        builder: (context, shown) => Stack(
          alignment: Alignment.center,
          children: [
            Visibility(
              visible: !shown,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: forui.FButton(
                variant: forui.FButtonVariant.secondary,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: shown ? null : onPressed,
                child: Text(label),
              ),
            ),
            if (shown)
              Semantics(
                label: '正在读取更多内容',
                child: const forui.FCircularProgress(size: .sm),
              ),
          ],
        ),
      ),
    ),
  );
}

/// 没有版面可以占位的等待所用的圈：相机预览与照片解码。
///
/// 页面首读使用 [DelayedListSkeleton]，读完原位换成内容；应用启动用 [StartupSplash]，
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

/// 应用启动与切换账号时的等待页，底色和新芽图标与原生启动图一致。
///
/// 第一帧最多压一秒半（`firstFrameLimit`），开库比这更慢时才露出这一页，所以它
/// 要紧接在启动图后面，不能先转一圈再进首页。底色取页面底色，原生启动图也取
/// 同一底色（浅色 `#F0F1F2`、深色 `#000000`）；新芽图标的高度按 Android 12 及以上的
/// 启动图算，那一版把 108 见方的矢量画到 288 见方，新芽图标在其中占 56，画出来就是
/// [markHeight]，位置取屏幕正中。首页出现时底色不变，只有内容从中间排开。
///
/// 它同时是换空间时的等待页：登录之后换到账号空间、退出登录与删号之后换回本机
/// 空间，都会重新装配一次应用作用域、重新打开一个库，这一段同样没有版面可摆，
/// 停的也是这一页，所以启动与换账号看到的是同一幅画面。
class StartupSplash extends StatelessWidget {
  const StartupSplash({super.key});

  /// 新芽图标的高度，与原生启动图里的大小相同：288 见方的启动图乘上新芽图标占的 56/108。
  static const double markHeight = 288 * 56 / 108;

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: ColoredBox(
      color: context.zhixin.colors.surface,
      child: const Center(child: ZhixinMark(size: markHeight)),
    ),
  );
}

/// 首次读取超过 180 毫秒才显示骨架，结果到达或离开页面立即取消。
class DelayedListSkeleton extends StatefulWidget {
  const DelayedListSkeleton({
    super.key,
    this.rows = 3,
    this.rowHeight = 88,
    this.padding = EdgeInsets.zero,
  });
  final int rows;
  final double rowHeight;
  final EdgeInsetsGeometry padding;

  @override
  State<DelayedListSkeleton> createState() => DelayedListSkeletonState();
}

class DelayedListSkeletonState extends State<DelayedListSkeleton> {
  late final Timer _delay;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _delay = Timer(
      const Duration(milliseconds: 180),
      () => setState(() => _visible = true),
    );
  }

  @override
  void dispose() {
    _delay.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _visible
      ? ListSkeleton(
          rows: widget.rows,
          rowHeight: widget.rowHeight,
          padding: widget.padding,
        )
      : const SizedBox.shrink();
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
    // 手机横屏的固定高度区域可能放不下全部卡片：多出来的裁掉，不报溢出。
    return SingleChildScrollView(
      primary: false,
      physics: const NeverScrollableScrollPhysics(),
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
                  decoration: theme.cardDecoration,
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
