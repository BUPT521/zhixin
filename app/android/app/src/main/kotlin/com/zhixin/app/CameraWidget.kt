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

        // 快捷方式按 ID 留在系统里，应用升级不会自动刷新标签；旧版本装过的
        // resume 标签要在这次升级时改掉，所以按 ID 比对，只补缺失和改文案不一致的。
        fun shortcuts(context: Context) {
            val manager = context.getSystemService(ShortcutManager::class.java)
            val labels = linkedMapOf("resume" to "最近讨论", "new" to "新建讨论", "camera" to "拍题")
            val existing = manager.dynamicShortcuts.associateBy { it.id }
            fun shortcut(key: String, label: String) =
                ShortcutInfo.Builder(context, key)
                    .setShortLabel(label)
                    .setIcon(Icon.createWithResource(context, R.mipmap.ic_launcher))
                    .setIntent(intent(context, key))
                    .build()
            val additions = labels.filterKeys { it !in existing }
            if (additions.isNotEmpty()) {
                manager.addDynamicShortcuts(
                    additions.entries.take(manager.maxShortcutCountPerActivity)
                        .map { (key, label) -> shortcut(key, label) },
                )
            }
            val renamed = labels.filterKeys { it in existing }
                .filter { (key, label) -> existing[key]?.shortLabel?.toString() != label }
            if (renamed.isNotEmpty()) {
                manager.updateShortcuts(renamed.map { (key, label) -> shortcut(key, label) })
            }
        }
    }
}

// 2×1 拍题卡片：按下后由应用打开相机，图片与讨论都留在应用内。
class CameraWidget : ActionWidget(
    R.layout.camera_widget,
    mapOf(R.id.widget_primary_action to "camera"),
)
