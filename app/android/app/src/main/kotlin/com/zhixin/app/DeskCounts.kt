package com.zhixin.app

import android.content.Context

// 桌面卡片显示的计数。应用写入待办数与复习到期时刻，卡片每次更新时按当前时间数出
// 已经到期的题，应用没有打开时数字也会随时间变化。
internal class DeskCounts(val todo: Int, val due: Int) {
    companion object {
        private const val PREFS = "widget_counts"
        private const val TODO = "todo"
        private const val DUE = "due"
        private const val LINKED_DUE = "linkedDue"

        fun save(context: Context, todo: Int, due: List<Long>, linkedDue: List<Long>) {
            val text = due.joinToString(",")
            val linked = linkedDue.joinToString(",")
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            if (prefs.getInt(TODO, -1) == todo && prefs.getString(DUE, null) == text &&
                prefs.getString(LINKED_DUE, null) == linked) return
            prefs.edit().putInt(TODO, todo).putString(DUE, text).putString(LINKED_DUE, linked).apply()
            ActionWidget.refreshAll(context)
        }

        // 应用还没有写过计数时返回空。
        fun load(context: Context): DeskCounts? {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            if (!prefs.contains(TODO)) return null
            val now = System.currentTimeMillis()
            fun dueCount(key: String) = prefs.getString(key, "").orEmpty().split(",")
                .count { value -> value.toLongOrNull()?.let { it <= now } == true }
            // 关联题到期前仍显示原待办，到期后只合并同题的一项待办。
            val todo = prefs.getInt(TODO, 0) - dueCount(LINKED_DUE)
            return DeskCounts(todo.coerceAtLeast(0), dueCount(DUE))
        }
    }
}
