import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/account_login_flow.dart';

void main() {
  group('AccountLoginFlow.inputProblem', () {
    test('邮箱或密码为空时指出是哪一栏没有填', () {
      final blankIdentifier = AccountLoginFlow.inputProblem(
        identifier: ' ',
        password: 'password123',
      );
      expect(blankIdentifier?.field, AccountLoginField.identifier);
      expect(blankIdentifier?.message, '先填写邮箱');

      final blankPassword = AccountLoginFlow.inputProblem(
        identifier: 'a@b.edu',
        password: '',
      );
      expect(blankPassword?.field, AccountLoginField.password);
      expect(blankPassword?.message, '先填写密码');
    });

    test('邮箱缺少 @ 时在邮箱一栏说明', () {
      final problem = AccountLoginFlow.inputProblem(
        identifier: 'student.edu',
        password: 'password123',
      );
      expect(problem?.field, AccountLoginField.identifier);
      expect(problem?.message, contains('邮箱格式不对'));
    });

    test('密码不足 8 位时不提交，问题写在密码一栏', () {
      final problem = AccountLoginFlow.inputProblem(
        identifier: 'a@b.edu',
        password: '1234567',
      );
      expect(problem?.field, AccountLoginField.password);
      expect(problem?.message, '密码至少 8 位');
    });

    test('注册时两次密码不一致写在确认密码一栏，登录不检查确认密码', () {
      final mismatch = AccountLoginFlow.inputProblem(
        identifier: 'a@b.edu',
        password: 'password123',
        confirmation: 'password124',
      );
      expect(mismatch?.field, AccountLoginField.confirmation);
      expect(mismatch?.message, '两次输入的密码不一致');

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
      final missing = AccountLoginFlow.inputProblem(
        identifier: 'a@b.edu',
        password: 'password123',
        confirmation: 'password123',
        code: '',
      );
      expect(missing?.field, AccountLoginField.code);
      expect(missing?.message, contains('获取验证码'));

      final malformed = AccountLoginFlow.inputProblem(
        identifier: 'a@b.edu',
        password: 'password123',
        confirmation: 'password123',
        code: '12345',
      );
      expect(malformed?.field, AccountLoginField.code);
      expect(malformed?.message, contains('六位数字'));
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
      final missing = AccountLoginFlow.loginCodeInputProblem(
        identifier: 'student@bupt.cn',
        code: '',
      );
      expect(missing?.field, AccountLoginField.code);
      expect(missing?.message, contains('获取验证码'));

      final malformed = AccountLoginFlow.loginCodeInputProblem(
        identifier: 'student@bupt.cn',
        code: '12345',
      );
      expect(malformed?.field, AccountLoginField.code);
      expect(malformed?.message, contains('六位数字'));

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
