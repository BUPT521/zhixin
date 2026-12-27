# 知新工具说明

<!-- 与 buddy_system.md、buddy_prompts.md 一起由 app/lib/platform/prompt_assets.dart 读取、app/lib/ai/prompt_text.dart 解析；只改文案时不需要动 Dart 代码。 -->

## tool.search_sources

首轮摘要不足时，在本轮允许的范围及用户带入的来源内检索材料页、题目与学习记录，每次最多返回五条候选。excerpt 围绕命中位置截取，题目与作答中的出处标记不属于原文。offset 与 end_offset 按原文的 Unicode 字符计数。材料页另带 material_id 与 page_no，可传给 read_material_page 从该位置继续向前或向后读。

## tool.search_sources.query

改写后的检索词，保留关键概念、题号或核心短语

## tool.read_material_page

当材料摘录不足时，按 material_id 与 page_no 分段读取原文。用户本轮附入的整份文件可按需读取指定页，其他材料限于当前页、检索命中页及其相邻页。offset 按 Unicode 字符计数。

## tool.get_attempts

读取指定题目最近几次已提交的作答，只返回本轮尚未读过的记录。answer 是用户作答，judgment 是用户确认的判定或未判分状态，model_result、model_basis 和 feedback 分别是当时搭子的建议、依据和批改反馈。used_hint 只表示应用内是否记录过提示或讲解，不能据此推断是否独立完成。image_count 仅表示当时的作答图片数量，历史图片不随查询返回。

## tool.get_attempts.question_id

目标题目的编号；在题目页上下文中可省略并默认查询当前题目

## tool.get_attempts.limit

最多返回几条（1 到 10，默认 5）

## tool.propose_questions

提出待用户确认的题目，每轮合计最多 5 道。独立短题可直接写成 {"items":["求 3 的平方。","分解因式 x²−1。"]}。工具返回后按原下标只补交有误的项，达到上限就说明还有哪些题未提取。

## tool.propose_questions.items

items 每项是一道完整大题。纯题干字符串和带 stem 的对象可混用。分行、配图或带其他信息时用对象，如 {"items":[{"stem":["如图，求：","（1）周长。","（2）面积。"],"image_indices":[0]}]}。共用条件、原文、病例、图表、备选答案或依赖前问的小问放在同一个 stem 中。只有栏目相同的独立题分别提取。同图多题可重复引用同一图片，跨图续题只建一项。

## tool.propose_questions.stem

填完整题干字符串，或按原顺序逐行填写字符串数组，如 {"stem":["已知 x+y=4。","（1）用 x 表示 y。","（2）若 x=1，求 y。"]}。数组中的空字符串表示空行。保留原题号、单位、币种、否定词、填空线、待填括号和全部作答要求。标题、手写解答和答案另放，公共材料与选项池只写一次，材料与问题之间空一行。
小问、选项、说话人、图注与条件标签按原编号分行，选项续行缩进。词库单列一行，词条用“｜”分隔，保留短语空格。配对题不代连线，排序题保留原顺序。公式用 $...$ 或独立行 $$...$$，数据用 Markdown 表格，程序、SQL、输入与输出样例各用独立的围栏代码块并保留缩进。其他排版沿用 Markdown 或安全 HTML。核对图表、变量和前问引用是否完整。

## tool.propose_questions.title

可选的 10 至 24 字单行标题，概括全题对象和要求，如“含参三次函数的单调性与零点”。不透露答案或方法，无法概括时省略。

## tool.propose_questions.reference_solution

原题附有参考答案时，可单独填写整段字符串或逐行字符串数组。只录题时省略，不将用户作答当作标准答案。

## tool.propose_questions.suggested_tags

可选标签名，优先复用已有标签。

## tool.propose_questions.material_id

来自当前材料页时省略材料编号和页码。另有明确出处时与 page_no 一起填写。

## tool.propose_questions.page_no

与 material_id 对应的材料页码，从 1 开始。

## tool.propose_questions.image_indices

按题面顺序列出本轮相关图片的索引，从 0 开始，如 [0,1]。纯文字题省略，不附无关图片或单独的作答照片。

## tool.grade_attempt

对当前作答给出结构化批改结论，按实际情况填写错行号、首个出错点、简短依据与可选的掌握度建议。需要展开的解释写在回答正文中。

## tool.grade_attempt.model_result

批改结论：correct（正确）、partial（部分正确）、wrong（有误）或 uncertain（无法确定）

## tool.grade_attempt.model_basis

可选的简短对照依据（不超过 120 字，不要复述完整讲解）

## tool.grade_attempt.error_line

仅填写本次作答文字中首个出错的行号（从 1 开始的整数）。无误、无法定位或错误只在图片中时填 null，图片中的错误位置写入 first_error_point。

## tool.grade_attempt.first_error_point

若有错漏，指出第一步出错位置

## tool.grade_attempt.suggested_mastery

可选建议：unmastered、vague、basic 或 mastered。证据不足时省略或填 null，不能用 unmastered 表示未知。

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

提议新增（add）、修改（edit）或删除（remove）一条长期记忆，全部操作均生成待确认草案，由用户核对后才落库。保留事实依据、时间与适用范围，忠实转述用户的要求，不扩展到其他情境或添加用户没有授予的权限。

## tool.update_memory.op

操作类型：add、edit 或 remove

## tool.update_memory.id

记忆编号（如 m1），用于 edit 或 remove

## tool.update_memory.content

用于 add 或 edit 的记忆正文（不超过 {{limit}} 字），写明有依据的事实及已知的适用范围和时间，保留用户原意。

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
