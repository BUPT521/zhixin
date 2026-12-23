import 'package:material_ui/material_ui.dart';

/// 自由窗口允许缩到比常规手机更窄。低于完整界面的可读下限时只显示拉宽提示，
/// 不把固定尺寸的底栏、输入条和正文挤在同一个极小窗口里。
class NarrowWindowGuard extends StatefulWidget {
  const NarrowWindowGuard({super.key, required this.child});

  /// 该宽度下学习库的三段页签、筛选与底部导航仍能同屏可读；更窄时提示拉宽。
  static const double minimumReadableWidth = 300;

  final Widget child;

  @override
  State<NarrowWindowGuard> createState() => _NarrowWindowGuardState();
}

class _NarrowWindowGuardState extends State<NarrowWindowGuard> {
  Size? _readableSize;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final readable =
            constraints.maxWidth >= NarrowWindowGuard.minimumReadableWidth;
        if (readable) _readableSize = constraints.biggest;
        final size = _readableSize;
        // 冷启动时等窗口拉宽再开库。已有工作区按上次可读尺寸隐藏，
        // 避免销毁导航栈和输入框，也不让隐藏的页面按极窄尺寸布局。
        if (size == null) return _notice(context);
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fromRect(
              rect: Offset.zero & size,
              child: Visibility(
                visible: readable,
                maintainState: true,
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(size: size),
                  child: widget.child,
                ),
              ),
            ),
            if (!readable) _notice(context),
          ],
        );
      },
    );
  }

  Widget _notice(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ColoredBox(
      color: colors.surface,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.open_in_full_rounded,
                    size: 24,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  '窗口太窄',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '请拖宽窗口或切换到全屏后再使用知新。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
