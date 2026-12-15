# 知新提示词请求文本

<!-- 与 buddy_system.md、buddy_tools.md 一起由 app/lib/platform/prompt_assets.dart 读取；只改文案时不需要动 Dart 代码。 -->

## request.chat

看看这道题或这个问题，帮我梳理思路并告诉我现在最该做的一步。

## request.hint

给我一个提示，不直接给答案。

## request.hint_level

请提供 L{{level}} 级渐进提示（L1 指出关注条件，L2 提醒适用概念，L3 给出关键关系式，L4 展示部分推导，L5 给出完整讲解与检验）。不要跳级，也不要重复前面已经给过的同一句提示。

## request.explain

完整讲清这道题的思路与依据，写明每一步依据和易错点。

## request.check

只检查我当前的作答草稿，指出第一个需要注意或可能出错的地方，不要直接给出完整答案或改写掌握度。

## request.grade

批改这次正式提交的作答：核对答案、找出第一处出错步骤、说明依据，并调用 grade_attempt 提交结论与掌握度建议。

## request.review_guard

当前处于防剧透复习模式：未到 L5 或未正式提交前，不得提前给出最终答案或完整解法。
