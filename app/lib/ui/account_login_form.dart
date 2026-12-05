import 'package:flutter/services.dart'
    show
        AutofillHints,
        FilteringTextInputFormatter,
        LengthLimitingTextInputFormatter,
        TextInput;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../application/account_login_flow.dart';
import '../application/account_service.dart';
import 'failure_feedback.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_segmented.dart';

/// 登录与注册表单：账号页与首次启动引导共用这一份。
///
/// 表单顶部用一条分段切换登录与注册，下面只有一个主按钮，按钮文字跟着当前形态
/// 走，用户不必在两个并排的按钮之间猜哪一个是自己要的。登录有两种方式：密码与
/// 邮箱验证码，验证码登录不输入密码，先点“发送验证码”再把邮件里的六位数字填进来，
/// 两种方式的登录收尾相同。注册分两步：先点“发送验证码”把六位验证码发到邮箱，再
/// 填两次密码与验证码提交；两次密码不一致或没有验证码时不提交，验证码不对时服务端
/// 不建账号。表单只做输入、校验与提交，成功之后由调用方决定后面的界面；登录之后的
/// 同步调度由换空间之后新建的应用根在装配时安排，表单不再自己调度一次。
class AccountLoginForm extends StatefulWidget {
  const AccountLoginForm({
    super.key,
    required this.identifier,
    this.onSignedIn,
    this.onForgotPassword,
    this.ensureConsent,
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

  @override
  State<AccountLoginForm> createState() => _AccountLoginFormState();
}

enum _Mode { login, register }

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
  String? _error;
  String? _notice;

  /// 这一步发码时用的地址（去首尾空白之后的值）；为空表示当前没有发出过验证码。
  ///
  /// 发码成功时记在这里，输入框里的地址一旦与它不同，已经发到旧地址的那一枚就不再
  /// 算数：提示与验证码输入框一起清掉，避免用户对着新地址填旧地址的验证码。
  String _codeIdentifier = '';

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
    if (_codeSent && widget.identifier.text.trim() != _codeIdentifier) {
      _clearSentCode();
    }
  }

  @override
  void dispose() {
    widget.identifier.removeListener(_onIdentifierChanged);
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
  /// 用户重新点一次“发送验证码”即可。
  void _onIdentifierChanged() {
    if (!_codeSent || widget.identifier.text.trim() == _codeIdentifier) return;
    setState(_clearSentCode);
  }

  /// 清掉发码之后的状态；调用方负责 setState。
  void _clearSentCode() {
    _codeSent = false;
    _notice = null;
    _codeIdentifier = '';
    _code.clear();
  }

  /// 切换登录与注册：邮箱留着，确认密码、验证码与上一次的说明清掉，因为它们只
  /// 属于切换之前的那一种操作；验证码登录也回到密码登录。
  void _switchMode(_Mode mode) {
    if (_busy || _codeBusy || mode == _mode) return;
    setState(() {
      _mode = mode;
      _error = null;
      _codeLogin = false;
      _confirmation.clear();
      _clearSentCode();
    });
  }

  /// 在密码登录与验证码登录之间切换：邮箱与密码留着，验证码与上一次的说明清掉，
  /// 已经发出的那一枚不再算数。
  void _toggleCodeLogin() {
    if (_busy || _codeBusy) return;
    setState(() {
      _codeLogin = !_codeLogin;
      _error = null;
      _clearSentCode();
    });
    if (!_codeLogin) _passwordFocus.requestFocus();
  }

  /// 验证码登录或注册第一步：先向邮箱发六位验证码，成功之后才出现验证码输入框。
  Future<void> _sendCode() async {
    if (_busy || _codeBusy) return;
    final register = _register;
    final identifier = widget.identifier.text.trim();
    final problem = register
        ? AccountLoginFlow.registerCodeProblem(identifier: identifier)
        : AccountLoginFlow.loginCodeProblem(identifier: identifier);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    final scope = AppScope.of(context);
    setState(() {
      _codeBusy = true;
      _error = null;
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
      if (!mounted) return;
      switch (result) {
        case AccountCodeSent(:final message):
          setState(() {
            _codeIdentifier = identifier;
            _codeSent = true;
            _notice = message;
          });
          // 发码途中邮箱被调用方改掉时，这枚验证码已经不属于当前地址，按没有
          // 发过处理；输入框在发码期间是禁用的，正常操作不会走到这里。
          if (widget.identifier.text.trim() != identifier) {
            setState(_clearSentCode);
          } else {
            _codeFocus.requestFocus();
          }
        case AccountCodeRejected(:final message):
          setState(() => _error = message);
        case AccountCodeFailed(:final error, :final stack):
          setState(() => _error = _describe(error, stack, register: register));
      }
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() => _error = _describe(error, stack, register: register));
    } finally {
      if (mounted) {
        setState(() => _codeBusy = false);
      }
    }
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
        setState(() => _error = problem);
        return;
      }
      setState(() {
        _busy = true;
        _error = null;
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
            setState(() => _error = _describe(error, stack, register: false));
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
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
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
          setState(() => _error = _describe(error, stack, register: register));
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

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final register = _register;
    final codeLogin = !register && _codeLogin;
    final needCode = register || codeLogin;
    final codeStep = needCode && _codeSent;
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final busy = _busy || _codeBusy;
    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ZhixinSegmented<_Mode>(
            selected: _mode,
            onChanged: _switchMode,
            segments: const [
              ZhixinSegment(
                value: _Mode.login,
                label: '登录',
                semanticsLabel: '登录已有账号',
              ),
              ZhixinSegment(
                value: _Mode.register,
                label: '注册',
                semanticsLabel: '注册新账号',
              ),
            ],
          ),
          SizedBox(height: theme.space.lg),
          forui.FTextField.email(
            control: .managed(controller: widget.identifier),
            label: const Text('邮箱'),
            hint: register ? '内测期间只接受学校邮箱' : 'name@example.com',
            prefixBuilder: (context, style, variants) =>
                forui.FTextField.prefixIconBuilder(
                  context,
                  style,
                  variants,
                  const Icon(FLucideIcons.mail),
                ),
            enabled: !busy,
            onSubmit: (_) {
              if (codeLogin) {
                if (_codeSent) {
                  _codeFocus.requestFocus();
                } else {
                  _sendCode();
                }
              } else {
                _passwordFocus.requestFocus();
              }
            },
          ),
          ExpandReveal(
            visible: !codeLogin,
            child: Padding(
              padding: EdgeInsets.only(top: theme.space.md),
              child: forui.FTextField.password(
                control: .managed(controller: _password),
                focusNode: _passwordFocus,
                label: const Text('密码'),
                hint: register ? '至少 8 位' : null,
                autofillHints: [
                  register ? AutofillHints.newPassword : AutofillHints.password,
                ],
                textInputAction: register ? .next : .done,
                prefixBuilder: (context, style, obscure, variants) =>
                    forui.FTextField.prefixIconBuilder(
                      context,
                      style,
                      variants,
                      const Icon(FLucideIcons.lock),
                    ),
                enabled: !busy,
                onSubmit: (_) =>
                    register ? _confirmationFocus.requestFocus() : _submit(),
              ),
            ),
          ),
          ExpandReveal(
            visible: register,
            child: Padding(
              padding: EdgeInsets.only(top: theme.space.md),
              child: forui.FTextField.password(
                control: .managed(controller: _confirmation),
                focusNode: _confirmationFocus,
                label: const Text('确认密码'),
                hint: '再输入一次',
                autofillHints: const [AutofillHints.newPassword],
                textInputAction: .done,
                prefixBuilder: (context, style, obscure, variants) =>
                    forui.FTextField.prefixIconBuilder(
                      context,
                      style,
                      variants,
                      const Icon(FLucideIcons.lockKeyhole),
                    ),
                enabled: !busy,
                onSubmit: (_) =>
                    _codeSent ? _codeFocus.requestFocus() : _sendCode(),
              ),
            ),
          ),
          ExpandReveal(
            visible: codeStep,
            child: Padding(
              padding: EdgeInsets.only(top: theme.space.md),
              child: forui.FTextField(
                control: .managed(controller: _code),
                focusNode: _codeFocus,
                keyboardType: TextInputType.number,
                // 与找回密码那一份验证码输入框一致：系统可以从邮件里带出六位数字，
                // 输入只收数字且最多六位，不必等服务端拒绝。
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(6),
                ],
                label: const Text('邮件里的六位验证码'),
                hint: '六位数字',
                prefixBuilder: (context, style, variants) =>
                    forui.FTextField.prefixIconBuilder(
                      context,
                      style,
                      variants,
                      const Icon(FLucideIcons.mailCheck),
                    ),
                enabled: !busy,
                onSubmit: (_) => _submit(),
              ),
            ),
          ),
          if (needCode && _notice != null) ...[
            SizedBox(height: theme.space.sm),
            Text(_notice!, style: muted),
          ],
          if (_error case final error?) ...[
            SizedBox(height: theme.space.md),
            InlineNotice(message: error),
          ],
          SizedBox(height: theme.space.lg),
          // 验证码登录还没发码时主按钮就是“发送验证码”：这一步只有一次请求，
          // 不必让用户先按一个禁用状态的“登录”。
          if (codeLogin && !_codeSent)
            forui.FButton(
              onPress: busy ? null : _sendCode,
              prefix: _codeBusy
                  ? const forui.FCircularProgress(
                      size: forui.FCircularProgressSizeVariant.sm,
                    )
                  : null,
              child: const Text('发送验证码'),
            )
          else
            forui.FButton(
              onPress: busy ? null : _submit,
              prefix: _busy
                  ? const forui.FCircularProgress(
                      size: forui.FCircularProgressSizeVariant.sm,
                    )
                  : null,
              child: Text(register ? '注册' : '登录'),
            ),
          if (register || (codeLogin && _codeSent)) ...[
            SizedBox(height: theme.space.xs),
            Center(
              child: forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: busy ? null : _sendCode,
                prefix: _codeBusy
                    ? const forui.FCircularProgress(
                        size: forui.FCircularProgressSizeVariant.sm,
                      )
                    : null,
                child: Text(_codeSent ? '重新发送验证码' : '发送验证码'),
              ),
            ),
          ],
          if (!register && widget.onForgotPassword != null) ...[
            SizedBox(height: theme.space.xs),
            // 找回密码放在主按钮下面居中，只在登录形态出现：注册时用户还没有
            // 密码可忘。
            Center(
              child: forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: busy ? null : widget.onForgotPassword,
                child: const Text('忘记密码'),
              ),
            ),
          ],
          if (!register) ...[
            SizedBox(height: theme.space.xs),
            // 密码登录与验证码登录是并列的两种方式：切换不清空邮箱，只清掉另一种
            // 方式已经发出的验证码与上一次的说明。
            Center(
              child: forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: busy ? null : _toggleCodeLogin,
                child: Text(codeLogin ? '改用密码登录' : '用邮箱验证码登录'),
              ),
            ),
          ],
          if (needCode) ...[
            SizedBox(height: theme.space.sm),
            Text(
              register
                  ? '注册要先确认邮箱：点“发送验证码”，把邮件里的六位数字填到验证码一栏；'
                        '没收到先看垃圾邮件，同一条登录方式一分钟内只能发一封。'
                  : '验证码登录不用密码：点“发送验证码”，把邮件里的六位数字填到验证码一栏；'
                        '没收到先看垃圾邮件，同一条登录方式一分钟内只能发一封。',
              textAlign: TextAlign.center,
              style: muted,
            ),
          ],
        ],
      ),
    );
  }
}
