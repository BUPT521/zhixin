package com.zhixin.app

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.res.Configuration
import android.widget.RemoteViews
import java.io.File

// 桌面卡片跟随应用里选的主题色：应用把主题色名称写在 files/theme_accent，
// 卡片每次更新时读一次，按名称换主按钮的底色。
internal object WidgetTheme {
    private const val ACCENT_FILE = "theme_accent"
    private const val PREFS = "study_widget_theme"

    fun apply(context: Context, views: RemoteViews) {
        views.setInt(R.id.widget_primary_action, "setBackgroundResource", accent(context).pill)
    }

    // 应用切到后台时调用：主题色或深浅色变了才刷新已经放到桌面上的卡片。
    fun refreshIfChanged(context: Context) {
        val state = "${accent(context)}|${night(context)}"
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.getString("state", null) == state) return
        val manager = AppWidgetManager.getInstance(context) ?: return
        for (provider in listOf(StudyWidget(), CameraWidget())) {
            val ids = manager.getAppWidgetIds(ComponentName(context, provider.javaClass))
            if (ids.isNotEmpty()) provider.onUpdate(context, manager, ids)
        }
        prefs.edit().putString("state", state).apply()
    }

    private enum class Accent(val pill: Int, val color: Int) {
        BLUE(R.drawable.study_primary, R.color.widget_primary_blue),
        MOSS(R.drawable.study_primary_moss, R.color.widget_primary_moss),
        VIOLET(R.drawable.study_primary_violet, R.color.widget_primary_violet),
        ROSE(R.drawable.study_primary_rose, R.color.widget_primary_rose),
        ORANGE(R.drawable.study_primary_orange, R.color.widget_primary_orange),
        GRAPHITE(R.drawable.study_primary_graphite, R.color.widget_primary_graphite),
    }

    fun primaryColor(context: Context): Int = context.getColor(accent(context).color)

    private fun accent(context: Context): Accent {
        val raw = runCatching { File(context.filesDir, ACCENT_FILE).readText().trim() }.getOrNull()
        return Accent.entries.firstOrNull { it.name.lowercase() == raw } ?: Accent.BLUE
    }

    private fun night(context: Context): Boolean =
        (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
}
