package com.zhixin.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.widget.RemoteViews

// 桌面不缓存账号、讨论编号或正文；只保留当前空间的到期总数。
// 点击后由应用核对空间与身份，失效的动作不启动计时也不打开页面。
abstract class StudyActionWidget(
    private val layout: Int,
    private val actions: Map<Int, String>,
) : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val views = RemoteViews(context.packageName, layout)
        for ((view, action) in actions) {
            views.setOnClickPendingIntent(view, StudyWidget.pending(context, action))
        }
        WidgetTheme.apply(context, views)
        manager.updateAppWidget(ids, views)
    }
}

class CameraWidget : StudyActionWidget(
    R.layout.camera_widget,
    mapOf(R.id.widget_primary_action to "camera"),
)

class StudyWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val views = RemoteViews(context.packageName, R.layout.study_widget)
        val due = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getInt(KEY_DUE, 0)
        views.setTextViewText(R.id.widget_due_text, "待复习 $due 道")
        views.setOnClickPendingIntent(R.id.widget_due_count, StudyWidget.pending(context, "review"))
        views.setOnClickPendingIntent(
            R.id.widget_primary_action,
            StudyWidget.pending(context, "focus"),
        )
        WidgetTheme.apply(context, views)
        manager.updateAppWidget(ids, views)
    }

    companion object {
        const val PREFIX = "com.zhixin.app.study."
        const val PREFS = "study_widget"
        const val KEY_DUE = "due_count"

        private fun intent(context: Context, action: String) =
            Intent(context, MainActivity::class.java).setAction(PREFIX + action)

        fun pending(context: Context, action: String): PendingIntent =
            PendingIntent.getActivity(context, 0, intent(context, action), PendingIntent.FLAG_IMMUTABLE)

        /// 到期数或空间变化后刷新所有已放置的 4×2 小组件。
        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            val ids = manager.getAppWidgetIds(ComponentName(context, StudyWidget::class.java))
            if (ids.isNotEmpty()) StudyWidget().onUpdate(context, manager, ids)
        }

        fun shortcuts(context: Context) {
            val manager = context.getSystemService(ShortcutManager::class.java)
            val labels = mapOf("resume" to "继续上次学习", "new" to "新建讨论", "camera" to "拍题")
            if (manager.dynamicShortcuts.map { it.id }.containsAll(labels.keys)) return
            manager.addDynamicShortcuts(labels.entries.take(manager.maxShortcutCountPerActivity).map { (key, label) ->
                ShortcutInfo.Builder(context, key)
                    .setShortLabel(label)
                    .setIcon(Icon.createWithResource(context, R.mipmap.ic_launcher))
                    .setIntent(intent(context, key))
                    .build()
            })
        }
    }
}
