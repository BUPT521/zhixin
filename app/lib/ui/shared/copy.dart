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

/// 用户在选取或确认保存文件前就能看到原件的去向。
const materialFileSyncNotice = '原件保存在本机，同步账号数据时一并上传，云端备份也包含原件。';

/// 本机解析和账号同步是两次不同的操作。只有导入文件才会保留原件。
const materialFileImportNotice = '文件在本机解析，不消耗积分。$materialFileSyncNotice';

/// 实体与筛选口径的界面叫法：底层表名不动，只在字符串层统一。
///
/// 目标改称标签、学习主题改称讨论（ADR-0154 决定 1）。
const courseName = '标签';
const todoName = '待办';
const noteName = '笔记';

/// 空态标题的句式：写“还没有 X”，不写“暂无 X”，说明里再给下一步。
///
/// 学习库的三个页签与记忆页都用这一组，句式一致。
const emptyQuestions = '还没有题目';
const emptyDiscussions = '还没有讨论';
const emptyMaterials = '还没有材料';
const emptyMemory = '还没有学习记忆';

/// 记忆空态的说明：记忆页与记忆查找页共用这一句。
const memoryEmptyDescription = '你可以写下希望搭子记住的事。搭子提出的记忆，经过你确认才会保存。';

/// 匿名使用统计上报的内容：首次说明、同意对话框与设置页开关都从这里取。
const telemetryCollected = '匿名活跃信息（版本、平台与用到的功能名，不含学习内容，不关联账号）';

/// 全设备日活口径：已并入简化说明，保留空常量以兼容旧引用。
const telemetryDeviceActive = '';

/// 人格页没有启用项时的状态行。
const personaDefaultTone = '使用默认语气';
