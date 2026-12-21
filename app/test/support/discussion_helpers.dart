import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/domain/models/study.dart' show Tag;

/// 准备测试数据用的建讨论入口。
///
/// 生产代码建讨论都经 `reply` 的首条消息完成，`DiscussionService` 不再保留只在
/// 测试里使用的 `createConversation`；用例在这里直接写仓储，标题也让用例自己
/// 指定。
extension TestConversationSetup on DiscussionService {
  Future<String> createConversation({
    String? title,
    String? goalId,
    List<Tag> tags = const [],
    String? materialId,
  }) => conversations.create(
    title: title,
    goalId: goalId,
    tags: tags,
    materialId: materialId,
  );
}
