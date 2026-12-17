import 'package:material_ui/material_ui.dart';

import '../design/motion.dart';

/// 页面推入过渡落定之后再构建正文。
///
/// 二级页面的首帧要同时完成整页建树与路由过渡：人格、插件、用户须知与数据版本
/// 这几页的首帧建树都在 29ms 以上，与过渡动画挤在同一帧时掉帧更明显。这里让标题
/// 栏与骨架先跟着过渡走，等路由、底栏与页签过渡结束后再一次性建出正文。
///
/// 没有可等的过渡时（直接挂载的测试、动画已经结束）只延后一帧，界面随后照常
/// 建出正文；已经有内容被替换时（数据回填、开关切换）不再重新等过渡。
class AfterTransitionBuild extends StatefulWidget {
  const AfterTransitionBuild({
    super.key,
    required this.placeholder,
    required this.builder,
  });

  /// 过渡期间显示的占位；应与正文共用同一个滚动控制器并保持同高的骨架。
  final WidgetBuilder placeholder;

  /// 过渡结束后构建的正文。
  final WidgetBuilder builder;

  @override
  State<AfterTransitionBuild> createState() => _AfterTransitionBuildState();
}

class _AfterTransitionBuildState extends State<AfterTransitionBuild> {
  bool _ready = false;
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scheduled) return;
    _scheduled = true;
    _reveal();
  }

  Future<void> _reveal() async {
    await context.afterTransition();
    if (!mounted) return;
    setState(() => _ready = true);
  }

  @override
  Widget build(BuildContext context) =>
      _ready ? widget.builder(context) : widget.placeholder(context);
}
