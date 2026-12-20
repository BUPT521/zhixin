/// 各界面首屏订阅的数据表：写入这些表之后，对应的一屏整份重读一次（ADR-0014）。
abstract final class ScreenTables {
  /// 首页摘要：今日待复习、进行中讨论、待办、材料与目标。
  static const Set<String> home = {
    'question',
    'attempt',
    'plan_item',
    'material',
    'learning_goal',
    'conversation',
    'message',
  };

  /// 单流对话工作区：主题、消息、题目、作答、材料、目标与撤销回执。
  static const Set<String> conversation = {
    'conversation',
    'message',
    'question',
    'attempt',
    'material',
    'learning_goal',
    'action_receipt',
  };

  /// 题目详情与复习视图：题干、尝试、最近消息、材料出处、记忆与回执。
  static const Set<String> question = {
    'question',
    'attempt',
    'conversation',
    'message',
    'material',
    'memory',
    'action_receipt',
  };

  /// 讨论与学习记录页。
  static const Set<String> records = {
    'conversation',
    'message',
    'question',
    'attempt',
    'learning_goal',
    'material',
  };

  /// 材料列表：材料行、页码与所属目标。
  static const Set<String> materialList = {
    'material',
    'material_page',
    'learning_goal',
  };

  /// 材料详情与单页原文。
  static const Set<String> materialPages = {'material', 'material_page'};

  /// 记忆页：记忆条目。
  static const Set<String> memoryPage = {'memory'};

  /// 设置页：截止小时与拍照方式都在 `app_meta` 里。
  static const Set<String> settings = {'app_meta'};

  /// 安排页的目标选项。
  static const Set<String> goals = {'learning_goal'};

  /// 安排页概览：事项与目标。
  static const Set<String> planOverview = {'plan_item', 'learning_goal'};

  /// 已完成事项的分页。
  static const Set<String> planItems = {'plan_item'};

  /// 统计页读取的课程与设置。
  static const Set<String> studyStats = {'learning_goal', 'app_meta'};
}
