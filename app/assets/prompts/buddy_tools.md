# 知新工具说明

<!-- 与 buddy_system.md、buddy_prompts.md 一起由 app/lib/platform/prompt_assets.dart 读取、app/lib/ai/prompt_text.dart 解析；只改文案时不需要动 Dart 代码。 -->

## tool.search_sources

首轮摘要不足时，在当前允许的目录/范围及用户带入的来源内检索材料页、题目与学习记录，每次最多返回五条候选。结果中的 excerpt 围绕命中位置截取，offset 与 end_offset 是按 Unicode 字符计数的原文位置；材料页另带 material_id 与 page_no，可传给 read_material_page 从该位置继续向前或向后读。

## tool.search_sources.query

改写后的检索词，保留关键概念、题号或核心短语

## tool.read_material_page

当材料摘录不足时，按 material_id 与 page_no 分段读取本轮命中的材料页正文；也可补读同一份已授权材料的相邻页（上一页或下一页）。offset 按 Unicode 字符计数。

## tool.get_attempts

读取指定题目最近几次已提交的历史作答记录，以及当时是否借助过提示，用于定位持续性薄弱环节。

## tool.get_attempts.question_id

目标题目的编号；在题目页上下文中可省略并默认查询当前题目

## tool.get_attempts.limit

最多返回几条（1 到 10，默认 5）

## tool.propose_questions

从当前讨论中一次提取一道或多道独立题目卡片，方便用户收编进题库并进入间隔复习队列。

## tool.propose_questions.items

每道完整大题一项。例：含参函数求单调性、极值、零点为一题，斜面受力与后续运动为一题，同一实验的装置、数据和误差分析为一题，共用原文的阅读理解、完形填空、七选五、选词填空、段落匹配、语法填空各为一题，共用病例的 A3/A4 组题与共用备选答案的 B1 配伍题各为一题，共享案情、给定资料、工程背景与事件或财会资料与业务的案例分析、申论、公文写作、账务处理与综合计算题各为一题，同一题面下的算法编程、SQL 查询、系统设计与排障题各为一题，成组的配对题或排序题为一题。选择题、判断题、名词解释或简答题栏目下各有独立条件的题目分别成项。跨图续题合并并按顺序关联图片，同图多题分别引用所需图片。

## tool.propose_questions.stem

忠实保留题号、条件、单位、币种、否定词、填空线、待填括号、原文和所有作答要求，不混入手写解答、参考答案或标题。公共条件、共用病例、背景资料和备选选项池只写一次。小问如（1）（2）、（一）（二）、(a)(b)、(i)(ii)、I. II. 与选项如 A. B.、（A）、[A] 各自另起一行，判断或选择待填括号保留原样，配对题与排序题保留两侧列表或候选顺序，阅读材料、案例背景、给定资料、病例、事件、业务与问题或要求之间空一行。数学与理化公式用 $...$ 或独立行 $$...$$，实验数据、财务报表、数据库表结构与统计表用 Markdown 表格，程序、SQL、配置或命令用带语言的围栏代码块，并保留输入输出描述、样例与约束条件。没有对应题型的特殊结构（如多级提纲、重点加粗、下划线、引文、列表、脚注或折叠说明）直接用 Markdown（含标题、加粗、删除线、引用、列表、行内代码、表格、围栏代码块及 `<u>`、`<sup>`、`<sub>` 等安全 HTML 排版标签）忠实表达。保留原有材料、图注、说话人和条件标签，如“材料一：”“图1：”“甲：”“已知：”“求证：”。选词题的词库单列一行，词条用全角竖线分隔，短语内部保留空格。配对题不代连线，程序的输入输出样例分别放进独立的代码块，保留缩进。检查每个图、表、变量与前问引用都有对应内容。

## tool.propose_questions.title

建议生成 10 至 24 字的单行纯文本标题，概括全题对象与要求，如“含参三次函数的单调性与零点”“慢性心衰患者的病例分析”“年度存货减值的账务处理”“施工变更与索赔的案例分析”“销售订单表的 SQL 统计分析”。不泄露答案、关键方法或未给出的知识点，无法可靠概括时省略。

## tool.propose_questions.reference_solution

可选参考解法摘要，供日后对照使用

## tool.propose_questions.suggested_tags

建议归类的标签名（优先复用上下文里列出的既有标签）

## tool.propose_questions.material_id

若题目出自某份材料，填写对应的材料编号

## tool.propose_questions.page_no

题目在材料中的页码（从 1 开始）

## tool.propose_questions.image_indices

这道题对应的本轮用户图片索引（从 0 开始，对应用户消息图片顺序）；没有对应图片时省略或传空数组

## tool.grade_attempt

对本轮上下文中的当前作答给出结构化批改结论、错行号、首个出错点、简短依据与掌握度建议；完整讲解写在回答正文中。

## tool.grade_attempt.model_result

批改结论：correct（正确）、partial（部分正确）、wrong（有误）或 uncertain（无法确定）

## tool.grade_attempt.model_basis

可选的简短对照依据（不超过 120 字，不要复述完整讲解）

## tool.grade_attempt.error_line

若有错漏，指出作答文本中首个出错的行号（从 1 开始的整数）；无误或无法按行定位时填 null

## tool.grade_attempt.first_error_point

若有错漏，指出第一步出错位置

## tool.grade_attempt.suggested_mastery

建议调整的掌握度：unmastered、vague、basic 或 mastered

## tool.grade_attempt.suggested_tags

建议补充或修正的标签名称

## tool.propose_citations

提交回答所依据的材料原文位置与逐字摘录；没有依据材料正文时不要调用。

## tool.propose_citations.quote

材料页中的逐字连续摘录

## tool.search_memories

按关键词或编号在未删除且未过期的全局长期记忆中查找不在提示词里的条目；记忆只作偏好参考，不可作为教材引文。

## tool.search_memories.query

检索关键词

## tool.search_memories.id

记忆编号（如 m1 或主键）

## tool.update_memory

提议新增（add）、修改（edit）或删除（remove）一条长期记忆；全部操作均生成待确认草案，由用户核对后才落库。记录称呼、语气等风格偏好时忠实转述用户要求，不添加用户没有说过的“优先于其他称呼或人格”等效力。

## tool.update_memory.op

操作类型：add、edit 或 remove

## tool.update_memory.id

记忆编号（如 m1），用于 edit 或 remove

## tool.update_memory.content

记忆正文（不超过 {{limit}} 字），用于 add 或 edit

## tool.update_memory.is_pinned

常驻标志：确需每轮稳定带入的重要偏好或约束设为 true；edit 时省略或填 null 表示保留原值，设为 false 表示取消常驻

## tool.update_memory.valid_until

明确有效期截止时间，使用带 Z 的 UTC ISO-8601（例如 2027-01-01T00:00:00Z，与提示词里的当前时间同一格式）；add 时长期有效填 null，edit 时省略表示保留原值、填 null 表示清除有效期改为长期有效

## tool.submit_probe

连接测试：确认当前模型与接口支持扁平 JSON Schema 工具调用。

## tool.submit_probe.system

你是连接测试助手。只调用 submit_probe 工具并传入 ok=true，不要写正文。

## tool.submit_probe.user

连接测试
