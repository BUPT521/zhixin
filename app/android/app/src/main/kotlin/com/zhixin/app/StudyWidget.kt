package com.zhixin.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.widget.RemoteViews

// 桌面不缓存账号、讨论编号或正文。点击后由当前空间重新查询。
class StudyWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val views = build(context) ?: return
        manager.updateAppWidget(ids, views)
    }

    companion object {
        const val PREFIX = "com.zhixin.app.study."

        fun build(context: Context): RemoteViews? {
            val views = RemoteViews(context.packageName, R.layout.study_widget)
            for ((view, action) in mapOf(
                R.id.resume_study to "resume",
                R.id.new_discussion to "new",
                R.id.recent_study to "recent",
                R.id.next_study to "next",
            )) {
                views.setOnClickPendingIntent(view, pending(context, action))
            }
            WidgetTheme.apply(context, views)
            return views
        }

        private fun intent(context: Context, action: String) =
            Intent(context, MainActivity::class.java).setAction(PREFIX + action)

        fun pending(context: Context, action: String): PendingIntent =
            PendingIntent.getActivity(context, 0, intent(context, action), PendingIntent.FLAG_IMMUTABLE)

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
