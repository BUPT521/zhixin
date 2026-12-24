import 'dart:async';

import 'package:flutter/services.dart' show AutofillHints, TextInput;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/account_login_flow.dart';
import '../../application/account_service.dart';
import '../../domain/models/server_models.dart';
import '../../domain/rules/time_format.dart' show waitText;
import '../shared/failure_feedback.dart';
import 'legal_links.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';

/// 登录与注册表单：账号页与首次启动引导共用这一份。
///
/// 表单的主按钮只有一颗，登录形态写作“登录”，注册形态写作“注册”；注册不是与
/// 登录并列的一个页签，而是底部“还没有账号？注册”的文字链，点开在同一张卡里换成
/// 注册表单并给“已经有账号？返回登录”。登录有两种方式：密码与邮箱验证码，验证码
/// 登录时验证码输入框旁边给出“获取验证码”，不输入密码。注册分两步：先点“获取
/// 验证码”把六位验证码发到邮箱，再填密码、确认密码与验证码提交；验证码不对或
/// 过期时服务端不建账号。
///
/// 校验问题写在出问题的字段下方，网络与服务端的问题写在主按钮上方；这两种说明
/// 不混在一起。发过验证码之后“获取验证码”按服务端的冷却时间禁用并显示还要等
/// 多久。表单底部用一行小字说明“登录即表示同意”并给出两份文件的入口，两份文件
/// 由调用方接到服务端的公开页面上，表单不自己打开网页。
class AccountLoginForm extends StatefulWidget {
  const AccountLoginForm({
    super.key,
    required this.identifier,
    this.onSignedIn,
    this.onForgotPassword,
    this.ensureConsent,
    this.onOpenTerms,
    this.onOpenPrivacy,
    this.onModeChanged,
  });

  /// 邮箱输入框的控制器；账号页的“忘记密码”也要用同一个邮箱，所以由页面
  /// 持有，切到重设表单时输入的内容不丢。
  final TextEditingController identifier;

  /// 登录或注册成功之后调用；引导据此进入外观这一步，账号页据此刷新账号状态。
  ///
  /// 登录会触发换空间时，整棵界面子树在调用登录的过程中重建，表单所在的页面
  /// 已经卸载，这时不再调用。
  final Future<void> Function(
    AccountSnapshot snapshot, {
    required bool register,
  })?
  onSignedIn;

  /// 提供时在登录形态下显示“忘记密码”；引导里跳账号页，账号页里切到重设表单。
  final VoidCallback? onForgotPassword;

  /// 提交之前先取得用户须知的同意，返回假表示这次不提交。
  ///
  /// 引导里第一次登录时用它弹同意对话框；账号页的登录卡在纯本机模式下已经
  /// 换成同意入口，不传这一项。发送注册验证码同样要先取得同意，因为那也是
  /// 一次会把邮箱交给服务端的请求。
  final Future<bool> Function()? ensureConsent;

  /// 打开《用户须知》与《隐私政策》；两个都提供时表单底部才显示同意说明。
  final VoidCallback? onOpenTerms;
  final VoidCallback? onOpenPrivacy;

  /// 登录与注册形态切换时回调，参数为真表示当前是注册形态。
  final ValueChanged<bool>? onModeChanged;

  @override
  State<AccountLoginForm> createState() => _AccountLoginFormState();
}

enum _Mode { login, register }

/// 服务端默认的验证码冷却时间；成功响应不带 `Retry-After` 时按它开始倒计时。
const int _defaultCooldownSeconds = 60;

class _AccountLoginFormState extends State<AccountLoginForm> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  final _code = TextEditingController();
  final _passwordFocus = FocusNode();
  final _confirmationFocus = FocusNode();
  final _codeFocus = FocusNode();
  _Mode _mode = _Mode.login;

  /// 登录形态下改用验证码登录：不输入密码，先发一枚六位验证码再登录。
  bool _codeLogin = false;
  bool _busy = false;
  bool _codeBusy = false;
  bool _codeSent = false;

  /// 网络与服务端的问题，写在主按钮上方；字段的校验问题写在各自字段下方。
  String? _error;

  /// 字段级校验问题：出在哪一栏就写在哪一栏，提交之前不把整张表单的错误堆到一处。
  String? _identifierError;
  String? _passwordError;
  String? _confirmationError;
  String? _codeError;

  /// 发码请求受理后显示的查收提示，切换邮箱或用途时清除。
  String? _notice;

  /// 这一步发码时用的地址（去首尾空白之后的值）；为空表示当前没有发出过验证码。
  ///
  /// 发码成功时记在这里，输入框里的地址一旦与它不同，已经发到旧地址的那一枚就不再
  /// 算数：提示与验证码输入框一起清掉，避免用户对着新地址填旧地址的验证码。
  String _codeIdentifier = '';

  // 同一邮箱的登录码与注册码分别冷却。每秒只通知输入框末尾的按钮。
  final _cooldowns = <(String, bool), int>{};
  final _cooldownLeft = ValueNotifier<int>(0);
  Timer? _cooldownTimer;
  (String, bool) get _codeKey =>
      (widget.identifier.text.trim().toLowerCase(), _register);

  void _syncCooldown() => _cooldownLeft.value = _cooldowns[_codeKey] ?? 0;

  bool get _register => _mode == _Mode.register;

  @override
  void initState() {
    super.initState();
    widget.identifier.addListener(_onIdentifierChanged);
  }

  @override
  void didUpdateWidget(AccountLoginForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identifier == widget.identifier) return;
    // 调用方换了一个控制器实例：监听跟着换到新控制器上。新控制器里的地址如果
    // 已经与发过码的地址不同，已经发出的那一枚同样不再适用。
    oldWidget.identifier.removeListener(_onIdentifierChanged);
    widget.identifier.addListener(_onIdentifierChanged);
    _syncCooldown();
    if (_codeSent && widget.identifier.text.trim() != _codeIdentifier) {
      _clearSentCode();
    }
  }

  @override
  void dispose() {
    widget.identifier.removeListener(_onIdentifierChanged);
    _cooldownTimer?.cancel();
    _cooldownLeft.dispose();
    _password.dispose();
    _confirmation.dispose();
    _code.dispose();
    _passwordFocus.dispose();
    _confirmationFocus.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  /// 输入框里的地址与发码时记下的地址不同：清掉提示、验证码与“已发送”状态。
  ///
  /// 只在已经发过码时动作，正常的输入与提交不受影响；地址被改回原值时也不再恢复，
  /// 用户重新点一次“获取验证码”即可。
  void _onIdentifierChanged() {
    _syncCooldown();
    final clearIdentifier = _identifierError != null;
    final clearError = _error != null;
    if (clearIdentifier || clearError) {
      setState(() {
        if (clearIdentifier) _identifierError = null;
        if (clearError) _error = null;
      });
    }
    if (!_codeSent || widget.identifier.text.trim() == _codeIdentifier) return;
    setState(_clearSentCode);
  }

  /// 清掉发码之后的状态；调用方负责 setState。
  void _clearSentCode() {
    _syncCooldown();
    _codeSent = false;
    _codeError = null;
    _notice = null;
    _codeIdentifier = '';
    _code.clear();
  }

  /// 清掉上一次提交留下的字段问题。
  void _clearFieldErrors() {
    _identifierError = null;
    _passwordError = null;
    _confirmationError = null;
    _codeError = null;
  }

  /// 把一条校验问题写回对应的字段下方。
  void _applyProblem(AccountLoginProblem problem) {
    switch (problem.field) {
      case AccountLoginField.identifier:
        _identifierError = problem.message;
      case AccountLoginField.password:
        _passwordError = problem.message;
      case AccountLoginField.confirmation:
        _confirmationError = problem.message;
      case AccountLoginField.code:
        _codeError = problem.message;
    }
  }

  /// 从服务端的冷却时间或默认值开始倒计时；到点之后重发按钮恢复可点。
  void _startCooldown(int seconds) {
    _cooldowns[_codeKey] = seconds;
    _syncCooldown();
    if (_cooldownTimer != null) return;
    var lastTick = 0;
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final elapsed = timer.tick - lastTick;
      lastTick = timer.tick;
      _cooldowns.updateAll((key, left) => left - elapsed);
      _cooldowns.removeWhere((key, left) => left <= 0);
      _syncCooldown();
      if (_cooldowns.isEmpty) {
        timer.cancel();
        _cooldownTimer = null;
      }
    });
  }

  /// 切换登录与注册：邮箱留着，确认密码、验证码、字段问题与上一次的说明清掉，
  /// 因为它们只属于切换之前的那一种操作；验证码登录也回到密码登录。
  void _switchMode(_Mode mode) {
    if (_busy || _codeBusy || mode == _mode) return;
    setState(() {
      _mode = mode;
      _error = null;
      _clearFieldErrors();
      _codeLogin = false;
      _confirmation.clear();
      _clearSentCode();
    });
    widget.onModeChanged?.call(_register);
  }

  /// 在密码登录与验证码登录之间切换：邮箱与密码留着，验证码与上一次的说明清掉，
  /// 已经发出的那一枚不再算数。
  void _toggleCodeLogin() {
    if (_busy || _codeBusy) return;
    setState(() {
      _codeLogin = !_codeLogin;
      _error = null;
      _clearFieldErrors();
      _clearSentCode();
    });
    if (!_codeLogin) _passwordFocus.requestFocus();
  }

  /// 登录和注册分别申请验证码，受理后聚焦到已有的验证码栏。
  Future<void> _sendCode() async {
    if (_busy || _codeBusy || _cooldownLeft.value > 0) return;
    final register = _register;
    final identifier = widget.identifier.text.trim();
    final problem = register
        ? AccountLoginFlow.registerCodeProblem(identifier: identifier)
        : AccountLoginFlow.loginCodeProblem(identifier: identifier);
    if (problem != null) {
      setState(() {
        _clearFieldErrors();
        _identifierError = problem;
      });
      return;
    }
    final scope = AppScope.of(context);
    setState(() {
      _codeBusy = true;
      _error = null;
      _identifierError = null;
      _codeError = null;
      _notice = null;
    });
    try {
      // 引导里第一次把邮箱交给服务端之前同样要先取得用户须知的同意；不同意时
      // 这次不发码，字段里填的内容留着。
      if (widget.ensureConsent case final ensureConsent?) {
        final agreed = await ensureConsent();
        if (!mounted || !agreed) return;
      }
      await scope.ready;
      final flow = AccountLoginFlow(account: scope.accountServices.account);
      final result = register
          ? await flow.sendRegisterCode(identifier: identifier)
          : await flow.sendLoginCode(identifier: identifier);
      if (!mounted || widget.identifier.text.trim() != identifier) return;
      switch (result) {
        case AccountCodeSent(:final message):
          setState(() {
            _codeIdentifier = identifier;
            _codeSent = true;
            _notice = message;
          });
          _startCooldown(_defaultCooldownSeconds);
          _codeFocus.requestFocus();
        case AccountCodeRejected(:final message):
          setState(() => _error = message);
        case AccountCodeFailed(:final error, :final stack):
          setState(() => _error = _describe(error, stack, register: register));
          _cooldownFrom(error);
      }
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() => _error = _describe(error, stack, register: register));
      _cooldownFrom(error);
    } finally {
      if (mounted) {
        setState(() => _codeBusy = false);
      }
    }
  }

  /// 服务端限流时按 `Retry-After` 的秒数继续禁用重发，用户不用自己数还要等多久。
  void _cooldownFrom(Object error) {
    if (error is! ServerProblem) return;
    final seconds = error.retryAfterSeconds;
    if (seconds == null || seconds <= 0) return;
    _startCooldown(seconds);
  }

  /// 服务端的问题落在某一栏时直接写回字段：验证码不对写验证码，邮箱已被注册写
  /// 邮箱。这类问题改一下输入就能解决，不写诊断，也不占表单顶部那一条说明。
  bool _applyFieldFailure(Object error, {required bool register}) {
    if (error is! ServerProblem) return false;
    switch (error.code) {
      case 'invalid_code':
        setState(() => _codeError = error.userMessage);
        return true;
      case 'identifier_taken' when register:
        setState(() => _identifierError = error.userMessage);
        return true;
      case 'email_domain_not_allowed' when register:
        setState(() => _identifierError = error.userMessage);
        return true;
    }
    return false;
  }

  Future<void> _submit() async {
    if (_busy || _codeBusy) return;
    final register = _register;
    // 验证码登录：不读密码，先校验邮箱与验证码，再交给应用层换会话。
    if (!register && _codeLogin) {
      final identifier = widget.identifier.text.trim();
      final code = _code.text.trim();
      final problem = AccountLoginFlow.loginCodeInputProblem(
        identifier: identifier,
        code: code,
      );
      if (problem != null) {
        setState(() {
          _clearFieldErrors();
          _applyProblem(problem);
          _error = null;
        });
        return;
      }
      setState(() {
        _busy = true;
        _error = null;
        _clearFieldErrors();
      });
      final scope = AppScope.of(context);
      try {
        if (widget.ensureConsent case final ensureConsent?) {
          final agreed = await ensureConsent();
          if (!mounted || !agreed) return;
        }
        await scope.ready;
        final result = await AccountLoginFlow(
          account: scope.accountServices.account,
        ).submitWithCode(identifier: identifier, code: code);
        if (!mounted) return;
        switch (result) {
          case AccountSignedIn(:final snapshot):
            TextInput.finishAutofillContext();
            _code.clear();
            await widget.onSignedIn?.call(snapshot, register: false);
          case AccountInputRejected(:final message):
            setState(() => _error = message);
          case AccountLoginFailed(:final error, :final stack):
            if (!_applyFieldFailure(error, register: false)) {
              setState(() => _error = _describe(error, stack, register: false));
            }
        }
      } on FormatException catch (error) {
        if (!mounted) return;
        setState(() => _error = error.message);
      } catch (error, stack) {
        if (!mounted) return;
        setState(() => _error = _describe(error, stack, register: false));
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    final identifier = widget.identifier.text.trim();
    final password = _password.text;
    final confirmation = register ? _confirmation.text : null;
    final code = register ? _code.text.trim() : null;
    // 输入不合规时不进入进行中状态；提示文字由应用层给，表单不再自己拼。
    final problem = AccountLoginFlow.inputProblem(
      identifier: identifier,
      password: password,
      confirmation: confirmation,
      code: code,
    );
    if (problem != null) {
      setState(() {
        _clearFieldErrors();
        _applyProblem(problem);
        _error = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _clearFieldErrors();
    });
    final scope = AppScope.of(context);
    try {
      // 引导里第一次登录先取得用户须知的同意；不同意时这次不提交，字段里填的
      // 内容留着。
      if (widget.ensureConsent case final ensureConsent?) {
        final agreed = await ensureConsent();
        if (!mounted || !agreed) return;
      }
      await scope.ready;
      final result =
          await AccountLoginFlow(account: scope.accountServices.account).submit(
            identifier: identifier,
            password: password,
            register: register,
            confirmation: confirmation,
            code: code,
          );
      if (!mounted) return;
      switch (result) {
        case AccountSignedIn(:final snapshot):
          // 登录会换空间：换完之后整棵界面子树连同这一页一起重建，收尾交给
          // 应用根部与调用方原来所在的页面，这里不再读已经卸载的界面。同步调度
          // 由换空间之后新建的应用根在装配时安排（`AppScope` 启动时按网络开关
          // 调度一次）。系统的密码管理器在这里收到“提交完成”，可以提示保存。
          TextInput.finishAutofillContext();
          _password.clear();
          _confirmation.clear();
          _code.clear();
          await widget.onSignedIn?.call(snapshot, register: register);
        case AccountInputRejected(:final message):
          setState(() => _error = message);
        case AccountLoginFailed(:final error, :final stack):
          if (!_applyFieldFailure(error, register: register)) {
            setState(
              () => _error = _describe(error, stack, register: register),
            );
          }
      }
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() => _error = _describe(error, stack, register: register));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _describe(Object error, StackTrace stack, {required bool register}) =>
      describeFailure(
        context,
        error,
        stack,
        action: register ? '注册' : '登录',
        kind: 'account_login',
        kept: '本机记录没有改动',
        next: _codeLogin ? '可以检查邮箱与网络后重新发码' : '可以检查邮箱、密码与网络后重试',
      );

  Widget _codeAction() => ValueListenableBuilder<int>(
    valueListenable: _cooldownLeft,
    builder: (context, seconds, _) {
      final verb = _codeSent ? '重新发送' : '获取验证码';
      // 个位秒数补一个数字宽度的空格，跨过 10 秒时输入区域不会变宽。
      final wait = seconds < 10
          ? '\u2007${waitText(seconds)}'
          : waitText(seconds);
      return Padding(
        padding: EdgeInsets.only(right: context.zhixin.space.xs),
        child: forui.FButton(
          variant: forui.FButtonVariant.ghost,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          onPress: _busy || _codeBusy || seconds > 0 ? null : _sendCode,
          child: _codeBusy
              ? const forui.FCircularProgress(size: .sm)
              : Text(
                  seconds > 0 ? '$wait后重发' : verb,
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
        ),
      );
    },
  );

  Widget _resize(Widget child) {
    final motion = context.zhixin.motion;
    return AnimatedSize(
      duration: context.motionOf(motion.standard),
      curve: motion.move,
      alignment: Alignment.topCenter,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final register = _register;
    final codeLogin = !register && _codeLogin;
    final needCode = register || codeLogin;
    final busy = _busy || _codeBusy;
    // 表单直接排在页面底色上，不套一层卡片：输入框取与搜索框同一块面，形状与
    // 高度也由主题统一给出，页面上因此只有一种输入外观。
    final fieldStyle = pageFieldStyle(context);
    // 主按钮始终是这一步的主操作（登录或注册），“获取验证码”是验证码输入框
    // 右端的次要动作；按钮文字不随发码状态变化，用户不用猜这一次按下去会做什么。
    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _resize(
            forui.FTextField.email(
              control: .managed(controller: widget.identifier),
              style: fieldStyle,
              label: const Text('邮箱'),
              hint: register ? '内测期间只接受学校邮箱' : 'name@example.com',
              error: _identifierError == null ? null : Text(_identifierError!),
              prefixBuilder: (context, style, variants) =>
                  forui.FTextField.prefixIconBuilder(
                    context,
                    style,
                    variants,
                    const Icon(FLucideIcons.mail),
                  ),
              enabled: !busy,
              onSubmit: (_) {
                if (needCode) {
                  _codeFocus.requestFocus();
                } else {
                  _passwordFocus.requestFocus();
                }
              },
            ),
          ),
          // 验证码一栏跟着登录方式出现，按高度展开：上面的邮箱不动，主按钮与
          // 下面的次要动作一起被推下去，不再一帧跳到位。发码动作收在输入框
          // 右端，说明写在框下，这一栏因此只有两行。
          ExpandReveal(
            visible: needCode,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: theme.space.gap),
                  child: _resize(
                    ZhixinCodeField(
                      controller: _code,
                      style: fieldStyle,
                      focusNode: _codeFocus,
                      label: '邮件里的六位验证码',
                      hint: '六位数字',
                      description: _notice ?? '验证码十分钟内有效，未收到时请检查垃圾邮件。',
                      errorText: _codeError,
                      enabled: !busy,
                      suffix: _codeAction(),
                      onChanged: (_) {
                        if (_codeError != null || _error != null) {
                          setState(() {
                            _codeError = null;
                            _error = null;
                          });
                        }
                      },
                      onSubmitted: (_) =>
                          register ? _passwordFocus.requestFocus() : _submit(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 密码栏在验证码登录时收起，切回来再展开。
          ExpandReveal(
            visible: !codeLogin,
            child: Padding(
              padding: EdgeInsets.only(top: theme.space.gap),
              child: _resize(
                ZhixinPasswordField(
                  controller: _password,
                  style: fieldStyle,
                  focusNode: _passwordFocus,
                  label: '密码',
                  hint: register ? '至少 8 位' : null,
                  error: _passwordError,
                  autofillHints: [
                    register
                        ? AutofillHints.newPassword
                        : AutofillHints.password,
                  ],
                  textInputAction: register ? .next : .done,
                  enabled: !busy,
                  onChanged: (_) {
                    if (_passwordError != null || _error != null) {
                      setState(() {
                        _passwordError = null;
                        _error = null;
                      });
                    }
                  },
                  onSubmitted: (_) =>
                      register ? _confirmationFocus.requestFocus() : _submit(),
                ),
              ),
            ),
          ),
          // 注册形态多一栏确认密码，展开时主按钮被推下去，不整块跳出。
          ExpandReveal(
            visible: register,
            child: Padding(
              padding: EdgeInsets.only(top: theme.space.gap),
              child: _resize(
                ZhixinPasswordField(
                  controller: _confirmation,
                  style: fieldStyle,
                  focusNode: _confirmationFocus,
                  label: '确认密码',
                  hint: '再输入一次',
                  error: _confirmationError,
                  autofillHints: const [AutofillHints.newPassword],
                  textInputAction: .done,
                  prefixIcon: FLucideIcons.lockKeyhole,
                  enabled: !busy,
                  onChanged: (_) {
                    if (_confirmationError != null || _error != null) {
                      setState(() {
                        _confirmationError = null;
                        _error = null;
                      });
                    }
                  },
                  onSubmitted: (_) => _submit(),
                ),
              ),
            ),
          ),
          _resize(
            _error == null
                ? const SizedBox(width: double.infinity)
                : Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: EdgeInsets.only(top: theme.space.sm),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            FLucideIcons.circleAlert,
                            size: 16,
                            color: theme.colors.error,
                          ),
                          SizedBox(width: theme.space.xs),
                          Expanded(
                            child: Text(
                              _error!,
                              style: theme.text.bodySmall.copyWith(
                                color: theme.colors.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
          SizedBox(height: theme.space.lg),
          forui.FButton(
            onPress: busy ? null : _submit,
            prefix: _busy
                ? const forui.FCircularProgress(
                    size: forui.FCircularProgressSizeVariant.sm,
                  )
                : null,
            child: AnimatedLabel(register ? '注册' : '登录'),
          ),
          // 次要动作在同一行居中，中间留一档 [ZhixinSpace.lg]：忘记密码与换一种
          // 登录方式都是同一层级的替代路径，拉开之后不再读成一句话；一行放不下
          // 时换行，窄屏与放大文字下不挤出边界。
          if (!register) ...[
            SizedBox(height: theme.space.sm),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: theme.space.lg,
              runSpacing: theme.space.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.onForgotPassword != null)
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    mainAxisSize: MainAxisSize.min,
                    onPress: busy ? null : widget.onForgotPassword,
                    child: const Text('忘记密码'),
                  ),
                forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  mainAxisSize: MainAxisSize.min,
                  onPress: busy ? null : _toggleCodeLogin,
                  child: AnimatedLabel(codeLogin ? '改用密码登录' : '用邮箱验证码登录'),
                ),
              ],
            ),
          ],
          SizedBox(height: theme.space.md),
          // 注册与登录互为另一种选择，但不是一个平级的页签：只在底部留一条文字链，
          // 老用户不会每次都在两个同等权重的选项之间选一次。两份文件的入口与它
          // 同属页脚，紧挨着排在下面，中间不再空出一段。
          _InlineLink(
            label: register ? '已经有账号？返回登录' : '还没有账号？注册',
            onPressed: busy
                ? null
                : () => _switchMode(register ? _Mode.login : _Mode.register),
          ),
          if (widget.onOpenTerms != null && widget.onOpenPrivacy != null) ...[
            SizedBox(height: theme.space.sm),
            LegalInlineLinks(
              prefix: '${register ? '注册' : '登录'}即表示同意',
              onOpenTerms: widget.onOpenTerms!,
              onOpenPrivacy: widget.onOpenPrivacy!,
            ),
          ],
        ],
      ),
    );
  }
}

/// 表单底部的文字链：注册、返回登录这类“换一种操作”的入口用它，外观与正文
/// 一致，只靠主色与下划线表示可以点。
class _InlineLink extends StatelessWidget {
  const _InlineLink({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final enabled = onPressed != null;
    return Center(
      child: Semantics(
        button: true,
        enabled: enabled,
        child: GestureDetector(
          onTap: onPressed,
          child: PressFeedback.dim(
            enabled: enabled,
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: theme.space.xs),
              child: Text(
                label,
                style: theme.text.bodyMedium.copyWith(
                  color: enabled
                      ? theme.colors.primary
                      : theme.colors.onSurfaceVariant,
                  decoration: TextDecoration.underline,
                  decorationColor: enabled
                      ? theme.colors.primary
                      : theme.colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
