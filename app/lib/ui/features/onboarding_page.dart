import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/account_service.dart';
import 'account_dialogs.dart';
import 'account_login_form.dart';
import '../design/accent_picker.dart';
import '../shared/failure_feedback.dart';
import 'navigation.dart';
import 'onboarding_consent.dart';
import 'onboarding_controller.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_glass.dart';
import '../design/zhixin_toast.dart';

/// 首次启动引导：登录、选择外观两步。
///
/// 用户须知与隐私政策不占一步：进入应用先在登录页上弹同意对话框，同意之前不
/// 发出任何网络请求，匿名上报与更新检查等引导完成、同意之后才执行；同意之后
/// 可以登录，也可以点“先在本机用”不登录进入外观这一步。
///
/// 当前步骤写在 [OnboardingController] 里，进入下一步之前先写进设备
/// 文件。登录首个账号后自动进入外观，返回时可以退出当前账号或添加账号。
/// 多个账号都已登录时，用户选好当前账号后再点“继续”。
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
  Future<bool>? _entryConsent;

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
  bool _registerMode = false;

  /// 当前账号的显示名；还没读到时为空，已登录的样子先不写账号名。
  String _accountLabel = '';

  List<SavedAccount> _otherAccounts = const [];
  bool _addingAccount = false;

  /// 登录这一步是否显示已登录的样子。
  bool get _showsAccount => _controller.signedIn && !_addingAccount;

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
    unawaited(
      _loadAccount(
        afterLogin:
            _controller.signedIn && _controller.stage == OnboardingStage.login,
      ),
    );
  }

  @override
  void dispose() {
    _busyTimer?.cancel();
    _identifier.dispose();
    super.dispose();
  }

  /// 读一次当前账号，决定登录这一步显示表单还是已登录的样子。
  ///
  /// 登录会在请求途中换本机空间，整棵界面子树重建，登录页在返回之前就已经卸载，
  /// 等不到“登录成功”的返回值；新的应用根装配好之后会话已经写进安全存储，读
  /// 一次就能拿到账号名。开库失败或读不到时保持当前的样子，用户可以再试。
  Future<void> _loadAccount({bool afterLogin = false}) async {
    if (!mounted) return;
    final scope = AppScope.of(context);
    try {
      await scope.ready;
      if (!mounted) return;
      final account = scope.accountServices.account;
      final snapshot = await account.snapshot();
      if (!mounted) return;
      _showAccount(snapshot);
      final saved = await account.savedAccounts();
      if (!mounted) return;
      setState(() {
        _otherAccounts = saved.where((entry) => !entry.expired).toList();
      });
      if (afterLogin && snapshot.signedIn && !_addingAccount && !_busy) {
        await _controller.loginSucceeded(
          hasOtherAccounts: _otherAccounts.isNotEmpty,
        );
      }
    } catch (_) {
      // 无法确认账号数量时留在当前页，用户仍可手动继续。
    }
  }

  void _showAccount(AccountSnapshot snapshot) {
    setState(() {
      _accountLabel = snapshot.signedIn ? snapshot.displayLabel : '';
    });
    _controller.updateSignedIn(snapshot.signedIn);
  }

  /// 添加账号时原账号保持登录，直到新账号验证成功才切换。
  void _startAddingAccount() {
    if (_busy) return;
    _identifier.clear();
    setState(() {
      _addingAccount = true;
      _registerMode = false;
      _error = null;
    });
  }

  void _cancelAddingAccount() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _addingAccount = false;
      _registerMode = false;
      _error = null;
    });
  }

  Future<void> _logout() async {
    if (_busy) return;
    final scope = AppScope.of(context);
    final deleteSpace = scope.managesSpaces
        ? await askLogout(context, hasOtherAccounts: _otherAccounts.isNotEmpty)
        : false;
    if (deleteSpace == null || !mounted) return;
    await _run(() async {
      await scope.ready;
      if (!mounted) return;
      await scope.accountServices.account.logout(deleteSpace: deleteSpace);
      if (!mounted || scope.managesSpaces) return;
      _identifier.clear();
      await _controller.signedOut();
    }, operation: '退出登录');
  }

  Future<void> _switchAccount(SavedAccount saved) => _run(() async {
    if (!await _ensureConsent() || !mounted) return;
    final account = AppScope.of(context).accountServices.account;
    await account.switchAccount(saved.spaceId);
  }, operation: '切换账号');

  Future<void> _run(
    Future<void> Function() action, {
    String operation = '保存引导状态',
  }) async {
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
      // 对话框收起后仍可能在写同意记录，等它写完再执行用户紧接着点的操作。
      final pending = _entryConsent;
      if (pending != null && (!await pending || !mounted)) return;
      await action();
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _error = describeFailure(
          context,
          error,
          stack,
          action: operation,
          kind: 'onboarding',
          next: retryNext,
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
          next: retryReselect,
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
          next: retryReselect,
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

  /// 旧版登录后可能停在外观页，恢复引导时同样要询问新版须知。
  Future<void> _askConsentOnEntry() async {
    if (!mounted || !_controller.needsTermsAnswer) return;
    _entryConsent = _ensureConsent();
    try {
      await _entryConsent;
    } finally {
      _entryConsent = null;
    }
  }

  /// 登录、注册与找回密码之前的同意；同意过当前版本就直接放行。
  ///
  /// 进入应用时已经弹过一次，正常走到这里都已经同意；选“暂时退出”会结束
  /// 应用，拿到的假值只是让这次动作停下。
  Future<bool> _ensureConsent() async {
    if (_controller.record.consentCurrent) return true;
    if (_entryConsent case final pending?) return pending;
    try {
      return await ensureOnboardingConsent(context, controller: _controller);
    } catch (error, stack) {
      if (!mounted) return false;
      setState(() {
        _error = describeFailure(
          context,
          error,
          stack,
          action: '保存同意状态',
          kind: 'onboarding_consent',
          next: _controller.stage == OnboardingStage.appearance
              ? '请再点一次完成'
              : '请再点一次登录',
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

  Future<void> _finish() => _run(() async {
    if (_controller.needsTermsAnswer && !await _ensureConsent()) return;
    if (mounted) await _controller.finish();
  });

  /// 找回密码：直接打开账号页的找回密码形态，不再让用户进去之后再点一次。
  ///
  /// 回来之后按当前登录态重画登录页：换空间时导航树整体重建、这一页可能已经
  /// 换过一个新的，没有登录就仍停在登录页。
  Future<void> _openForgotPassword() async {
    if (!await _ensureConsent()) return;
    if (!mounted) return;
    final scope = AppScope.of(context);
    if (!scope.dataReady) {
      setState(() => _error = '账号服务尚未就绪，请稍后再试');
      return;
    }
    await openAccount(
      context,
      reset: true,
      identifier: _identifier.text.trim(),
    );
    if (!mounted) return;
    await _loadAccount();
  }

  void _handleBack() {
    if (_busy) return;
    if (_controller.stage == OnboardingStage.login &&
        _controller.signedIn &&
        _addingAccount) {
      _cancelAddingAccount();
      return;
    }
    if (_controller.previousStage == null) {
      // 登录页没有上一步：返回键退出应用。
      SystemNavigator.pop();
      return;
    }
    _controller.back();
  }

  /// 这一步能不能往前翻；每一步都有主操作，进行中时不接新的操作。
  bool get _canAdvance => !_busy;

  Future<void> _continueSignedIn() => _run(() async {
    await _controller.continueSignedIn();
    if (mounted && _addingAccount) _cancelAddingAccount();
  });

  /// 底部按钮与左划共用的前进一步：登录页按登录态继续或进入本机模式，外观页
  /// 完成引导。
  Future<void> _advance() async {
    if (!_canAdvance) return;
    switch (_controller.stage) {
      case OnboardingStage.login:
        await (_controller.signedIn ? _continueSignedIn() : _useLocally());
      case OnboardingStage.appearance:
        await _finish();
    }
  }

  /// 底部“上一步”与右划：登录页没有上一步，交给系统返回键退出应用。
  void _back() {
    if (_busy) return;
    if (_controller.previousStage == null) {
      SystemNavigator.pop();
      return;
    }
    _controller.back();
  }

  /// 顶部进度点能不能点：往前与这一步的主操作相同；往回只到实际上一步。
  bool _canGoTo(int index) {
    if (_busy) return false;
    final current = _controller.stage.index;
    if (index == current) return false;
    if (index < current) {
      return OnboardingStage.values[index] == _controller.previousStage;
    }
    return true;
  }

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
        // 底栏固定在屏幕下沿，由内部布局按底栏与键盘较高的一项为表单留位。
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
            _progress(context),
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
    // 进度点仍高 8，整块按钮区域都能点按。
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
        child: PressFeedback.tint(
          enabled: reachable,
          shape: BoxShape.circle,
          color: theme.colors.pressed,
          child: SizedBox.square(
            dimension: ZhixinSpace.buttonHeight,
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
      ),
    );
  }

  /// 底部悬浮液态玻璃胶囊操作区：左边上一步，右边这一步的主操作。
  ///
  /// 与顶栏和首页底栏共用液态玻璃与超椭圆胶囊轮廓。操作区独占一行，避免
  /// 注册页的协议链接滑到按钮背后。键盘弹出时底栏仍留在屏幕底边。
  ///
  /// 两枚胶囊各贴一侧，两侧留白都取 [_barMargin]：按钮宽度跟着文字走，多出来的
  /// 余量全部留在中间，左边距与右边距因此相等，登录页只有主操作时同样靠右。
  ///
  /// 由 [_OnboardingNavigation] 在自己的 build 里调用：底栏的内边距因此不跟
  /// 键盘动画逐帧变，胶囊在键盘弹出与收起的过程里不动。
  Widget _buildNavigation(BuildContext context) {
    // 下边距按 viewPadding 算：键盘弹起时 padding.bottom 归零（padding =
    // viewPadding − viewInsets），用 padding 会让胶囊跟着键盘动画往下沉一截；
    // viewPadding 在键盘起落的过程里不变，胶囊因此停在原处。
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final bottomGap = bottomInset > 0 ? bottomInset + 6.0 : 12.0;
    final stage = _controller.stage;
    final canGoBack = _controller.previousStage != null;
    final forward = switch (stage) {
      // 添加账号时主操作在表单里，底部可以返回当前账号。
      OnboardingStage.login when _showsAccount => _OnboardingPrimaryPill(
        label: _busyShown ? '正在保存…' : '继续',
        onPressed: _busyShown ? null : _continueSignedIn,
      ),
      OnboardingStage.login when _controller.signedIn => forui.FButton(
        variant: forui.FButtonVariant.ghost,
        mainAxisSize: MainAxisSize.min,
        onPress: _busyShown ? null : _cancelAddingAccount,
        child: const Text('继续用当前账号'),
      ),
      // 登录页的主操作是表单里的登录按钮，“先在本机用”只是底部的次要动作：
      // 不拿玻璃主胶囊，避免一眼看过去最显眼的按钮是“不登录”。
      OnboardingStage.login => forui.FButton(
        variant: forui.FButtonVariant.ghost,
        mainAxisSize: MainAxisSize.min,
        onPress: _busyShown ? null : _useLocally,
        child: const Text('先在本机用'),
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
            mainAxisAlignment: !canGoBack
                ? MainAxisAlignment.end
                : MainAxisAlignment.spaceBetween,
            children: [
              if (canGoBack)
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
    String? description,
    required List<Widget> children,
    Widget? leading,
  }) {
    final theme = context.zhixin;
    final error = stage == _controller.stage ? _error : null;
    // 注册比登录多两行。常规表单约高 650，加上进度与页脚需要约 750。
    // 可用高度不足时只收紧标题区和页边留白，键盘升降不改变这些间距。
    final space = theme.space;
    final compact =
        stage == OnboardingStage.login &&
        _registerMode &&
        MediaQuery.sizeOf(context).height -
                MediaQuery.viewPaddingOf(context).vertical <
            750;
    return ListView(
      padding: space.pageInsets(
        top: stage == OnboardingStage.login
            ? (compact ? space.sm : space.lg)
            : space.section,
        bottom: compact ? space.xs : space.md,
      ),
      children: [
        if (leading != null) ...[
          leading,
          SizedBox(height: compact ? space.sm : space.md),
        ],
        Text(title, style: theme.text.titleLarge),
        if (description != null) ...[
          SizedBox(height: compact ? space.xs : space.sm),
          Text(
            description,
            style: theme.text.bodyMedium.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
        SizedBox(height: compact ? space.md : space.section),
        ...children,
        if (error != null) ...[
          SizedBox(height: theme.space.md),
          InlineNotice(message: error),
        ],
      ],
    );
  }

  /// 登录这一步：没有登录时是表单，登录之后整页换成账号卡，两者淡入淡出。
  Widget _loginStep(BuildContext context) {
    final motion = context.zhixin.motion;
    return AnimatedSwitcher(
      duration: context.motionOf(motion.page),
      switchInCurve: motion.enter,
      switchOutCurve: motion.exit,
      child: KeyedSubtree(
        key: ValueKey(_showsAccount),
        child: _showsAccount ? _signedInStep(context) : _loginForm(context),
      ),
    );
  }

  List<Widget> _savedRows() => [
    for (final saved in _otherAccounts)
      GroupRow(
        icon: FLucideIcons.userRound,
        title: saved.label.isEmpty
            ? '账号 ${saved.spaceId.substring(0, 8)}'
            : saved.label,
        trailingText: '切换',
        onPress: _busy ? null : () => _switchAccount(saved),
      ),
  ];

  /// 已登录时显示当前账号、其他可切换的账号和添加入口。
  Widget _signedInStep(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final error = _controller.stage == OnboardingStage.login ? _error : null;
    return ListView(
      padding: theme.space.pageInsets(
        top: theme.space.section * 2,
        bottom: theme.space.md,
      ),
      children: [
        Center(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              const ZhixinMark(size: 88),
              Positioned(
                right: -8,
                bottom: -8,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primary,
                    shape: BoxShape.circle,
                    border: Border.all(color: colors.surface, width: 3),
                  ),
                  child: SizedBox.square(
                    dimension: 34,
                    child: Icon(
                      FLucideIcons.check,
                      size: 18,
                      color: colors.onPrimary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: theme.space.section),
        Text(
          '账号已登录',
          textAlign: TextAlign.center,
          style: theme.text.titleLarge,
        ),
        if (_otherAccounts.isNotEmpty) ...[
          SizedBox(height: theme.space.sm),
          Text(
            '各账号的学习记录分开保存，只同步当前账号。',
            textAlign: TextAlign.center,
            style: theme.text.bodyMedium.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
        SizedBox(height: theme.space.section),
        GroupCard(
          children: [
            GroupRow(
              icon: FLucideIcons.circleUser,
              iconColor: colors.primary,
              title: _accountLabel.isEmpty ? '知新账号' : _accountLabel,
              subtitle: '当前账号',
              onPress: null,
              mutedWhenDisabled: false,
              suffix: forui.FButton(
                variant: forui.FButtonVariant.ghost,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: _busy ? null : _logout,
                child: const Text('退出'),
              ),
            ),
            ..._savedRows(),
            GroupRow(
              icon: FLucideIcons.userPlus,
              title: '添加账号',
              onPress: _busy ? null : _startAddingAccount,
            ),
          ],
        ),
        if (error != null) ...[
          SizedBox(height: theme.space.md),
          InlineNotice(message: error),
        ],
      ],
    );
  }

  Widget _loginForm(BuildContext context) {
    return _page(
      context,
      stage: OnboardingStage.login,
      leading: const Align(
        alignment: Alignment.centerLeft,
        child: ZhixinMark(size: 44),
      ),
      title: _registerMode ? '注册' : (_addingAccount ? '添加账号' : '登录'),
      // 登录的好处只讲一次：标题下面这一句交代哪些功能要登录，页面上不再另起
      // 一张附注卡重复同一件事，表单与它之间因此只有一处留白。
      description: _addingAccount
          ? '登录成功后切换到新账号，原账号仍保持登录。'
          : '登录后可使用在线讲解、云端备份与多设备同步。',
      children: [
        if (!_addingAccount && !_registerMode && _otherAccounts.isNotEmpty) ...[
          GroupCard(children: _savedRows()),
          SizedBox(height: context.zhixin.space.md),
        ],
        // 注册时收起可切换账号，列表位置变化后仍保留表单状态。
        AccountLoginForm(
          key: const ValueKey('onboarding-login-form'),
          identifier: _identifier,
          onForgotPassword: _openForgotPassword,
          onModeChanged: (register) {
            if (_registerMode == register) return;
            setState(() => _registerMode = register);
          },
          // 两份文件在表单底部以文字链出现，点开走应用内文档页；文档正文从
          // 服务端读取，应用不再自己保存一份。
          onOpenTerms: () => openUserTerms(context),
          onOpenPrivacy: () => openPrivacyPolicy(context),
          // 换空间时由新页面读取会话。登录同一账号时页面保留，直接更新。
          ensureConsent: _ensureConsent,
          onSignedIn: (snapshot, {required register}) async {
            if (!mounted) return;
            final scope = AppScope.of(context);
            if (scope.managesSpaces &&
                scope.spaceId != snapshot.session?.spaceId) {
              return;
            }
            FocusManager.instance.primaryFocus?.unfocus();
            _addingAccount = false;
            _registerMode = false;
            _showAccount(snapshot);
            await _controller.loginSucceeded(
              hasOtherAccounts: _otherAccounts.isNotEmpty,
            );
          },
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
      children: [
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: AppearanceEditor(
              mode: _appearanceMode ?? scope.themeMode.value,
              onModeChanged: _selectAppearanceMode,
              accent: _appearanceAccent ?? scope.themeAccent.value,
              onAccentChanged: _selectAppearanceAccent,
              showLabel: false,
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
/// 键盘弹出与收起的过程中 insets 每一帧都在变，内容区按当帧高度让位，与系统键盘
/// 同一帧、同一进度；这里不再重建页面、表单与胶囊，每帧只剩一次视口布局与绘制，
/// 因此是跟手而不是一顿一顿的重建。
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
  double _navigationHeight = 0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    return MediaQuery(
      // 保留 viewPadding，底栏离屏幕下沿的距离不随键盘起落改变。
      data: media.copyWith(viewInsets: media.viewInsets.copyWith(bottom: 0)),
      child: Column(
        children: [
          Expanded(child: widget.content),
          // 底栏按实际字号和安全区自然排版。键盘更高时只增加两者的高度差，
          // 滚动区始终在可见的边界处结束。
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: keyboard),
            child: Align(
              alignment: Alignment.bottomCenter,
              heightFactor: 1,
              child: Visibility(
                visible: keyboard == 0 || keyboard < _navigationHeight,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                child: ZhixinToastClearance(
                  onHeightChanged: (height) =>
                      setState(() => _navigationHeight = height),
                  child: widget.navigation,
                ),
              ),
            ),
          ),
        ],
      ),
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
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? prefix;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final fColors = forui.FTheme.of(context).colors;
    final foreground = theme.colors.onSurface;
    final disabledForeground = fColors.disable(foreground);
    final pressedBg = theme.colors.pressed;
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: theme.radius.pill,
    );

    // 与顶栏圆形玻璃按钮同一种反馈：整枚玻璃鼓起，按钮自己不再收缩。
    return PressFeedback.glass(
      enabled: onPressed != null,
      child: ZhixinLiquidGlass(
        subtleShadow: true,
        interactive: onPressed != null,
        child: forui.FButton(
          variant: forui.FButtonVariant.ghost,
          mainAxisSize: MainAxisSize.min,
          prefix: prefix,
          onPress: onPressed,
          style: forui.FButtonStyleDelta.delta(
            tappableStyle: const forui.FTappableStyleDelta.delta(
              motion: forui.FTappableMotion.none,
            ),
            decoration: .delta([
              .base(
                forui.DecorationDelta.value(ShapeDecoration(shape: pillShape)),
              ),
              .exact({.hovered, .pressed}, .shapeDelta(color: pressedBg)),
            ]),
            contentStyle: .delta(
              padding: .value(
                EdgeInsets.fromLTRB(prefix != null ? 14 : 20, 12, 20, 12),
              ),
              textStyle: .delta([
                .all(.delta(color: foreground)),
                .exact({.disabled}, .delta(color: disabledForeground)),
              ]),
              iconStyle: .delta([
                .all(.delta(color: foreground, size: 18)),
                .exact({
                  .disabled,
                }, .delta(color: disabledForeground, size: 18)),
              ]),
            ),
          ),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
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
    final pillRadius = kPillRadius;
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
