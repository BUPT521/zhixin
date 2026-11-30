# 知新工具说明

<!-- 与 buddy_system.md、buddy_prompts.md 一起由 app/lib/platform/prompt_assets.dart 读取、app/lib/ai/prompt_text.dart 解析；只改文案时不需要动 Dart 代码。 -->

## tool.add_memory

新增一条长期记忆。只提交，不直接写数据库：用户明确说出的记忆由程序先记下并可撤销，你推断的记忆由用户点“记下”后才保存。写入前程序会用正文查同标签、同范围或全局的相似条目；有本轮还没看过的候选时这次不写入，结果里会给出候选编号与正文，是同一件事就用 update_memory 合并进去，确实是新的就再调用一次 add_memory。kind 只有三类：episodic 是发生过的一件事，带时间与对象；semantic 是关于用户的稳定事实与限制；procedural 是该怎么做的做法。只记长期有用或本次有效的内容，寒暄、一次性情绪和单次卡点不要提交。用户明确说出的内容 source 用 user 并附一句原话；你根据记录推断的用 inferred，用户没有说过的不要编造。

## tool.add_memory.content

一条完整的记忆，不超过 {{limit}} 字；语义与程序、不加有效期、不限定范围的记忆会每轮带入，所以只写确实长期成立的内容

## tool.add_memory.valid_until

有明确时间边界时写 YYYY-MM-DD HH:MM:SS，长期有效填 null

## tool.add_memory.search_terms

用户可能怎样问到这条记忆，几条短语用换行分隔，可省略；只进检索索引，不在界面显示

## tool.add_memory.source

用户明确说出的用 user，你推断的用 inferred

## tool.add_memory.quote

source 为 user 时，从本轮用户消息里逐字摘一句原话；程序核对不到会按推断处理

## tool.update_memory

修改一条记忆，写入新全文。只能改提示词里带编号的条目或本轮工具返回过的记忆；memory_id 用 [m3] 里的编号。用户明确说出的修改附一句原话，由程序直接执行并可撤销；你推断的修改由用户确认后保存，卡片上显示改动前后。省略 kind 表示不改类型，省略 valid_until 表示不改有效期，省略 search_terms 表示沿用原线索；要清掉有效期时显式传 null。

## tool.update_memory.memory_id

要修改的记忆编号，例如 m3

## tool.update_memory.content

修改后的完整正文，不超过 {{limit}} 字

## tool.update_memory.kind

改成哪一类；省略表示不改

## tool.update_memory.valid_until

新的有效期；省略表示不改，长期有效填 null

## tool.update_memory.search_terms

新的检索线索；省略表示沿用原来的

## tool.update_memory.source

用户明确说出的用 user，你推断的用 inferred

## tool.update_memory.quote

source 为 user 时，从本轮用户消息里逐字摘一句原话

## tool.delete_memory

删除一条记忆，不再参与回答；只是改状态，撤销后恢复。只能删提示词里带编号的条目或本轮工具返回过的记忆。用户明确说出的删除附一句原话，由程序直接执行并可撤销；你推断的删除由用户确认后保存。

## tool.delete_memory.memory_id

要删除的记忆编号，例如 m5

## tool.delete_memory.source

用户明确说出的用 user，你推断的用 inferred

## tool.delete_memory.quote

source 为 user 时，从本轮用户消息里逐字摘一句原话

## tool.search_memory

按需读记忆。提示词里只放了常驻与本次相关的条目，其余记忆用这个工具找。给 query 时按查询返回最多五条最相关的记忆；给 memory_id 时读回那一条的全文。每轮最多调用三次，读取有总字数预算，超出时停止并说明。结果里的编号可以接着用于 update_memory 与 delete_memory。

## tool.search_memory.query

按用户会怎么问它来改写，保留关键名词与说法

## tool.search_memory.memory_id

要读全文的记忆编号，例如 m7；与 query 二选一

## tool.propose_next_steps

提交 1–3 条下一步建议。只是建议，用户选择开始或保存为事项之后才由程序写入。每条写清做什么与做到什么算结束，材料出处或题号写进标题或动作里。用户没有问下一步时不要提交。

## tool.propose_next_steps.title

动作标题

## tool.propose_next_steps.action

具体动作

## tool.propose_next_steps.end_condition

什么时候算结束

## tool.propose_next_steps.minutes

预计分钟数，可省略

## tool.propose_citations

提交这次回答依据的材料页。quote 必须逐字摘录该页原文，material_id 用材料页前面标的编号；不要改写、拼接或编造页码。没有依据就不要调用。

## tool.propose_citations.quote

原文逐字摘录

## tool.propose_assessment

提交这次学习结果的判断。只提交依据，不替用户判分；结果区分独立完成、辅助完成与待核实。

## tool.propose_assessment.basis

依据哪段原文或哪次提示

## tool.propose_study_steps

按本次给出的材料页提出学习步骤，覆盖本次范围。每步必须填写整数 page_from 与 page_to，从本次范围的第一页起连续覆盖到最后一页，不跳页、不重叠，一步可以覆盖多页；步数不超过范围内的页数。完成目标必需、但材料里没有展开的内容标 is_prerequisite=true 并写进 note。不要替用户安排时间。

## tool.propose_study_steps.title

这一步做什么

## tool.propose_study_steps.note

补充说明

## tool.read_material_page

当材料检索摘录不足以回答时，读取本轮检索命中的指定材料页原文。offset 按 Unicode 字符计数，从页首读取时省略，需要后续原文时用 next_offset。

## tool.search_sources

首轮摘录不足时，在本轮范围与用户带入的来源内改写查询补搜。每轮最多调用两次，每次最多五条候选，摘录约两百字；不能扩大到当前目标、材料与这条讨论之外。

## tool.search_sources.query

改写后的查询，保留题号、公式或原句

## tool.submit_probe

连接测试：确认这个模型或地址可以返回工具调用。

## tool.submit_probe.system

你是连接测试助手。只调用 submit_probe 工具，不要写正文。

## tool.submit_probe.user

连接测试
