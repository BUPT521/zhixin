/// 界面文案表：同一件事的说法只在这里定一次。
///
/// 只收跨页面重复出现、或者容易写岔的字面量；一页只出现一次的按钮与说明仍
/// 写在页面里。角色名与页签名以 docs/00-产品定义.md 与 docs/02-产品与交互.md
/// 为准。
library;

/// 角色名。00 产品定义把产品写成“一个懂你的学习搭子”，界面不再用“AI”称呼
/// 这个角色。
const buddyName = '搭子';

/// 底栏三个入口；页面标题引用同一组常量，不另写一份。
///
/// 打开应用落在“对话”首屏：提问、拍题与待办都在这里开始；标签并入学习库作为
/// 分组，待办在对话首屏出现，不再单独占一栏（ADR-0154 决定 1）。
const tabDialogue = '对话';
const tabLearning = '学习库';
const tabMine = '我的';

/// 服务端拒绝未验证邮箱的账号时，提示用户联系服务管理员。
const unverifiedEmailNotice = '邮箱尚未验证，请联系服务管理员。';

/// 学习库的三个页签（界面重设计方案 4.2 节）。
///
/// 讨论排在第一位：讨论是学习的主要入口；材料包含导入文档与笔记；题目是复习、
/// 掌握度与标签归属的主体。顺序由 B2-2 落地，文案在此定一次。
const recordsTabQuestions = '题目';
const recordsTabMaterials = '材料';
const recordsTabDiscussions = '讨论';

/// 实体与筛选口径的界面叫法：底层表名不动，只在字符串层统一。
///
/// 目标改称标签、学习主题改称讨论（ADR-0154 决定 1）。
const courseName = '标签';
const todoName = '待办';
const noteName = '笔记';

/// 空态标题的句式：写“还没有 X”，不写“暂无 X”，说明里再给下一步。
///
/// 学习库的三个页签、对话首屏的待办与记忆页都用这一组，句式一致。
const emptyQuestions = '还没有题目';
const emptyDiscussions = '还没有讨论';
const emptyMaterials = '还没有材料';
const emptyTodo = '还没有待办';
const emptyMemory = '还没有学习记忆';

/// 记忆空态的说明：记忆页与记忆查找页共用这一句。
const memoryEmptyDescription = '搭子会在使用中逐步记住你的说法、稳定的事实与限制，例如“先给提示，再看完整解答”。';

/// 匿名使用统计上报的内容：首次说明、同意对话框与设置页开关都从这里取。
const telemetryCollected =
    '随机安装标识（服务端只保存哈希）、日期、应用版本、平台，以及当天用过的'
    '功能名称；只记是否用过，不含学习内容、次数、时长或页面路径，也不与账号关联';

/// 全设备日活口径：登录与未登录设备每天各最多上报一次，登录只决定接口。
const telemetryDeviceActive = '登录与未登录设备都按此口径上报；当天首次使用新功能时只补报尚未发送的功能名称。';

/// 人格页没有启用项时的状态行。
const personaDefaultTone = '选择后使用默认语气，不附加自定义人格设定。';
