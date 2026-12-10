import '../domain/models/server_models.dart';
import 'account_service.dart';

/// 一次登录或注册的结果：成功、输入不合规，或意外失败。
///
/// 输入不合规与可预期的格式错误直接带一句给用户看的说明；其余异常保留原始
/// 错误与调用栈，由界面写进本机诊断记录之后再显示统一说明。
sealed class AccountLoginResult {
  const AccountLoginResult();
}

final class AccountSignedIn extends AccountLoginResult {
  const AccountSignedIn(this.snapshot);

  final AccountSnapshot snapshot;
}

final class AccountInputRejected extends AccountLoginResult {
  const AccountInputRejected(this.message);

  final String message;
}

final class AccountLoginFailed extends AccountLoginResult {
  const AccountLoginFailed(this.error, this.stack);

  final Object error;
  final StackTrace stack;
}

/// 注册第一步的结果：注册验证码已经发出、输入不合规，或意外失败。
sealed class AccountCodeResult {
  const AccountCodeResult();
}

final class AccountCodeSent extends AccountCodeResult {
  const AccountCodeSent(this.message);

  final String message;
}

final class AccountCodeRejected extends AccountCodeResult {
  const AccountCodeRejected(this.message);

  final String message;
}

final class AccountCodeFailed extends AccountCodeResult {
  const AccountCodeFailed(this.error, this.stack);

  final Object error;
  final StackTrace stack;
}

/// 表单里会出错的输入框。校验问题带着它回到对应的字段下方，不再全部堆到
/// 表单底部，用户不用自己读文案猜是哪一栏。
enum AccountLoginField { identifier, password, confirmation, code }

/// 一条输入校验问题：出在哪一栏、对用户说什么。
class AccountLoginProblem {
  const AccountLoginProblem(this.field, this.message);

  final AccountLoginField field;
  final String message;
}

/// 登录与注册的业务顺序：校验邮箱与密码，再交给账号服务。
///
/// 账号页与首次启动引导共用同一份表单，表单只保留输入、进行中状态与结果提示；
/// 校验顺序、格式错误的处理与成功之后返回哪份账号快照都在这里。注册分两步：
/// [sendRegisterCode] 先向邮箱发六位验证码，[submit] 再带着验证码注册；验证码不对
/// 或过期时服务端不建账号，也不返回令牌。
class AccountLoginFlow {
  const AccountLoginFlow({required this.account});

  final AccountService account;

  /// 输入不合规时返回出问题的字段与要显示的说明；为空表示可以提交。
  ///
  /// 注册时传入 [confirmation] 与 [code]：两次输入的密码不一致、没有填验证码时
  /// 不提交；登录不传这两项。
  static AccountLoginProblem? inputProblem({
    required String identifier,
    required String password,
    String? confirmation,
    String? code,
  }) {
    if (identifier.trim().isEmpty) {
      return const AccountLoginProblem(AccountLoginField.identifier, '先填写邮箱');
    }
    if (!identifier.contains('@')) {
      return const AccountLoginProblem(
        AccountLoginField.identifier,
        '邮箱格式不对，检查一下“@”前后的内容',
      );
    }
    if (password.isEmpty) {
      return const AccountLoginProblem(AccountLoginField.password, '先填写密码');
    }
    if (password.length < 8) {
      return const AccountLoginProblem(AccountLoginField.password, '密码至少 8 位');
    }
    if (confirmation != null && confirmation != password) {
      return const AccountLoginProblem(
        AccountLoginField.confirmation,
        '两次输入的密码不一致',
      );
    }
    if (code != null) {
      if (code.isEmpty) {
        return const AccountLoginProblem(
          AccountLoginField.code,
          '先点“获取验证码”，再把邮件里的六位数字填进来',
        );
      }
      if (!RegExp(r'^\d{6}$').hasMatch(code)) {
        return const AccountLoginProblem(
          AccountLoginField.code,
          '验证码是邮件里的六位数字',
        );
      }
    }
    return null;
  }

  /// 发注册验证码之前只要求邮箱填对：密码与确认密码可以随后再填。
  static String? registerCodeProblem({required String identifier}) {
    if (identifier.trim().isEmpty) return '先填写要注册的邮箱';
    if (!identifier.contains('@')) return '邮箱格式不对，检查一下“@”前后的内容';
    return null;
  }

  /// 发登录验证码之前只要求邮箱填对：验证码登录不输入密码。
  static String? loginCodeProblem({required String identifier}) {
    if (identifier.trim().isEmpty) return '先填写登录用的邮箱';
    if (!identifier.contains('@')) return '邮箱格式不对，检查一下“@”前后的内容';
    return null;
  }

  /// 用验证码登录时只要求邮箱填对、验证码是六位数字；密码不参与这次提交。
  static AccountLoginProblem? loginCodeInputProblem({
    required String identifier,
    required String code,
  }) {
    if (identifier.trim().isEmpty) {
      return const AccountLoginProblem(
        AccountLoginField.identifier,
        '先填写登录用的邮箱',
      );
    }
    if (!identifier.contains('@')) {
      return const AccountLoginProblem(
        AccountLoginField.identifier,
        '邮箱格式不对，检查一下“@”前后的内容',
      );
    }
    if (code.isEmpty) {
      return const AccountLoginProblem(
        AccountLoginField.code,
        '先点“获取验证码”，再把邮件里的六位数字填进来',
      );
    }
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      return const AccountLoginProblem(AccountLoginField.code, '验证码是邮件里的六位数字');
    }
    return null;
  }

  /// 注册第一步：向邮箱发六位验证码，成功后交给表单进入第二步。
  Future<AccountCodeResult> sendRegisterCode({
    required String identifier,
  }) async {
    final problem = registerCodeProblem(identifier: identifier);
    if (problem != null) return AccountCodeRejected(problem);
    try {
      await account.requestRegisterVerification(identifier);
      return AccountCodeSent('验证码已经发到 ${identifier.trim()}，十分钟内有效');
    } on FormatException catch (error) {
      return AccountCodeRejected(error.message);
    } catch (error, stack) {
      return AccountCodeFailed(error, stack);
    }
  }

  /// 验证码登录第一步：向已经注册的邮箱发六位验证码，成功后交给表单进入第二步。
  ///
  /// 这个邮箱没有注册过时服务端返回 404，这里换一句“还没有注册”的说明：总体的
  /// `not_found` 文案说的是云端记录，放在这里会让人以为云端数据丢了。
  Future<AccountCodeResult> sendLoginCode({required String identifier}) async {
    final problem = loginCodeProblem(identifier: identifier);
    if (problem != null) return AccountCodeRejected(problem);
    try {
      await account.requestLoginVerification(identifier);
      return AccountCodeSent('验证码已经发到 ${identifier.trim()}，十分钟内有效');
    } on FormatException catch (error) {
      return AccountCodeRejected(error.message);
    } catch (error, stack) {
      if (error is ServerProblem && error.code == 'not_found') {
        return const AccountCodeRejected('这枚邮箱还没有注册，换一个或先注册');
      }
      return AccountCodeFailed(error, stack);
    }
  }

  /// 用邮箱验证码登录：输入不合规时直接给出说明，其余异常保留原始错误与调用栈。
  Future<AccountLoginResult> submitWithCode({
    required String identifier,
    required String code,
  }) async {
    final problem = loginCodeInputProblem(identifier: identifier, code: code);
    if (problem != null) return AccountInputRejected(problem.message);
    try {
      final snapshot = await account.loginWithCode(
        identifier: identifier,
        code: code.trim(),
      );
      return AccountSignedIn(snapshot);
    } on FormatException catch (error) {
      return AccountInputRejected(error.message);
    } catch (error, stack) {
      return AccountLoginFailed(error, stack);
    }
  }

  Future<AccountLoginResult> submit({
    required String identifier,
    required String password,
    required bool register,
    String? confirmation,
    String? code,
  }) async {
    final problem = inputProblem(
      identifier: identifier,
      password: password,
      confirmation: register ? confirmation : null,
      code: register ? code : null,
    );
    if (problem != null) return AccountInputRejected(problem.message);
    try {
      final snapshot = register
          ? await account.register(
              identifier: identifier,
              password: password,
              code: code ?? '',
            )
          : await account.login(identifier: identifier, password: password);
      return AccountSignedIn(snapshot);
    } on FormatException catch (error) {
      return AccountInputRejected(error.message);
    } catch (error, stack) {
      return AccountLoginFailed(error, stack);
    }
  }
}
