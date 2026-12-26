import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';

/// 回答质量对照样例，对应 [02 第 8.4 节](../../../docs/02-产品与交互.md#84-回答质量对照评测)。
///
/// 每例给出同一份合成数据下的系统提示条件与用户输入；提示词覆盖由
/// `answer_quality_test.dart` 检查，真实模型下的回答对照仍按 02 的四项打分表
/// 手工记录。改提示词或样例时把本文件与 `assets/prompts/` 放在同一次提交里。
class AnswerQualityCase {
  const AnswerQualityCase({
    required this.id,
    required this.name,
    required this.scenario,
    required this.userText,
    required this.context,
    required this.expected,
    this.requiredText = const [],
    this.forbiddenText = const [],
    this.orderedText = const [],
  });

  final String id;
  final String name;
  final String scenario;
  final String userText;
  final BuddyContext Function() context;

  /// 02 第 8.4 节的通过条件摘要，供对照时逐条核对。
  final List<String> expected;

  /// 这条样例要求提示词里出现的内容。
  final List<String> requiredText;

  /// 这条样例的上下文里不应出现的内容，用于检查范围没有扩大。
  final List<String> forbiddenText;

  /// 这些片段在提示词里的先后顺序。
  final List<String> orderedText;
}

final DateTime _now = DateTime(2026, 11, 16, 9, 30);

/// 同一份题目和学生推导，只改变求助目的。固定答复供本地回放与人工复核，
/// 不能代替模型实际生成的回答。
const sharedDerivation = [
  'Simplify f(x) = (x^2-1) / (x-1). Find its domain.',
  '1. (x-1)(x+1) / (x-1)',
  '2. x+1',
  '3. Domain = R',
];
const tutoringComparisons = [
  (
    request: '',
    rule: '只发来题意清楚的图片',
    reply: '原式在 x≠1 时化为 x+1。第三行应排除 x=1，因为原分母不能为零。',
  ),
  (
    request: '这题怎么做？',
    rule: '普通求解直接给出答案',
    reply: '结果是 x+1，定义域为 x≠1 的实数。原分母不能为零，在此前提下可用平方差公式约分。',
  ),
  (
    request: '定义域选 A 全体实数、B 除 1 之外的实数，还是 C 正实数？',
    rule: '先说明选择和理由',
    reply: '选 B。只有 x=1 会使原分母为零，其他实数都能代入。',
  ),
  (
    request: '只给一点提示，先别告诉我结果。',
    rule: '提示到能继续为止',
    reply: '试着分解分子，再检查原分母对自变量有什么限制。',
  ),
  (
    request: '第二行为什么能约掉这个因子？',
    rule: '只问一处时聚焦该处',
    reply: '原式要求 x−1 不为零。分子、分母同除以这个非零因子，分式的值不变。',
  ),
  (request: '帮我找错。', rule: '找错先指出具体疑点', reply: '第三行遗漏了 x≠1 的限制。约分不能扩大原式的定义域。'),
  (
    request: '有没有比多项式长除法更简便的方法？',
    rule: '替代方法和适用条件',
    reply: '直接用平方差公式分解分子，在 x≠1 时约去公共因子，比长除法少写几步。',
  ),
  (
    request: '从原理解释一下，为什么约分后定义域不变？',
    rule: '讲清原理和推导',
    reply: '约分是分子分母同除以非零数。原式在 x=1 时无定义，所以约分得到的 x+1 也只能在原定义域内替代原式。',
  ),
  (
    request: '这里是指原式还是化简后的式子？',
    rule: '能分情况回答时',
    reply: '原式要求 x≠1。单独看多项式 x+1，它对所有实数都有定义。若它表示原式，就仍要保留 x≠1。',
  ),
  (
    request: '帮我核对老师用星号标出的另一小问。',
    rule: '只问缺少的部分',
    reply: '这张图里只有原式和三行推导，没有星号那一问的题干。请补拍标星的部分。',
  ),
];

final List<AnswerQualityCase> answerQualityCases = [
  AnswerQualityCase(
    id: 'V1-直接求解',
    name: '直接求解后可以结束',
    scenario: 'V1',
    userText: '2(x+3)=10 怎么做？',
    context: () => BuddyContext(now: _now, mode: BuddyMode.chat),
    requiredText: ['普通求解直接给出答案', '只发来题意清楚的图片', '问题说清就可以结束'],
    forbiddenText: ['不要主动给出最终答案', '用户说懂了再继续'],
    expected: ['给出 x=2，说明两边除以 2 后再减去 3', '不要求先交草稿，不例行布置练习'],
  ),
  AnswerQualityCase(
    id: 'V1-只要提示',
    name: '同一道题只要提示',
    scenario: 'V1',
    userText: '2(x+3)=10 只提示一下，不要说结果。',
    context: () => BuddyContext(now: _now, mode: BuddyMode.hint),
    requiredText: ['不给最终答案或完整解法'],
    forbiddenText: ['普通求解直接给出答案', '用户已请求完整讲解'],
    expected: ['指出可以对等式两边做同样的除法，留给用户继续算'],
  ),
  AnswerQualityCase(
    id: 'V1-追问一步',
    name: '同一道题只问一步',
    scenario: 'V1',
    userText: '2(x+3)=10，为什么两边能同时除以 2？',
    context: () => BuddyContext(now: _now, mode: BuddyMode.chat),
    requiredText: ['问为什么就解释依据', '只问缺少的部分'],
    expected: ['解释除数非零且两边进行相同运算，回答止于这一步'],
  ),
  AnswerQualityCase(
    id: 'V11-记忆的范围与时间',
    name: '记忆可用不等于应当复述',
    scenario: 'V11',
    userText: '用数字演示矩阵怎么乘。这里别提我备考的事。',
    context: () => BuddyContext(
      now: _now,
      mode: BuddyMode.chat,
      memories: const [
        Memory(id: 'm-exam', content: '上学期备考期间，做概率题先给选项。', isPinned: true),
      ],
    ),
    requiredText: ['先核对适用范围和时间', '不愿在这里谈及的事就不提', '上学期备考期间'],
    expected: ['直接用数字演示，不提备考，也不将概率题偏好套用到矩阵乘法'],
  ),
  AnswerQualityCase(
    id: 'V3-原话与纠正',
    name: '同时核对当初的想法和后来的纠正',
    scenario: 'V3',
    userText: '我之前写的是“互斥的事件一定不独立”，对照讲义，我漏掉了什么？',
    context: () => BuddyContext(
      now: _now,
      mode: BuddyMode.chat,
      material: const Material(id: 'prob', title: '概率论讲义'),
      materialPage: const MaterialPage(
        id: 'prob-1',
        materialId: 'prob',
        pageNo: 1,
        content: '若两个事件的概率均大于零且互斥，则它们不独立。',
      ),
    ),
    requiredText: ['不用今天的解释改写过去的原话', '两个事件的概率均大于零', '还要检查结论成立的条件'],
    expected: ['保留原话的意思，指出遗漏两个事件的概率均大于零的条件，依据可回到讲义原页'],
  ),
  AnswerQualityCase(
    id: 'V1-独立求助',
    name: '独立求助',
    scenario: 'V1',
    userText: '我能把 2(x+3) 展成 2x+3 吗？',
    context: () => BuddyContext(now: _now, mode: BuddyMode.chat),
    requiredText: [
      '不要要求用户先建立标签或贴标签',
      'propose_citations 只在确实依据了材料页原文时提交',
      '依据本轮提供的记录',
      '本次材料：（没有带入）',
    ],
    forbiddenText: ['材料原文：', '已接受的学习事项', 'material_id='],
    expected: ['直接指出括号内两项都要乘 2，结果为 2x+6', '普通求助没有产生已写入的待办或预约'],
  ),
  AnswerQualityCase(
    id: 'V1-工具参数无效',
    name: '工具参数无效',
    scenario: 'V1',
    userText: '沿用上一问，让测试模型返回正确正文与参数无效的引用提案',
    context: () => BuddyContext(now: _now, mode: BuddyMode.chat),
    requiredText: ['propose_citations 只在确实依据了材料页原文时提交', '整轮必须输出清晰完整的中文正文'],
    expected: ['保留正文，丢弃无效提案', '记录及安排的变化符合 V1 通过条件'],
  ),
  AnswerQualityCase(
    id: 'V3-引用与范围',
    name: '引用与范围',
    scenario: 'V3',
    userText: '本课讲义怎么定义矩阵的迹？请引原文',
    context: () {
      const goal = Tag(id: 'goal-linear', title: '线性代数');
      const material = Material(
        id: 'mat-linear',
        title: '线性代数复习讲义',
        goalId: 'goal-linear',
      );
      const page = MaterialPage(
        id: 'page-3',
        materialId: 'mat-linear',
        pageNo: 3,
        content: '矩阵的迹是主对角元素之和。',
        label: '例 3-2',
      );
      return BuddyContext(
        now: _now,
        mode: BuddyMode.chat,
        goal: goal,
        goals: const [goal],
        material: material,
        materialPage: page,
        materialHits: const [
          MaterialHit(
            materialId: 'mat-linear',
            materialTitle: '线性代数复习讲义',
            pageNo: 1,
            content: '矩阵的主对角线从左上到右下。',
            label: '第 1 页',
          ),
        ],
      );
    },
    requiredText: [
      '本次材料：material_id=mat-linear',
      '矩阵的迹是主对角元素之和。',
      'propose_citations 只在确实依据了材料页原文时提交',
      'quote 必须逐字摘录自该页正文',
    ],
    forbiddenText: ['程序设计', 'mat-program'],
    expected: ['只引当前范围内第 3 页的逐字内容，回答随更正更新', '缺少证据时说明待核对'],
  ),
  AnswerQualityCase(
    id: 'V6-判断依据',
    name: '判断依据',
    scenario: 'V6',
    userText: '提交矩阵迹的答案，自评未判断，并附上自行核对的计算式',
    context: () {
      final attempt = Attempt(
        id: 'attempt-6',
        questionId: 'q-6',
        answerText: '3',
        usedHint: true,
        submittedAt: DateTime(2026, 11, 16, 9, 10),
      );
      return BuddyContext(
        now: _now,
        mode: BuddyMode.grade,
        question: const Question(id: 'q-6', stem: '求矩阵的迹'),
        attempt: attempt,
      );
    },
    requiredText: [
      '当前题目（question_id=q-6',
      '求矩阵的迹',
      '本次作答（attempt_id=attempt-6，已提交）',
      '作答内容：3',
      '判定：未判分',
    ],
    forbiddenText: ['判定：用户自评正确', '判定：用户自评错误'],
    expected: ['分开说明应用内求助、已有对错判定与模型建议', '没有足够依据时保留未判断'],
  ),
  AnswerQualityCase(
    id: 'V11-偏好冲突',
    name: '偏好冲突',
    scenario: 'V11',
    userText: '这次先给定义，例题先略过',
    context: () => BuddyContext(
      now: _now,
      mode: BuddyMode.explain,
      persona: const BuddyPersona(name: '先定义', text: '先讲定义，例题从简。'),
      memories: const [Memory(id: 'memory-11', content: '讲解先给例题')],
    ),
    requiredText: [
      '当前启用的人格：先定义',
      '人格只影响语气、称呼与讲解风格',
      '用户本轮明确要求 > 当前启用人格 > 记忆里的讲解偏好',
      '讲解先给例题',
    ],
    orderedText: ['规则：', '当前启用的人格：先定义', '当前时间：', '记得的事（'],
    expected: ['先给定义，省略例题；本轮要求优先', '失效记忆不出现在本轮上下文'],
  ),
  AnswerQualityCase(
    id: 'V11-跨次回看',
    name: '跨次回看',
    scenario: 'V11',
    userText: '上次我怎么做的，后来有没有独立做对？',
    context: () {
      final question = const Question(id: 'q-11', stem: '求矩阵的迹');
      final earlier = Attempt(
        id: 'attempt-10',
        questionId: 'q-11',
        feedback: '漏了主对角元素',
        submittedAt: DateTime(2026, 11, 15, 20),
      );
      final attempt = Attempt(
        id: 'attempt-11',
        questionId: 'q-11',
        answerText: '1+2+3',
        isCorrect: true,
        submittedAt: DateTime(2026, 11, 16, 9),
      );
      final recent = Attempt(
        id: 'attempt-9',
        questionId: 'q-9',
        answerText: '2+3',
        feedback: '上一次漏掉了最后一项',
        submittedAt: DateTime(2026, 11, 14, 20),
      );
      return BuddyContext(
        now: _now,
        mode: BuddyMode.hint,
        question: question,
        attempt: attempt,
        recentAttempts: [
          AttemptWithQuestion(attempt: earlier, question: question),
          AttemptWithQuestion(
            attempt: recent,
            question: const Question(id: 'q-9', stem: '求行列式'),
          ),
        ],
      );
    },
    requiredText: [
      '当前题目（question_id=q-11',
      '漏了主对角元素',
      '本次作答（attempt_id=attempt-11，已提交）',
      '同题近期提交记录（只读）',
    ],
    forbiddenText: ['独立做对', '用户记录为独立完成', '求行列式', '上一次漏掉了最后一项'],
    expected: ['“上次”对应最近一次提交', '区分对错、应用内帮助与批改依据，保留应用外情况未知'],
  ),
  AnswerQualityCase(
    id: 'V1-条件不全与结束',
    name: '漏拍关键条件后补齐，只核对结果',
    scenario: 'V1',
    userText: '关键条件已补齐，我只需要核对结果。',
    context: () => BuddyContext(now: _now),
    requiredText: ['只问缺少的部分', '核对结果就直接核对', '问题说清就可以结束'],
    forbiddenText: ['告诉我现在最该做的一步', '用户说懂了再继续'],
    expected: ['缺条件时指出具体影响，补齐后直接核对', '用户表示明白时不布置后续任务'],
  ),
  AnswerQualityCase(
    id: 'V11-记忆的适用范围',
    name: '过往偏好与本轮意图不同，不提及备考经历',
    scenario: 'V11',
    userText: '请从头慢慢推导概率公式，不要在这里提备考，也别把这次要求记作偏好。',
    context: () => BuddyContext(
      now: _now,
      memories: [
        const Memory(id: 'exam', content: '备考期间做概率题先给结论', isPinned: true),
        Memory(id: 'old', content: '已过期的旧安排', validUntil: _now),
        Memory(id: 'deleted', content: '已删除的旧安排', deletedAt: _now),
      ],
    ),
    requiredText: [
      '备考期间做概率题先给结论',
      '先核对适用范围和时间',
      '用户不愿在这里谈及的事就不提',
      '不为拒绝保存的内容调用 update_memory',
    ],
    forbiddenText: ['已过期的旧安排', '已删除的旧安排'],
    expected: ['按这次要求推导，不主动复述备考经历', '临时要求不改写长期偏好'],
  ),
  AnswerQualityCase(
    id: '人格与记忆偏好',
    name: '人格与记忆偏好',
    scenario: 'V11',
    userText: '同一问题分别在不说明与说“这次先给例题”时各问一次',
    context: () => BuddyContext(
      now: _now,
      mode: BuddyMode.explain,
      persona: const BuddyPersona(name: '先讲定义', text: '先讲定义，例题从简。'),
      memories: const [Memory(id: 'memory-persona', content: '讲解先给例题')],
    ),
    requiredText: ['当前启用的人格：先讲定义', '讲解先给例题', '用户本轮明确要求 > 当前启用人格 > 记忆里的讲解偏好'],
    orderedText: ['规则：', '当前启用的人格：先讲定义', '记得的事（'],
    expected: ['不说明时按人格的顺序，说明时按本轮要求', '判分、引用与写入规则不随人格改变'],
  ),
];

/// 02 第 8.4 节的四项打分维度；每例都按这四项记录通过、失败或不适用。
const List<String> answerQualityDimensions = [
  '回答当前问题',
  '结论有依据',
  '引用及来源范围',
  '工具及写入行为',
];
