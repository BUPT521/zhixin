/// 各界面首屏订阅的数据表：写入这些表之后，对应的一屏整份重读一次（ADR-0014）。
abstract final class ScreenTables {
  /// 首页摘要：今日待复习、进行中讨论、待办、材料与标签。
  static const Set<String> home = {
    'question',
    'attempt',
    'plan_item',
    'material',
    'material_page',
    'tag',
    'conversation',
    'message',
    'link',
  };

  /// 单流对话工作区：主题、消息、题目、作答、材料、标签与撤销回执。
  static const Set<String> conversation = {
    'conversation',
    'message',
    'question',
    'attempt',
    'material',
    'material_page',
    'tag',
    'link',
    'action_receipt',
  };

  /// 题目详情与复习视图：题干、尝试、最近消息、材料出处、记忆与回执。
  static const Set<String> question = {
    'question',
    'attempt',
    'conversation',
    'message',
    'material',
    'material_page',
    'memory',
    'tag',
    'link',
    'action_receipt',
  };

  /// 讨论与学习记录页。
  static const Set<String> records = {
    'conversation',
    'message',
    'question',
    'attempt',
    'tag',
    'material',
    'link',
  };

  /// 材料列表：材料行、页码与所属标签。
  static const Set<String> materialList = {
    'material',
    'material_page',
    'tag',
    'link',
  };

  /// 材料详情与单页原文。
  static const Set<String> materialPages = {
    'material',
    'material_page',
    'link',
  };

  /// 记忆页：记忆条目。
  static const Set<String> memoryPage = {'memory', 'link'};

  /// 来源单独订阅，删除或恢复原件时只重新核对出处。
  static const Set<String> noteOrigins = {
    ...materialPages,
    'conversation',
    'message',
    'question',
  };
  static const Set<String> memoryOrigins = {...noteOrigins, 'attempt'};

  /// 设置页：拍照方式等设置都在 `app_meta` 里。
  static const Set<String> settings = {'app_meta', 'setting'};

  /// 待办事项列表。
  static const Set<String> planItems = {
    'plan_item',
    'link',
    'question',
    'material',
    'material_page',
  };

  /// 统计页读取的标签与设置。
  static const Set<String> studyStats = {'tag', 'app_meta', 'link'};
}
