package com.zhixin.app

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class StudySurface(private val activity: MainActivity) {
    private val notifications get() = activity.getSystemService(NotificationManager::class.java)
    private var channel: MethodChannel? = null
    private var pending: String? = null
    private var tracking: String? = null
    private var permissionResult: MethodChannel.Result? = null
    private val permission = activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        val result = permissionResult
        permissionResult = null
        result?.success(if (it) publish() else false)
    }

    fun attach(messenger: BinaryMessenger) {
        runCatching { StudyWidget.shortcuts(activity) }
        clear()
        channel = MethodChannel(messenger, "com.zhixin.app/study").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "take" -> result.success(pending.also { pending = null })
                    "clear" -> {
                        clear()
                        result.success(null)
                    }
                    "settings" -> {
                        val settings = if (notifications.areNotificationsEnabled() &&
                            notifications.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE
                        ) {
                            Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_CHANNEL_ID, CHANNEL)
                        } else {
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        }
                        result.success(runCatching {
                            activity.startActivity(settings.putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName))
                        }.isSuccess)
                    }
                    // 系统是否允许这个应用发实时更新（ColorOS 里是“流体云显示实时活动”）。
                    "canPromote" -> result.success(
                        if (Build.VERSION.SDK_INT >= 36) {
                            runCatching { notifications.canPostPromotedNotifications() }.getOrDefault(false)
                        } else false
                    )
                    "promotionSettings" -> {
                        val opened = if (Build.VERSION.SDK_INT >= 36) {
                            runCatching {
                                activity.startActivity(
                                    Intent(Settings.ACTION_APP_NOTIFICATION_PROMOTION_SETTINGS)
                                        .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                                )
                            }.isSuccess
                        } else false
                        result.success(opened)
                    }
                    "finish" -> {
                        // 用户已经划掉提示时，不再另外发送完成通知。
                        val visible = runCatching { notifications.activeNotifications.any { it.id == ID } }.getOrDefault(false)
                        val posted = visible && publish(if (call.arguments == true) Answer.COMPLETE else Answer.INCOMPLETE)
                        if (!posted) clear()
                        result.success(posted)
                    }
                    "track" -> {
                        if (permissionResult != null) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        clear()
                        tracking = call.arguments as? String
                        if (Build.VERSION.SDK_INT >= 33 &&
                            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                        ) {
                            permissionResult = result
                            try {
                                permission.launch(Manifest.permission.POST_NOTIFICATIONS)
                            } catch (_: IllegalStateException) {
                                permissionResult = null
                                result.success(false)
                            }
                        } else {
                            result.success(publish())
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    fun accept(intent: Intent?) {
        val action = intent?.action ?: return
        if (!action.startsWith(StudyWidget.PREFIX) ||
            intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        ) return
        val key = action.removePrefix(StudyWidget.PREFIX)
        if (key !in setOf("resume", "new", "recent", "next", "camera") &&
            !key.matches(Regex("live-[0-9a-f]{32}"))
        ) return
        pending = key
        channel?.invokeMethod("ready", null)
    }

    private enum class Answer(val icon: Int, val title: String, val hint: String) {
        GENERATING(R.drawable.ic_study, "正在生成回答", "点按返回讨论"),
        COMPLETE(R.drawable.ic_answer_complete, "回答已生成", "点按查看回答"),
        INCOMPLETE(R.drawable.ic_answer_incomplete, "回答未完整生成", "点按查看讨论记录"),
    }

    // 用户每次主动跟踪一项生成任务。系统决定是否提升为实时更新。
    private fun publish(state: Answer = Answer.GENERATING): Boolean {
        val token = tracking ?: return false
        return runCatching {
            val manager = notifications
            if (!manager.areNotificationsEnabled()) return false
            val channel = NotificationChannel(CHANNEL, "本次回答进度", NotificationManager.IMPORTANCE_LOW)
            channel.setSound(null, null)
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
            val importance = manager.getNotificationChannel(CHANNEL).importance
            if (importance == NotificationManager.IMPORTANCE_NONE) return false
            val ongoing = state == Answer.GENERATING
            val promote = ongoing && importance > NotificationManager.IMPORTANCE_MIN && Build.VERSION.SDK_INT >= 36 &&
                runCatching { manager.canPostPromotedNotifications() }.getOrDefault(false)
            val notification = NotificationCompat.Builder(activity, CHANNEL)
                .setSmallIcon(state.icon)
                .setColor(when (state) {
                    Answer.GENERATING -> WidgetTheme.primaryColor(activity)
                    Answer.COMPLETE -> activity.getColor(R.color.widget_primary_moss)
                    Answer.INCOMPLETE -> activity.getColor(R.color.widget_primary_orange)
                })
                .setContentTitle(state.title)
                .setContentText(state.hint)
                .apply {
                    if (ongoing) {
                        setShortCriticalText("生成中")
                        setProgress(0, 0, true)
                    }
                }
                .setContentIntent(StudyWidget.pending(activity, token))
                .setOngoing(ongoing)
                .setAutoCancel(!ongoing)
                .setShowWhen(false)
                .setOnlyAlertOnce(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setRequestPromotedOngoing(promote)
                .setTimeoutAfter(300_000)
                .build()
            try {
                manager.notify(ID, notification)
            } catch (error: SecurityException) {
                if (!promote) throw error
                // 厂商拒绝提升时沿用同一条通知和用户选定的渠道。
                manager.notify(ID, NotificationCompat.Builder(activity, notification)
                    .setRequestPromotedOngoing(false).build())
            }
            true
        }.getOrDefault(false)
    }

    private fun clear() {
        tracking = null
        runCatching { notifications.cancel(ID) }
    }

    private companion object {
        const val CHANNEL = "study_generation"
        const val ID = 2071
    }
}
