import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/application/failure_notice.dart';
import 'package:zhixin/application/legal_document_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/local_data_reset.dart';
import 'package:zhixin/domain/models/backup_error.dart';
import 'package:zhixin/domain/models/persona.dart';

void main() {
  test('原始异常不进入说明，动作、保留状态与下一步都在', () {
    final text = failureNotice(
      StateError("database error sql 'SELECT * FROM message' args [真实的学习内容]"),
      action: '读取学习记录',
      kept: '本机记录没有改动',
      next: '可以点重试再试',
    );

    expect(text, '读取学习记录没有完成，本机记录没有改动。可以点重试再试。');
    expect(text, isNot(contains('database')));
    expect(text, isNot(contains('真实的学习内容')));
  });

  test('模型调用只显示按类型归类的说法，不带配置与响应体', () {
    final text = failureNotice(
      const LlmException(LlmFailure.auth, '401 invalid key sk-secret'),
      action: '获取帮助',
      kept: '题目与本地回答已经保存',
      next: '检查登录状态与模型名后重试',
    );

    expect(text, contains('模型调用失败（登录已失效或没有访问权限）'));
    expect(text, contains('题目与本地回答已经保存'));
    expect(text, isNot(contains('sk-secret')));
    expect(text, isNot(contains('401')));
  });

  test('可预期失败直接显示原因，不再退化成“动作没有完成”', () {
    final text = failureNotice(
      const UserFailure('未找到这条讨论，可能已经被删除。'),
      action: '发送消息',
      kept: '已经写下的消息没有改动',
      next: '返回记录列表重新打开',
    );

    expect(text, '未找到这条讨论，可能已经被删除，已经写下的消息没有改动。返回记录列表重新打开。');
    expect(text, isNot(contains('发送消息没有完成')));
  });

  test('清空数据没有删干净时说明具体对象，并保留重试路径', () {
    final text = failureNotice(
      const LocalDataResetFailure(['主库：文件被占用', '附件目录：拒绝访问']),
      action: '清空全部记录',
      kept: '已经删除的内容不会恢复，没有删掉的记录仍在原处',
      next: '可以再试一次清空',
    );

    expect(text, contains('本机数据没有全部清除（主库：文件被占用；附件目录：拒绝访问）'));
    expect(text, contains('没有删掉的记录仍在原处'));
    expect(text, isNot(contains('清空全部记录没有完成')));
  });

  test('备份失败保留已经说明的原因，不重复句末标点', () {
    final text = failureNotice(
      const BackupException('数据包版本与当前应用不一致。'),
      action: '恢复数据包',
      kept: '当前库没有改动',
    );

    expect(text, '数据包版本与当前应用不一致，当前库没有改动。');
  });

  test('同步协议与世代变更说明直接给用户看，不退化成通用失败', () {
    final mismatch = failureNotice(
      const SyncSchemaMismatch(server: 3, client: 2),
      action: '同步',
      kept: '本机数据没有改动',
    );
    expect(mismatch, contains('服务端接受同步协议 v3'));
    expect(mismatch, isNot(contains('同步没有完成')));

    final genChanged = failureNotice(
      const SyncGenerationChanged(),
      action: '同步',
      kept: '本机数据没有改动',
    );
    expect(genChanged, contains('云端世代已变化'));
    expect(genChanged, contains('本机数据没有改动'));

    final reset = failureNotice(
      const SyncGenerationChanged(SyncGenerationCause.resetRequired),
      action: '同步',
      kept: '本机数据没有改动',
    );
    expect(reset, contains('云端已重建'));
  });

  test('人格校验失败保留原因，下一步指向修改或重新导入', () {
    final text = failureNotice(
      const PersonaValidationException('人格设定 812 字，超出上限 12 字（上限 800 字）'),
      action: '保存自定义风格',
      kept: '原有风格配置没有改动',
      next: '请按提示修改后重新保存',
    );

    expect(text, contains('812 字'));
    expect(text, contains('原有风格配置没有改动'));
    expect(text, contains('按提示修改后重新保存'));
    expect(text, isNot(contains('保存自定义风格没有完成')));
  });

  test('人格不在清单里时给出重新选择的下一步', () {
    final text = failureNotice(
      const PersonaNotFound('custom-1'),
      action: '切换对话风格',
      kept: '当前对话风格没有改动',
      next: '请重新打开面板后重新选择',
    );

    expect(text, contains('这个对话风格已经不在清单里'));
    expect(text, contains('请重新打开面板后重新选择'));
    expect(text, isNot(contains('custom-1')));
  });

  test('法律文档不可用保留读取原因，下一步可重新加载或换浏览器', () {
    final text = failureNotice(
      const LegalDocumentUnavailable('请求超时'),
      action: '打开用户须知',
      kept: '没有显示旧版正文',
      next: '可以重新加载重试，或复制地址用浏览器打开',
    );

    expect(text, contains('法律文档读不出来（请求超时）'));
    expect(text, contains('没有显示旧版正文'));
    expect(text, contains('重新加载重试'));
    expect(text, contains('用浏览器打开'));
  });
}
