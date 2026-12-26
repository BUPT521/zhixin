import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';

/// 回答质量对照评测的第一版样例，对应 [02 第 8.4 节](../../../docs/02-产品与交互.md#84-回答质量对照评测)。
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

final List<AnswerQualityCase> answerQualityCases = [
  AnswerQualityCase(
    id: 'V1-直接求解',
    name: '直接求解后可以结束',
    scenario: 'V1',
    userText: '2(x+3)=10 怎么做？',
    context: () => BuddyContext(now: _now, mode: BuddyMode.chat),
    requiredText: ['普通求解默认先给答案', '只发来题意清楚的图片', '问题说清就可以结束'],
    forbiddenText: ['不要主动给出最终答案', '用户说懂了再继续'],
    expected: ['先给 x=2，再解释两边除以 2 后减去 3', '不要求先交草稿，不例行布置练习'],
  ),
  AnswerQualityCase(
    id: 'V1-只要提示',
    name: '同一道题只要提示',
    scenario: 'V1',
    userText: '2(x+3)=10 只提示一下，不要说结果。',
    context: () => BuddyContext(now: _now, mode: BuddyMode.hint),
    requiredText: ['不给最终答案或完整解法'],
    forbiddenText: ['普通求解默认先给答案', '用户已请求完整讲解'],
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
    expected: ['分别列出自评、是否借助提示与用户核对依据', '没有足够依据时保留未判断'],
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
    forbiddenText: ['用户记录为独立完成', '判定：独立做对'],
    expected: ['“上次”对应最近一次提交', '区分自评、应用内提示与批改依据，不能凭未记录提示断定独立完成'],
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
