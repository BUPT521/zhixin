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

// 桌面卡片不缓存账号、讨论编号或正文；只交给应用一个动作，由应用核对身份后打开页面。
abstract class ActionWidget(
    private val layout: Int,
    private val actions: Map<Int, String>,
) : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val views = RemoteViews(context.packageName, layout)
        for ((view, action) in actions) {
            views.setOnClickPendingIntent(view, ActionWidget.pending(context, action))
        }
        WidgetTheme.apply(context, views)
        manager.updateAppWidget(ids, views)
    }

    companion object {
        const val PREFIX = "com.zhixin.app.study."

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

// 2×1 拍题卡片：按下后由应用打开相机，图片与讨论都留在应用内。
class CameraWidget : ActionWidget(
    R.layout.camera_widget,
    mapOf(R.id.widget_primary_action to "camera"),
)
