import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/account_login_flow.dart';

void main() {
  group('AccountLoginFlow.inputProblem', () {
    test('邮箱或密码为空时要求先填写', () {
      expect(
        AccountLoginFlow.inputProblem(identifier: ' ', password: 'password123'),
        '填写邮箱与密码后再继续',
      );
      expect(
        AccountLoginFlow.inputProblem(identifier: 'a@b.edu', password: ''),
        '填写邮箱与密码后再继续',
      );
    });

    test('邮箱缺少 @ 时在提交之前说明', () {
      expect(
        AccountLoginFlow.inputProblem(
          identifier: 'student.edu',
          password: 'password123',
        ),
        contains('邮箱格式不对'),
      );
    });

    test('密码不足 8 位时不提交', () {
      expect(
        AccountLoginFlow.inputProblem(
          identifier: 'a@b.edu',
          password: '1234567',
        ),
        '密码至少 8 位',
      );
    });

    test('注册时两次密码不一致不提交，登录不检查确认密码', () {
      expect(
        AccountLoginFlow.inputProblem(
          identifier: 'a@b.edu',
          password: 'password123',
          confirmation: 'password124',
        ),
        '两次输入的密码不一致',
      );
      expect(
        AccountLoginFlow.inputProblem(
          identifier: 'a@b.edu',
          password: 'password123',
          confirmation: 'password123',
          code: '123456',
        ),
        isNull,
      );
      expect(
        AccountLoginFlow.inputProblem(
          identifier: 'a@b.edu',
          password: 'password123',
        ),
        isNull,
      );
    });

    test('注册没有填验证码或验证码不是六位数字时不提交', () {
      expect(
        AccountLoginFlow.inputProblem(
          identifier: 'a@b.edu',
          password: 'password123',
          confirmation: 'password123',
          code: '',
        ),
        contains('发送验证码'),
      );
      expect(
        AccountLoginFlow.inputProblem(
          identifier: 'a@b.edu',
          password: 'password123',
          confirmation: 'password123',
          code: '12345',
        ),
        contains('六位数字'),
      );
    });
  });

  group('AccountLoginFlow.registerCodeProblem', () {
    test('发注册验证码前只要求邮箱填对', () {
      expect(
        AccountLoginFlow.registerCodeProblem(identifier: ' '),
        '先填写要注册的邮箱',
      );
      expect(
        AccountLoginFlow.registerCodeProblem(identifier: 'student.edu'),
        contains('邮箱格式不对'),
      );
      expect(
        AccountLoginFlow.registerCodeProblem(identifier: 'student@bupt.cn'),
        isNull,
      );
    });
  });

  group('AccountLoginFlow.loginCodeProblem', () {
    test('发登录验证码只要求邮箱填对，不要求密码', () {
      expect(AccountLoginFlow.loginCodeProblem(identifier: ' '), '先填写登录用的邮箱');
      expect(
        AccountLoginFlow.loginCodeProblem(identifier: 'student.edu'),
        contains('邮箱格式不对'),
      );
      expect(
        AccountLoginFlow.loginCodeProblem(identifier: 'student@bupt.cn'),
        isNull,
      );
    });

    test('用验证码登录时没有验证码或位数不对都不提交', () {
      expect(
        AccountLoginFlow.loginCodeInputProblem(
          identifier: 'student@bupt.cn',
          code: '',
        ),
        contains('发送验证码'),
      );
      expect(
        AccountLoginFlow.loginCodeInputProblem(
          identifier: 'student@bupt.cn',
          code: '12345',
        ),
        contains('六位数字'),
      );
      expect(
        AccountLoginFlow.loginCodeInputProblem(
          identifier: 'student@bupt.cn',
          code: '123456',
        ),
        isNull,
      );
    });
  });
}
