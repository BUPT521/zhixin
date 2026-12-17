import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/application/answer_outcome.dart';
import 'package:zhixin/application/attachment_service.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/rules/notices.dart';

void main() {
  test('停止生成保留已经显示的部分，并记为用户停止', () {
    final outcome = interpretModelAnswer(
      const BuddyReply(text: '先看定义', stopped: true),
    );

    expect(outcome.text, '先看定义');
    expect(outcome.fromModel, isTrue);
    expect(outcome.stopped, isTrue);
    expect(outcome.interrupted, isFalse);
    expect(outcome.notices, [Notice.userStopped]);
  });

  test('还没有正文就停止时不把空回答当成模型结果', () {
    final outcome = interpretModelAnswer(
      const BuddyReply(text: '  ', stopped: true),
    );

    expect(outcome.text, '已停止生成。');
    expect(outcome.fromModel, isFalse);
    expect(outcome.notices, [Notice.userStopped]);
  });

  test('中断且没有正文时不写正文，按调用失败保留之前的提示状态', () {
    final outcome = interpretModelAnswer(
      const BuddyReply(text: '', interrupted: true),
      notices: const [Notice.imagesUnavailable],
      omittedImages: const [AttachmentOmissionReason.uploadDisabled],
    );

    expect(outcome.text, '');
    expect(outcome.fromModel, isFalse);
    expect(outcome.interrupted, isFalse);
    expect(outcome.modelFailed, isTrue);
    expect(outcome.notices, [Notice.imagesUnavailable, Notice.modelCallFailed]);
    expect(outcome.omittedImages, [AttachmentOmissionReason.uploadDisabled]);
  });

  test('中断保留正文并给出中断原因，截断保留正文并记为被截断', () {
    final interrupted = interpretModelAnswer(
      const BuddyReply(
        text: '先看定义',
        interrupted: true,
        interruptedReason: '连接中断',
      ),
    );
    expect(interrupted.text, '先看定义');
    expect(interrupted.fromModel, isTrue);
    expect(interrupted.interrupted, isTrue);
    expect(interrupted.notices, [Notice.generationInterrupted]);
    expect(interrupted.detail, '连接中断');

    final truncated = interpretModelAnswer(
      const BuddyReply(text: '先看定义', truncated: true),
    );
    expect(truncated.text, '先看定义');
    expect(truncated.fromModel, isTrue);
    expect(truncated.notices, [Notice.answerTruncated]);
  });

  test('模型拒绝工具声明时记下这次没有引用与记忆', () {
    final outcome = interpretModelAnswer(
      const BuddyReply(text: '依据本轮摘录回答。', toolsSkipped: true),
    );
    expect(outcome.notices, [Notice.toolsUnavailable]);
    expect(outcome.usable, isTrue);
  });

  test('可用性判断统一：只有来自模型、未停止、未中断、未截断才算完整', () {
    bool usable(BuddyReply reply) => interpretModelAnswer(reply).usable;

    expect(usable(const BuddyReply(text: '完整回答')), isTrue);
    expect(usable(const BuddyReply(text: '先看定义', stopped: true)), isFalse);
    expect(usable(const BuddyReply(text: '先看定义', interrupted: true)), isFalse);
    expect(usable(const BuddyReply(text: '先看定义', truncated: true)), isFalse);
    // 中断且没有正文时没有可用的正文，同样不可用。
    expect(usable(const BuddyReply(text: '', interrupted: true)), isFalse);
  });

  test('截断与换正文只改说明与正文，其余收尾状态照旧', () {
    final outcome = interpretModelAnswer(
      const BuddyReply(
        text: '先看定义',
        interrupted: true,
        interruptedReason: '连接中断',
      ),
    );
    expect(outcome.truncated, isFalse);
    final blanked = outcome.copyWith(text: '');
    expect(blanked.text, '');
    expect(blanked.interrupted, isTrue);
    expect(blanked.detail, '连接中断');
    final noticed = outcome.copyWith(
      notices: [...outcome.notices, Notice.memorySaveFailed],
    );
    expect(noticed.notices, [
      Notice.generationInterrupted,
      Notice.memorySaveFailed,
    ]);
    expect(noticed.text, '先看定义');
  });

  test('恢复入口口径：未配置要登录，额度用尽只在可买积分时给购买入口', () {
    const notConfigured = SavedAnswerStatus(
      notices: [Notice.modelNotConfigured],
    );
    expect(notConfigured.loginRequired, isTrue);
    expect(notConfigured.canPurchasePoints, isFalse);

    const readFailed = SavedAnswerStatus(
      notices: [Notice.modelConfigReadFailed],
    );
    expect(readFailed.loginRequired, isFalse, reason: '配置读不出来靠登录修不好');
    expect(readFailed.needsConfig, isTrue);

    expect(
      const SavedAnswerStatus(failure: LlmFailure.notConfigured).loginRequired,
      isTrue,
    );
    for (final reason in [
      QuotaExhaustedReason.account,
      QuotaExhaustedReason.points,
    ]) {
      final status = SavedAnswerStatus(
        failure: LlmFailure.quotaExhausted,
        quotaReason: reason,
      );
      expect(status.loginRequired, isFalse);
      expect(status.canPurchasePoints, isTrue, reason: '$reason 可以买积分继续');
    }
    for (final reason in [
      QuotaExhaustedReason.instance,
      QuotaExhaustedReason.syncing,
      null,
    ]) {
      final status = SavedAnswerStatus(
        failure: LlmFailure.quotaExhausted,
        quotaReason: reason,
      );
      expect(status.canPurchasePoints, isFalse, reason: '$reason 买积分解决不了');
    }
  });
}
