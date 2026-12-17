import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/server_models.dart';

/// 服务端拒绝里带的容量数字走统一的字节写法，与页面上的容量说明一致。
void main() {
  test('附件空间已满时按四舍五入写已用与上限', () {
    const problem = ServerProblem(
      code: 'storage_full',
      status: 409,
      extra: {'used_bytes': 1025, 'limit_bytes': 4 * 1024 * 1024},
    );
    expect(problem.userMessage, '云端附件空间已满：已用 1 KB，上限 4.0 MB');
  });

  test('字节数写成字符串时照常换算', () {
    const problem = ServerProblem(
      code: 'storage_full',
      status: 409,
      extra: {'used_bytes': '1536', 'limit_bytes': 5},
    );
    expect(problem.userMessage, '云端附件空间已满：已用 2 KB，上限 5 B');
  });

  test('旧密码摘要过了升级截止时说明改用验证码登录后重设', () {
    const problem = ServerProblem(
      code: 'password_upgrade_required',
      status: 403,
    );
    expect(problem.userMessage, '当前密码需要升级，请用邮箱验证码登录后重设密码');
  });
}
