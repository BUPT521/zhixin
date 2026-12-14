package com.zhixin.app

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.widget.RemoteViews
import java.io.File

// 桌面卡片跟随应用里选的主题色：应用把主题色名称写在 files/theme_accent，
// 卡片每次更新时读一次，按名称换主按钮的底色与文字颜色。
internal object WidgetTheme {
    private const val ACCENT_FILE = "theme_accent"
    private const val PREFS = "study_widget_theme"

    fun apply(context: Context, views: RemoteViews) {
        val accent = accent(context)
        views.setInt(R.id.resume_study, "setBackgroundResource", pill(accent))
        views.setTextColor(R.id.resume_study, onPill(accent, night(context)))
    }

    // 应用切到后台时调用：主题色或深浅色变了才刷新已经放到桌面上的卡片。
    fun refreshIfChanged(context: Context) {
        val state = "${accent(context)}|${night(context)}"
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.getString("state", null) == state) return
        prefs.edit().putString("state", state).apply()
        val manager = AppWidgetManager.getInstance(context) ?: return
        val ids = manager.getAppWidgetIds(ComponentName(context, StudyWidget::class.java))
        if (ids.isEmpty()) return
        val views = StudyWidget.build(context) ?: return
        manager.updateAppWidget(ids, views)
    }

    private fun accent(context: Context): String {
        val raw = runCatching { File(context.filesDir, ACCENT_FILE).readText().trim() }.getOrDefault("")
        return if (raw in setOf("blue", "moss", "violet", "rose", "orange", "graphite")) raw else "blue"
    }

    private fun night(context: Context): Boolean =
        (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES

    private fun pill(accent: String): Int =
        when (accent) {
            "moss" -> R.drawable.study_primary_moss
            "violet" -> R.drawable.study_primary_violet
            "rose" -> R.drawable.study_primary_rose
            "orange" -> R.drawable.study_primary_orange
            "graphite" -> R.drawable.study_primary_graphite
            else -> R.drawable.study_primary
        }

    // 深色下的苔绿、紫、玫红、橙与石墨是浅底，压深色文字；深色蓝仍是深底，压白字。
    private fun onPill(accent: String, night: Boolean): Int =
        if (!night || accent == "blue") Color.WHITE else Color.parseColor("#111111")
}
