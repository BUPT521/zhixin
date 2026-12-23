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
import android.view.View
import android.widget.RemoteViews

// 桌面卡片不缓存账号、讨论编号或正文，只有数量与到期时刻；按下时只交给应用一个动作，由应用核对身份后打开页面。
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
        bind(context, views)
        manager.updateAppWidget(ids, views)
    }

    // 需要显示数字的卡片在这里填内容。
    protected open fun bind(context: Context, views: RemoteViews) = Unit

    companion object {
        const val PREFIX = "com.zhixin.app.study."

        // 主题色、深浅色或计数变化之后，刷新已经放到桌面上的全部卡片。
        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            for (widget in listOf(CameraWidget(), AskWidget(), TodayWidget(), QuickWidget())) {
                val ids = manager.getAppWidgetIds(ComponentName(context, widget.javaClass))
                if (ids.isNotEmpty()) widget.onUpdate(context, manager, ids)
            }
        }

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

// 4×1 提问条：左侧新建讨论，右侧拍题。
class AskWidget : ActionWidget(
    R.layout.ask_widget,
    mapOf(R.id.widget_ask to "new", R.id.widget_primary_action to "camera"),
)

// 2×2 今日卡片：先显示到期的复习题，没有时显示待办，都没有时可以直接提问。
class TodayWidget : ActionWidget(R.layout.today_widget, emptyMap()) {
    override fun bind(context: Context, views: RemoteViews) {
        val counts = DeskCounts.load(context)
        val due = counts?.due ?: 0
        val todo = counts?.todo ?: 0
        val number = if (due > 0) due else todo
        val (label, button) = when {
            counts == null -> "打开知新后显示" to "打开知新"
            due > 0 && todo > 0 -> "道题待复习，另有 $todo 项待办" to "开始复习"
            due > 0 -> "道题待复习" to "开始复习"
            todo > 0 -> "项待办" to "去完成"
            else -> "今天都做完了" to "问个问题"
        }
        views.setTextViewText(R.id.widget_count, if (number > 99) "99+" else "$number")
        views.setViewVisibility(R.id.widget_count, if (number > 0) View.VISIBLE else View.GONE)
        views.setTextViewText(R.id.widget_label, label)
        views.setTextViewText(R.id.widget_primary_action, button)
        val action = when {
            due > 0 -> "review"
            counts != null && number == 0 -> "new"
            else -> "next"
        }
        views.setOnClickPendingIntent(android.R.id.background, ActionWidget.pending(context, action))
        views.setOnClickPendingIntent(R.id.widget_primary_action, ActionWidget.pending(context, action))
    }
}

// 4×2 快捷入口：拍题、新讨论、最近讨论与接下来，顶部写待复习与待办数。
class QuickWidget : ActionWidget(
    R.layout.quick_widget,
    mapOf(
        R.id.widget_primary_action to "camera",
        R.id.widget_new to "new",
        R.id.widget_recent to "recent",
        R.id.widget_next to "next",
    ),
) {
    override fun bind(context: Context, views: RemoteViews) {
        val counts = DeskCounts.load(context)
        val parts = listOfNotNull(
            counts?.due?.takeIf { it > 0 }?.let { "$it 道待复习" },
            counts?.todo?.takeIf { it > 0 }?.let { "$it 项待办" },
        )
        val text = if (counts != null && parts.isEmpty()) "今天都做完了" else parts.joinToString(" · ")
        views.setTextViewText(R.id.widget_label, text)
    }
}
