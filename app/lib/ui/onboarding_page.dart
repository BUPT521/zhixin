import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import 'account_login_form.dart';
import 'accent_picker.dart';
import 'failure_feedback.dart';
import 'navigation.dart';
import 'onboarding_consent.dart';
import 'onboarding_controller.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_glass.dart';
import 'zhixin_segmented.dart';
import 'zhixin_toast.dart';

/// 首次启动引导：登录或注册、选择外观两步。
///
/// 用户须知与隐私政策不占一步：进入应用先在登录页上弹同意对话框，同意之前不
/// 发出任何网络请求，匿名上报与更新检查等引导完成、同意之后才执行；同意之后
/// 可以登录，也可以点“先在本机用”不登录进入外观这一步。
///
/// 当前步骤写在 [OnboardingController] 里，进入下一步之前先写进设备
/// 文件；第一次登录换本机空间、整棵界面重建之后，新的页面按登录态把登录这一步
/// 补成已完成，不会退回去重新登录。
///
/// 两步常驻在一个页面栈里，左右划动与底栏四栏共用 [TabSlideStack]；划动只触发
/// 这一步的主操作，写设备文件与写完成标记仍由主操作完成。登录页往前划与“先在
/// 本机用”相同，没有同意这一步，划动不弹对话框。
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.controller});

  final OnboardingController controller;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  /// 有没有一步主操作正在进行；进行中时不接新的操作，也不划到别的步骤。
  bool _busy = false;

  /// 进行中是否已经显示在底栏上。写盘一抬手就结束，按钮立刻换成“正在保存…”
  /// 并变灰再变回来，看起来只是闪了一下；过了 [_busyDisplayDelay] 才换。
  bool _busyShown = false;
  Timer? _busyTimer;

  /// 一抬手就结束的操作不在按钮上显示进行中；超过这一段才说明还在写。
  static const _busyDisplayDelay = Duration(milliseconds: 300);

  String? _error;

  /// 登录表单里的邮箱；换到登录步骤时由表单与找回密码共用。
  final _identifier = TextEditingController();
  final BackdropKey _backdropKey = BackdropKey();

  /// 这一页装上之后是否已经读过一次登录态；重建之后新的 State 会再读一次。
  bool _loginStateChecked = false;

  /// 外观这一步点选之后的选中态：滑块与色块的对勾立刻跟着换，控制器等这两下
  /// 动效走完才换主题；为空时按控制器当前的值显示。
  ThemeMode? _appearanceMode;
  ZhixinAccent? _appearanceAccent;

  OnboardingController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    // 进入应用先问一次须知：登录、注册与找回密码都要在同意之后才能发出请求。
    // 对话框不能点外面或按返回键关掉，选“暂时退出”结束应用。
    WidgetsBinding.instance.addPostFrameCallback((_) => _askConsentOnEntry());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loginStateChecked) return;
    _loginStateChecked = true;
    unawaited(_advanceIfSignedIn());
  }

  @override
  void dispose() {
    _busyTimer?.cancel();
    _identifier.dispose();
    super.dispose();
  }

  /// 重建之后按当前登录态决定登录这一步是否已经完成。
  ///
  /// 登录会在请求途中换本机空间，整棵界面子树重建，登录页在返回之前就已经卸载，
  /// 等不到“登录成功”的返回值；新的应用根装配好之后会话已经写进安全存储，读
  /// 一次登录态就知道这次登录有没有成功。开库失败或读不到时留在登录页，用户
  /// 可以再试。
  Future<void> _advanceIfSignedIn() async {
    if (!mounted || _controller.stage != OnboardingStage.login) return;
    final scope = AppScope.of(context);
    try {
      await scope.ready;
      final snapshot = await scope.accountServices.account.snapshot();
      if (!mounted || !snapshot.signedIn) return;
      await _controller.signedIn();
    } catch (_) {
      // 读不到登录态只影响自动推进，登录页的表单仍然可用。
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    _busyTimer?.cancel();
    _busyTimer = Timer(_busyDisplayDelay, () {
      if (!mounted || !_busy) return;
      setState(() => _busyShown = true);
    });
    try {
      await action();
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _error = describeFailure(
          context,
          error,
          stack,
          action: '保存引导状态',
          kind: 'onboarding',
          kept: '这一页的选择还没有保存',
          next: '可以再试一次',
        );
      });
    } finally {
      _busyTimer?.cancel();
      _busyTimer = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _busyShown = false;
        });
      }
    }
  }

  /// 点选深浅色与主题色：这一页的选中态先换，整棵树等点选动效走完再换主题。
  ///
  /// 换主题那一帧要重建整页，和滑块落位、对勾淡入挤在一起就能看出卡。写下来的
  /// 只是这台手机的外观偏好，不算这一步的主操作，所以底栏的“完成”不禁用，也不
  /// 换成进行中的说法：选完还可以接着选，或者直接完成。写盘失败时选中态退回
  /// 控制器当前的值，并在这一页说明。
  Future<void> _selectAppearanceMode(ThemeMode value) async {
    final scope = AppScope.of(context);
    if (value == (_appearanceMode ?? scope.themeMode.value)) return;
    final delay = context.motionOf(const ZhixinMotion().standard);
    setState(() {
      _appearanceMode = value;
      _error = null;
    });
    try {
      await scope.themeMode.select(value, delay: delay);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _appearanceMode = null;
        _error = describeFailure(
          context,
          error,
          stack,
          action: '保存外观',
          kind: 'onboarding_theme',
          kept: '当前外观没有改动',
          next: '可以再选一次',
        );
      });
    }
  }

  Future<void> _selectAppearanceAccent(ZhixinAccent accent) async {
    final scope = AppScope.of(context);
    if (accent == (_appearanceAccent ?? scope.themeAccent.value)) return;
    final delay = context.motionOf(const ZhixinMotion().standard);
    setState(() {
      _appearanceAccent = accent;
      _error = null;
    });
    try {
      await scope.themeAccent.select(accent, delay: delay);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _appearanceAccent = null;
        _error = describeFailure(
          context,
          error,
          stack,
          action: '保存主题色',
          kind: 'onboarding_accent',
          kept: '当前主题色没有改动',
          next: '可以再选一次',
        );
      });
    }
  }

  /// 匿名统计的首次说明与开关写进设备文件，不依赖数据库；服务还没装配好时
  /// 跳过，首页起来之后按设置里的开关处理。
  ///
  /// 这里只记开关与“说明已看过”，不发这次上报：第一次匿名上报要等引导走完、
  /// 进入首页之后才发出（ADR-0077）。
  Future<void> _completeTelemetry(
    AppScopeState scope, {
    required bool enabled,
  }) async {
    try {
      await scope.ready;
      await scope.accountServices.activeReport.completeNotice(
        enabled: enabled,
        report: false,
      );
    } catch (_) {
      // 引导本身不依赖数据库；这里失败不影响进入首页。
    }
  }

  /// 进入应用时的这一次同意：已经同意过就什么都不做。
  Future<void> _askConsentOnEntry() async {
    if (!mounted || _controller.stage != OnboardingStage.login) return;
    if (_controller.record.consentCurrent) return;
    await _ensureConsent();
  }

  /// 登录、注册与找回密码之前的同意；同意过当前版本就直接放行。
  ///
  /// 进入应用时已经弹过一次，正常走到这里都已经同意；选“暂时退出”会结束
  /// 应用，拿到的假值只是让这次动作停下。
  Future<bool> _ensureConsent() async {
    if (_controller.record.consentCurrent) return true;
    try {
      return await ensureOnboardingConsent(context, controller: _controller);
    } catch (error, stack) {
      if (!mounted) return false;
      setState(() {
        _error = describeFailure(
          context,
          error,
          stack,
          action: '保存用户须知的同意状态',
          kind: 'onboarding_consent',
          kept: '仍然只在本机使用',
          next: '可以再点一次登录',
        );
      });
      return false;
    }
  }

  Future<void> _useLocally() => _run(() async {
    final scope = AppScope.of(context);
    // 先把“只在本机使用”与匿名统计的说明状态写盘，再翻到外观：翻页之后用户
    // 可能马上点下一步，写盘不能还挂在后面。已经同意过的用户只是这次不登录，
    // 同意状态与匿名统计的开关都不动。
    if (!_controller.record.consentCurrent) {
      await _controller.declineTerms();
      await _completeTelemetry(scope, enabled: false);
    }
    await _controller.useLocally();
  });

  Future<void> _finish() => _run(_controller.finish);

  /// 找回密码：直接打开账号页的找回密码形态，不再让用户进去之后再点一次。
  ///
  /// 回来之后按当前登录态重画登录页：换空间时导航树整体重建、这一页可能已经
  /// 换过一个新的，没有登录就仍停在登录页。
  Future<void> _openForgotPassword() async {
    if (!await _ensureConsent()) return;
    if (!mounted) return;
    final scope = AppScope.of(context);
    if (!scope.dataReady) {
      setState(() => _error = '账号服务还没有准备好，可以稍后再试');
      return;
    }
    await openAccount(
      context,
      reset: true,
      identifier: _identifier.text.trim(),
    );
    if (!mounted) return;
    await _advanceIfSignedIn();
  }

  void _handleBack() {
    if (_controller.stage == OnboardingStage.login) {
      // 登录是第一步，没有上一步：返回键退出应用。
      SystemNavigator.pop();
      return;
    }
    _controller.back();
  }

  /// 这一步能不能往前翻；每一步都有主操作，进行中时不接新的操作。
  bool get _canAdvance => !_busy;

  /// 底部按钮与左划共用的前进一步：登录页是本机模式，外观页完成引导。
  Future<void> _advance() async {
    if (!_canAdvance) return;
    switch (_controller.stage) {
      case OnboardingStage.login:
        await _useLocally();
      case OnboardingStage.appearance:
        await _finish();
    }
  }

  /// 底部“上一步”与右划：登录页没有上一步，交给系统返回键退出应用。
  void _back() {
    if (_busy) return;
    _controller.back();
  }

  /// 顶部进度点能不能点：两步之间来回都可以。
  bool _canGoTo(int index) => !_busy && index != _controller.stage.index;

  Future<void> _goTo(int index) async {
    if (!_canGoTo(index)) return;
    final target = OnboardingStage.values[index];
    if (target.index > _controller.stage.index) {
      await _advance();
      return;
    }
    _controller.goTo(target);
  }

  /// 横拖能不能划向某一页：往回只到“上一步”会去的那一步，往前与“先在本机用”
  /// 相同。登录页往前划不弹同意对话框，那是登录、注册与找回密码自己的事。
  bool _canSwipeTo(int index) {
    if (_busy) return false;
    final target = OnboardingStage.values[index];
    if (target.index < _controller.stage.index) {
      return target == _controller.previousStage;
    }
    return true;
  }

  /// 划到相邻的一页：往前沿用这一步的主操作，往回与“上一步”相同。写设备文件、
  /// 换空间这类事情仍由主操作做，划动不另写一套。
  void _swipeTo(int index) {
    if (index < _controller.stage.index) {
      _back();
      return;
    }
    unawaited(_advance());
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: forui.FScaffold(
        // 键盘弹出时整页不重排：底栏留在屏幕底边，由键盘把它连同页面的下半部分
        // 一起盖住；滚动区在键盘停稳之后一次让到键盘上方，输入框与这一步的主
        // 按钮都能滚到键盘上面，页面顶部不跟着键盘上移。
        resizeToAvoidBottomInset: false,
        child: BackdropGroup(
          backdropKey: _backdropKey,
          child: ListenableBuilder(
            listenable: _controller,
            builder: (context, _) => _OnboardingKeyboardShell(
              content: _OnboardingContent(this),
              navigation: _OnboardingNavigation(this),
            ),
          ),
        ),
      ),
    );
  }

  /// 这一页的内容：顶部进度点与两步的页面栈。
  ///
  /// 由 [_OnboardingContent] 在自己的 build 里调用，`context` 落在键盘那一层给
  /// 出的 MediaQuery 之下，取到的内边距不随键盘动画变化。
  Widget _buildContent(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: PageWidth(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _progress(context),
            ),
            Expanded(
              // 与底栏四栏同一套整页滑动：拖动途中相邻两页跟着手指走，松手按划过
              // 的比例或速度决定翻过去还是退回原处，不满足条件的一步不跟手。两步
              // 常驻，翻回来时登录表单里填过的内容还在。上下滚动仍由每一页自己的
              // 滚动区接走。
              child: TabSlideStack(
                index: _controller.stage.index,
                canSwipeTo: _canSwipeTo,
                onSwipe: _swipeTo,
                children: [
                  for (final stage in OnboardingStage.values)
                    _step(context, stage),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 顶部两段进度点；点回去可以直接翻到登录页，往前与主操作相同。
  Widget _progress(BuildContext context) {
    final count = _controller.progressCount;
    final current = _controller.progressIndex.clamp(0, count - 1);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < count; i++)
          _progressDot(context, index: i, current: current),
      ],
    );
  }

  Widget _progressDot(
    BuildContext context, {
    required int index,
    required int current,
  }) {
    final theme = context.zhixin;
    final selected = index == current;
    final reachable = _canGoTo(index);
    // 点本身只有 8 高，外面留 36 的方框当可点区域，读屏与手指都够得到。
    return Semantics(
      key: ValueKey('onboarding-step-$index'),
      button: !selected && reachable,
      enabled: !selected && reachable,
      selected: selected,
      label: selected ? '第 ${index + 1} 步，当前' : '第 ${index + 1} 步',
      excludeSemantics: true,
      onTap: reachable ? () => _goTo(index) : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: reachable ? () => _goTo(index) : null,
        child: SizedBox(
          width: 36,
          height: 36,
          child: Center(
            child: AnimatedContainer(
              duration: context.motionOf(theme.motion.fast),
              curve: theme.motion.move,
              width: selected ? 20 : 8,
              height: 8,
              decoration: BoxDecoration(
                color: index <= current
                    ? theme.colors.primary
                    : theme.colors.outlineVariant,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 底部悬浮液态玻璃胶囊操作区：左边上一步，右边这一步的主操作。
  ///
  /// 与顶栏和首页悬浮底栏保持同一套液态玻璃与超椭圆胶囊轮廓：内容滚动区延伸到
  /// 底部安全区后方，滚动时可从玻璃胶囊背后自然透出；键盘弹出时底栏留在屏幕底边
  /// 由键盘盖住，收起后重新露出。系统开启“减少透明度”或“高对比度”时自动退回
  /// 实色表面。
  ///
  /// 两枚胶囊各贴一侧，两侧留白都取 [_barMargin]：按钮宽度跟着文字走，多出来的
  /// 余量全部留在中间，左边距与右边距因此相等，登录页只有主操作时同样靠右。
  ///
  /// 由 [_OnboardingNavigation] 在自己的 build 里调用：底栏的内边距因此不跟
  /// 键盘动画逐帧变，胶囊在键盘弹出与收起的过程里不动。
  Widget _buildNavigation(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final bottomGap = padding.bottom > 0 ? padding.bottom + 6.0 : 12.0;
    final stage = _controller.stage;
    final forward = switch (stage) {
      OnboardingStage.login => _OnboardingGlassPill(
        label: '先在本机用',
        suffix: const Icon(FLucideIcons.chevronRight),
        onPressed: _busyShown ? null : _useLocally,
      ),
      OnboardingStage.appearance => _OnboardingPrimaryPill(
        label: _busyShown ? '正在保存…' : '完成',
        onPressed: _busyShown ? null : _finish,
      ),
    };
    return SafeArea(
      top: false,
      bottom: false,
      child: PageWidth(
        child: Padding(
          padding: EdgeInsets.fromLTRB(_barMargin, 0, _barMargin, bottomGap),
          child: Row(
            // 两个胶囊各占一侧：中间的余量由 spaceBetween 吸收，胶囊本身按文字
            // 宽度收窄。用 Spacer 加松约束的 Flexible 时，按钮用不满的那一份余量
            // 会留在行尾，右边距看起来比左边宽。
            mainAxisAlignment: stage == OnboardingStage.login
                ? MainAxisAlignment.end
                : MainAxisAlignment.spaceBetween,
            children: [
              if (stage != OnboardingStage.login)
                Flexible(
                  child: _OnboardingGlassPill(
                    label: '上一步',
                    prefix: const Icon(FLucideIcons.chevronLeft),
                    onPressed: _busyShown ? null : _back,
                  ),
                ),
              Flexible(child: forward),
            ],
          ),
        ),
      ),
    );
  }

  Widget _step(BuildContext context, OnboardingStage stage) {
    return switch (stage) {
      OnboardingStage.login => _loginStep(context),
      OnboardingStage.appearance => _appearanceStep(context),
    };
  }

  /// 一页的标题、说明与内容；底部的前后页操作固定在滚动区下面，键盘弹出时
  /// 滚动区按键盘高度在键盘上方结束。
  ///
  /// 两步常驻在页面栈里，出错说明只放在当前这一步，不跟着复制到另外一步。
  Widget _page(
    BuildContext context, {
    required OnboardingStage stage,
    required String title,
    required String description,
    required List<Widget> children,
    Widget? leading,
  }) {
    final theme = context.zhixin;
    final error = stage == _controller.stage ? _error : null;
    return ListView(
      padding: theme.space.scrollInsets(
        context,
        top: theme.space.section,
        bottom: theme.space.section,
        includeTop: false,
        includeBottom: true,
      ),
      children: [
        if (leading != null) ...[leading, SizedBox(height: theme.space.lg)],
        Text(title, style: theme.text.titleLarge),
        SizedBox(height: theme.space.sm),
        Text(
          description,
          style: theme.text.bodyMedium.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        SizedBox(height: theme.space.section),
        ...children,
        if (error != null) ...[
          SizedBox(height: theme.space.md),
          InlineNotice(message: error),
        ],
      ],
    );
  }

  Widget _loginStep(BuildContext context) {
    final theme = context.zhixin;
    return _page(
      context,
      stage: OnboardingStage.login,
      leading: const Align(
        alignment: Alignment.centerLeft,
        child: ZhixinMark(size: 44),
      ),
      title: '登录或注册',
      description: '登录之后可以使用知新服务的模型额度、云端备份与多设备同步。',
      children: [
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: AccountLoginForm(
              identifier: _identifier,
              onForgotPassword: _openForgotPassword,
              // 第一次登录之前先取得用户须知的同意；登录之后换空间重建、页面
              // 卸载，收尾交给应用根部，这里不再读已经卸载的界面。
              ensureConsent: _ensureConsent,
              onSignedIn: (snapshot, {required register}) async {
                await _controller.signedIn();
              },
            ),
          ),
        ),
        SizedBox(height: theme.space.md),
        // 登录的好处写在标题下面，这里只交代哪些功能要登录才能用，两段不重复；
        // 底色与卡片区分开，读起来是附注而不是第二张表单。只写一句：说明越短，
        // 这一步在常见手机上越不用滑动。
        DecoratedBox(
          decoration: ShapeDecoration(
            color: theme.colors.surfaceContainerHigh,
            shape: RoundedSuperellipseBorder(
              borderRadius: theme.radius.control,
            ),
          ),
          child: Padding(
            padding: EdgeInsets.all(theme.space.md),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  // 图标比一行说明矮 2，下移 1 与首行文字视觉居中。
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    FLucideIcons.info,
                    size: 16,
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
                SizedBox(width: theme.space.sm),
                Expanded(
                  child: Text(
                    '模型提示与讲解、云同步等云端功能需要登录才能正常使用。',
                    style: theme.text.bodySmall.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _appearanceStep(BuildContext context) {
    final theme = context.zhixin;
    final scope = AppScope.of(context);
    return _page(
      context,
      stage: OnboardingStage.appearance,
      title: '选择外观',
      description: '深浅色与主题色点选立即生效；不改也可以直接完成，之后在设置里随时可以改。',
      children: [
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ZhixinSegmented<ThemeMode>(
                  selected: _appearanceMode ?? scope.themeMode.value,
                  onChanged: _selectAppearanceMode,
                  segments: const [
                    ZhixinSegment(value: ThemeMode.system, label: '跟随系统'),
                    ZhixinSegment(value: ThemeMode.light, label: '浅色'),
                    ZhixinSegment(value: ThemeMode.dark, label: '深色'),
                  ],
                ),
                const CardDivider(),
                AccentPicker(
                  selected: _appearanceAccent ?? scope.themeAccent.value,
                  onSelected: _selectAppearanceAccent,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 引导页内容：让 [_OnboardingPageState._buildContent] 拿到的 `context` 落在
/// 键盘那一层给出的 MediaQuery 之下。
class _OnboardingContent extends StatelessWidget {
  const _OnboardingContent(this.page);

  final _OnboardingPageState page;

  @override
  Widget build(BuildContext context) => page._buildContent(context);
}

/// 引导页底部操作区：让 [_OnboardingPageState._buildNavigation] 拿到的内边距
/// 不随键盘动画变化。
class _OnboardingNavigation extends StatelessWidget {
  const _OnboardingNavigation(this.page);

  final _OnboardingPageState page;

  @override
  Widget build(BuildContext context) => page._buildNavigation(context);
}

/// 键盘让位：只有这一层跟着 `viewInsets` 重建，页面内容与底栏保持同一份 widget
/// 实例。
///
/// 键盘弹出与收起的过程中，insets 每一帧都在变；按每一帧让位就是整块内容区跟着
/// 键盘逐帧重排，debug 构建下是一段肉眼可见的停顿。这里等 insets 停稳之后才按
/// 最终高度让一次，弹出与收起各重排一帧，过程里内容区不动；中文输入法的候选栏
/// 在打字时来回变高变矮，同样只在停稳之后让一次，不带着页面抖。
///
/// 内容拿到的 [MediaQuery] 把 `viewInsets` 归零、其余保持不变：键盘动画期间这
/// 一份数据每帧都相等，页面内容因此不重建。
class _OnboardingKeyboardShell extends StatefulWidget {
  const _OnboardingKeyboardShell({
    required this.content,
    required this.navigation,
  });

  final Widget content;
  final Widget navigation;

  @override
  State<_OnboardingKeyboardShell> createState() =>
      _OnboardingKeyboardShellState();
}

class _OnboardingKeyboardShellState extends State<_OnboardingKeyboardShell> {
  /// insets 停稳多久算一次让位。60Hz 上键盘动画的相邻两帧间隔约 17ms，动画过程
  /// 中不会触发。
  static const _settleDelay = Duration(milliseconds: 60);

  /// 键盘让位至少变这么多才重新排一次。中文输入法的候选栏在打字时来回变高变矮，
  /// 按每一像素跟随会让整块内容区跟着抖；小变化不动，只让收起与一次明显的升降
  /// 重排。
  static const _keyboardStep = 24.0;

  /// 已经让出的键盘高度。
  double _applied = 0;

  /// 最近一次读到的键盘高度，停稳之后才写进 [_applied]。
  double _pending = 0;

  Timer? _settleTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pending = MediaQuery.viewInsetsOf(context).bottom;
    _settleTimer?.cancel();
    // 收起一定让位；其余只在变化够明显时让，候选栏的一两像素不动。
    final worthSettling =
        _pending == 0 || (_pending - _applied).abs() >= _keyboardStep;
    if (!worthSettling) {
      _settleTimer = null;
      return;
    }
    _settleTimer = Timer(_settleDelay, () {
      if (!mounted) return;
      setState(() => _applied = _pending);
    });
  }

  @override
  void dispose() {
    _settleTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Stack(
      children: [
        Positioned.fill(
          bottom: _applied,
          child: MediaQuery(
            data: media.copyWith(
              viewInsets: media.viewInsets.copyWith(bottom: 0),
            ),
            child: widget.content,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          // 底栏贴着屏幕底边，键盘弹出时不上移，由键盘把它盖住。
          child: MediaQuery.removeViewInsets(
            context: context,
            removeBottom: true,
            child: ZhixinToastClearance(child: widget.navigation),
          ),
        ),
      ],
    );
  }
}

/// 引导底部悬浮胶囊离屏幕左右边缘的距离，与首页悬浮底栏的呼吸留白取同一档。
const double _barMargin = 20.0;

/// 引导底部悬浮的液态玻璃次级胶囊按钮（用于“先在本机用”和“上一步”）。
class _OnboardingGlassPill extends StatelessWidget {
  const _OnboardingGlassPill({
    required this.label,
    required this.onPressed,
    this.prefix,
    this.suffix,
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? prefix;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final fColors = forui.FTheme.of(context).colors;
    final light = fColors.brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final foreground = theme.colors.onSurface;
    final disabledForeground = fColors.disable(foreground);
    final pressedBg = reduceTransparency
        ? theme.colors.surfaceContainerHigh
        : (light
              ? const Color(0xFF000000).withValues(alpha: 0.06)
              : const Color(0xFFFFFFFF).withValues(alpha: 0.10));
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(999),
    );

    return ZhixinLiquidGlass(
      subtleShadow: true,
      child: forui.FButton(
        variant: forui.FButtonVariant.ghost,
        mainAxisSize: MainAxisSize.min,
        prefix: prefix,
        suffix: suffix,
        onPress: onPressed,
        style: forui.FButtonStyleDelta.delta(
          decoration: .delta([
            .base(
              forui.DecorationDelta.value(ShapeDecoration(shape: pillShape)),
            ),
            .exact({.hovered, .pressed}, .shapeDelta(color: pressedBg)),
          ]),
          contentStyle: .delta(
            padding: .value(
              EdgeInsets.fromLTRB(
                prefix != null ? 14 : 20,
                12,
                suffix != null ? 14 : 20,
                12,
              ),
            ),
            textStyle: .delta([
              .all(.delta(color: foreground)),
              .exact({.disabled}, .delta(color: disabledForeground)),
            ]),
            iconStyle: .delta([
              .all(.delta(color: foreground, size: 18)),
              .exact({.disabled}, .delta(color: disabledForeground, size: 18)),
            ]),
          ),
        ),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}

/// 引导最后一步悬浮在底部的胶囊主按钮，与左侧玻璃胶囊保持同一高度、曲率与外投影。
class _OnboardingPrimaryPill extends StatelessWidget {
  const _OnboardingPrimaryPill({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final fColors = forui.FTheme.of(context).colors;
    final light = fColors.brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final pillRadius = BorderRadius.circular(999);
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: pillRadius,
      side: reduceTransparency
          ? BorderSide.none
          : BorderSide(
              color: Colors.white.withValues(alpha: light ? 0.24 : 0.16),
              width: 0.75,
            ),
    );

    return CustomPaint(
      painter: ZhixinGlassShadowPainter(
        borderRadius: pillRadius,
        textDirection: Directionality.of(context),
        light: light,
        reduceTransparency: reduceTransparency,
        subtle: true,
      ),
      child: forui.FButton(
        mainAxisSize: MainAxisSize.min,
        onPress: onPressed,
        style: forui.FButtonStyleDelta.delta(
          decoration: .delta([.all(.shapeDelta(shape: pillShape))]),
          contentStyle: const .delta(
            padding: .value(EdgeInsets.symmetric(horizontal: 22, vertical: 12)),
          ),
        ),
        // 保存超过一抬手的时间才换成“正在保存…”，换的时候淡入并平滑改变宽度。
        child: AnimatedLabel(label, maxLines: 1),
      ),
    );
  }
}
