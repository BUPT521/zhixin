import 'package:flutter/services.dart' show TextInput;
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
/// 走，用户不必在两个并排的按钮之间猜哪一个是自己要的。注册多一个确认密码的
/// 输入框，两次输入不一致时不提交。表单只做输入、校验与提交，登录成功之后由
/// 调用方决定后面的界面；登录之后的同步调度由换空间之后新建的应用根在装配时
/// 安排，表单不再自己调度一次。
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
  /// 换成同意入口，不传这一项。
  final Future<bool> Function()? ensureConsent;

  @override
  State<AccountLoginForm> createState() => _AccountLoginFormState();
}

enum _Mode { login, register }

class _AccountLoginFormState extends State<AccountLoginForm> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  final _passwordFocus = FocusNode();
  final _confirmationFocus = FocusNode();
  _Mode _mode = _Mode.login;
  bool _busy = false;
  String? _error;

  bool get _register => _mode == _Mode.register;

  @override
  void dispose() {
    _password.dispose();
    _confirmation.dispose();
    _passwordFocus.dispose();
    _confirmationFocus.dispose();
    super.dispose();
  }

  /// 切换登录与注册：邮箱与密码留着，确认密码与上一次的说明清掉，因为它们只
  /// 属于切换之前的那一种操作。
  void _switchMode(_Mode mode) {
    if (_busy || mode == _mode) return;
    setState(() {
      _mode = mode;
      _error = null;
      _confirmation.clear();
    });
  }

  Future<void> _submit() async {
    if (_busy) return;
    final register = _register;
    final identifier = widget.identifier.text.trim();
    final password = _password.text;
    final confirmation = register ? _confirmation.text : null;
    // 输入不合规时不进入进行中状态；提示文字由应用层给，表单不再自己拼。
    final problem = AccountLoginFlow.inputProblem(
      identifier: identifier,
      password: password,
      confirmation: confirmation,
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
        next: '可以检查邮箱、密码与网络后重试',
      );

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final register = _register;
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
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
            enabled: !_busy,
            onSubmit: (_) => _passwordFocus.requestFocus(),
          ),
          SizedBox(height: theme.space.md),
          forui.FTextField.password(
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
            enabled: !_busy,
            onSubmit: (_) =>
                register ? _confirmationFocus.requestFocus() : _submit(),
          ),
          if (register) ...[
            SizedBox(height: theme.space.md),
            forui.FTextField.password(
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
              enabled: !_busy,
              onSubmit: (_) => _submit(),
            ),
          ],
          if (_error case final error?) ...[
            SizedBox(height: theme.space.md),
            InlineNotice(message: error),
          ],
          SizedBox(height: theme.space.lg),
          forui.FButton(
            onPress: _busy ? null : _submit,
            prefix: _busy
                ? const forui.FCircularProgress(
                    size: forui.FCircularProgressSizeVariant.sm,
                  )
                : null,
            child: Text(register ? '注册' : '登录'),
          ),
          if (!register && widget.onForgotPassword != null) ...[
            SizedBox(height: theme.space.xs),
            // 找回密码放在主按钮下面居中，只在登录形态出现：注册时用户还没有
            // 密码可忘。
            Center(
              child: forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: _busy ? null : widget.onForgotPassword,
                child: const Text('忘记密码'),
              ),
            ),
          ],
          if (register) ...[
            SizedBox(height: theme.space.sm),
            Text(
              '注册之后在账号页确认邮箱，忘记密码时才能收到重设验证码。',
              textAlign: TextAlign.center,
              style: muted,
            ),
          ],
        ],
      ),
    );
  }
}
