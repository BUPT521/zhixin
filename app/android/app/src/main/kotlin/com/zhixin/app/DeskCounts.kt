package com.zhixin.app

import android.content.Context

// 桌面卡片显示的计数。应用写入待办数与复习到期时刻，卡片每次更新时按当前时间数出
// 已经到期的题，应用没有打开时数字也会随时间变化。
internal class DeskCounts(val todo: Int, val due: Int) {
    companion object {
        private const val PREFS = "widget_counts"
        private const val TODO = "todo"
        private const val DUE = "due"
        // 旧计数包含有对应待办的复习日期，等应用重新核对后再展示。
        private const val OLD_LINKED_DUE = "linkedDue"

        fun save(context: Context, todo: Int, due: List<Long>) {
            val text = due.joinToString(",")
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            if (!prefs.contains(OLD_LINKED_DUE) && prefs.getInt(TODO, -1) == todo &&
                prefs.getString(DUE, null) == text) return
            prefs.edit().remove(OLD_LINKED_DUE).putInt(TODO, todo).putString(DUE, text).apply()
            ActionWidget.refreshAll(context)
        }

        // 应用还没有写过计数时返回空。
        fun load(context: Context): DeskCounts? {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            if (!prefs.contains(TODO) || prefs.contains(OLD_LINKED_DUE)) return null
            val now = System.currentTimeMillis()
            val due = prefs.getString(DUE, "").orEmpty().split(",")
                .count { value -> value.toLongOrNull()?.let { it <= now } == true }
            return DeskCounts(prefs.getInt(TODO, 0).coerceAtLeast(0), due)
        }
    }
}
