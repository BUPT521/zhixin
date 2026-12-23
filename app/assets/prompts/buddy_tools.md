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

目标题目的编号

## tool.get_attempts.limit

最多返回几条（1 到 10，默认 5）

## tool.propose_question

从当前讨论中提取一道独立题目卡片，方便用户收编进题库并进入间隔复习队列。

## tool.propose_question.stem

完整清晰的题干文本

## tool.propose_question.reference_solution

可选参考解法摘要，供日后对照使用

## tool.propose_question.suggested_tags

建议归类的标签名（优先复用上下文里列出的既有标签）

## tool.propose_question.material_id

若题目出自某份材料，填写对应的材料编号

## tool.propose_question.page_no

题目在材料中的页码（从 1 开始）

## tool.propose_question.image_indices

这道题对应的本轮用户图片索引（从 0 开始，对应用户消息图片顺序）；没有对应图片时省略或传空数组

## tool.grade_attempt

对本轮上下文中的当前作答给出结构化批改结论、依据、错行号、首个出错点与掌握度建议。

## tool.grade_attempt.model_result

批改结论：correct（正确）、partial（部分正确）、wrong（有误）或 uncertain（无法确定）

## tool.grade_attempt.model_basis

支持该批改结论的具体推理或对照依据

## tool.grade_attempt.error_line

若有错漏，指出作答文本中首个出错的行号（从 1 开始的整数）；无误或无法按行定位时填 null

## tool.grade_attempt.first_error_point

若有错漏，指出第一步出错位置

## tool.grade_attempt.feedback

给学生的简明纠错反馈与下轮重点

## tool.grade_attempt.suggested_mastery

建议调整的掌握度：unmastered、vague、basic 或 mastered

## tool.grade_attempt.suggested_tags

建议补充或修正的标签名称

## tool.propose_citations

提交回答所依据的材料原文位置与逐字摘录；没有依据材料正文时不要调用。

## tool.propose_citations.quote

材料页中的逐字连续摘录

## tool.manage_memory

统一管理长期记忆：action 为 search（按关键词或编号查找不在提示词里的记忆）、add（新增扁平记忆）、update（按本轮编号修改）、delete（按本轮编号删除）。用户明确交代的事项或偏好用 source="user"，你的归纳建议用 source="inferred"。记录称呼、语气等风格偏好时忠实转述用户要求，不添加用户没有说过的“优先于其他称呼或人格”等效力。

## tool.manage_memory.action

操作类型：search、add、update 或 delete

## tool.manage_memory.memory_id

记忆编号（如 m1），用于 update、delete 或按编号 search

## tool.manage_memory.query

当 action=search 时的检索关键词

## tool.manage_memory.content

记忆正文（不超过 {{limit}} 字），用于 add 或 update

## tool.manage_memory.is_pinned

常驻标志：确需每轮稳定带入的重要偏好或约束设为 true

## tool.manage_memory.valid_until

明确有效期截止时间，使用带 Z 的 UTC ISO-8601（例如 2027-01-01T00:00:00Z，与提示词里的当前时间同一格式），长期有效填 null

## tool.manage_memory.source

user 表示用户明确说出，inferred 表示根据交互推断的建议卡片

## tool.submit_probe

连接测试：确认当前模型与接口支持扁平 JSON Schema 工具调用。

## tool.submit_probe.system

你是连接测试助手。只调用 submit_probe 工具并传入 ok=true，不要写正文。

## tool.submit_probe.user

连接测试
