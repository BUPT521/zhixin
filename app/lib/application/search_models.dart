/// 查找页的五个来源：题目、材料、讨论、事项、记忆。
///
/// 界面上的 [SearchRange] 另含“全部”一项；“全部”不是第六种来源，而是把这里
/// 五类结果按范围排成组。应用层只认这五类，不依赖界面枚举。
enum SearchSourceKind { questions, materials, discussions, plan, memory }

/// 记录类查找（题目、材料、讨论）从混合结果里拆出来的方式。
///
/// 检索仍走原来的 [SearchService] 口径：原样、关键词与语义三路融合后，再按来源
/// 拆开。题目把同一道题的题目与作答命中并到一行；材料按材料页各占一行；讨论按
/// 会话各占一行，只有消息命中才算讨论结果。
enum RecordSearchKind { question, material, discussion }
