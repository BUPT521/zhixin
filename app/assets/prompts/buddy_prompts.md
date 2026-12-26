# 知新提示词请求文本

<!-- 与 buddy_system.md、buddy_tools.md 一起由 app/lib/platform/prompt_assets.dart 读取；只改文案时不需要动 Dart 代码。 -->

## request.chat

请直接回答这个问题。需要求解时，给出答案和必要的解法。

## request.hint

请提示我关键的一步，不直接给答案，我想自己接着往下做。

## request.explain

请给出答案，完整讲清这道题的思路和每一步的依据。

## request.grade

请批改本次作答，核对答案和过程，说明依据。如有错误，指出第一处出错的步骤。调用 grade_attempt 提交结论，依据不足时不建议掌握度。
