# 知新提示词请求文本

<!-- 与 buddy_system.md、buddy_tools.md 一起由 app/lib/platform/prompt_assets.dart 读取；只改文案时不需要动 Dart 代码。 -->

## request.chat

看看这道题或这个问题，帮我梳理思路并告诉我现在最该做的一步。

## request.hint

给我一个简要提示，点出关键思路即可，不直接给答案。

## request.explain

完整讲清这道题的思路与依据，写明每一步依据和易错点。

## request.check

只检查我当前的作答草稿，指出第一个需要注意或可能出错的地方，不要直接给出完整答案或改写掌握度。

## request.grade

批改这次正式提交的作答：核对答案、找出第一处出错步骤、说明依据，并调用 grade_attempt 提交结论与掌握度建议。
