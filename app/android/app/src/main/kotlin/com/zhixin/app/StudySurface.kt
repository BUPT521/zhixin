package com.zhixin.app

import android.Manifest
import android.app.AlertDialog
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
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
    private var phase = Answer.PREPARING
    private var startedAt = 0L
    private val handler = Handler(Looper.getMainLooper())
    private val refresh = Runnable {
        if (!visible() || !publish()) clear()
    }
    private var permissionResult: MethodChannel.Result? = null
    private val permission = activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        val result = permissionResult
        permissionResult = null
        if (!it) clear()
        result?.success(if (it) publish() else false)
    }

    private fun explainPermission(
        title: String,
        message: String,
        alternative: String,
        onAlternative: () -> Unit,
        onCancel: () -> Unit = onAlternative,
        onContinue: () -> Unit,
    ) {
        if (activity.isFinishing || activity.isDestroyed) return onCancel()
        val theme = if (activity.resources.configuration.isNightModeActive) {
            android.R.style.Theme_DeviceDefault_Dialog_Alert
        } else {
            android.R.style.Theme_DeviceDefault_Light_Dialog_Alert
        }
        AlertDialog.Builder(activity, theme)
            .setTitle(title)
            .setMessage(message)
            .setNegativeButton(alternative) { _, _ -> onAlternative() }
            .setPositiveButton("继续申请") { _, _ -> onContinue() }
            .setOnCancelListener { onCancel() }
            .show()
    }

    fun attach(messenger: BinaryMessenger) {
        runCatching { ActionWidget.shortcuts(activity) }
        clear()
        clearSync()
        channel = MethodChannel(messenger, "com.zhixin.app/study").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "cameraSettings" -> {
                        val details = Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", activity.packageName, null),
                        )
                        result.success(runCatching { activity.startActivity(details) }.isSuccess)
                    }
                    "prepareCamera" -> {
                        if (activity.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                            result.success("camera")
                        } else if (call.arguments == true) {
                            // 从后台或相册返回时只检查授权，不能再次申请。
                            result.success(null)
                        } else {
                            explainPermission(
                                "允许知新使用相机？",
                                "知新用相机拍摄题目或作答，拍完可以框选需要的部分。即使不允许，也可以从相册选择图片。",
                                "从相册选择",
                                onAlternative = { result.success("gallery") },
                                onCancel = { result.success(null) },
                            ) { result.success("camera") }
                        }
                    }
                    "syncProgress" -> {
                        publishSync(call.argument<String>("label") ?: "", call.argument<Int>("percent"))
                        result.success(null)
                    }
                    "clearSync" -> {
                        clearSync()
                        result.success(null)
                    }
                    "take" -> result.success(pending.also { pending = null })
                    "desk" -> {
                        DeskCounts.save(
                            activity,
                            call.argument<Number>("todo")?.toInt() ?: 0,
                            call.argument<List<Number>>("due").orEmpty().map { it.toLong() },
                            call.argument<List<Number>>("linkedDue").orEmpty().map { it.toLong() },
                        )
                        result.success(null)
                    }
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
                    "notificationStatus" -> {
                        val manager = notifications
                        val enabled = runCatching { manager.areNotificationsEnabled() }.getOrDefault(false)
                        val channelBlocked = runCatching {
                            manager.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE
                        }.getOrDefault(false)
                        val asked = Build.VERSION.SDK_INT < 33 ||
                            activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                                .getBoolean(ASKED_PERMISSION, false)
                        val supportsPromotion = Build.VERSION.SDK_INT >= 36
                        val canPromote = supportsPromotion &&
                            runCatching { manager.canPostPromotedNotifications() }.getOrDefault(false)
                        result.success(
                            mapOf(
                                "enabled" to enabled,
                                "channelBlocked" to channelBlocked,
                                "asked" to asked,
                                "supportsPromotion" to supportsPromotion,
                                "canPromote" to canPromote,
                            ),
                        )
                    }
                    "phase" -> {
                        val next = Answer.fromPhase(call.argument<String>("phase"))
                        if (tracking != null && tracking == call.argument<String>("token") && phase != next) {
                            phase = next
                            // 等待权限时只保留最新阶段，用户划掉通知后不再发出。
                            if (permissionResult == null && !handler.hasCallbacks(refresh)) {
                                // 短时间内连续读资料和请求模型时，只显示最后一个阶段。
                                handler.postDelayed(refresh, 350L)
                            }
                        }
                        result.success(null)
                    }
                    "finish" -> {
                        handler.removeCallbacks(refresh)
                        // 用户已经划掉提示时，不再另外发送完成通知。
                        val posted = visible() && publish(if (call.arguments == true) Answer.COMPLETE else Answer.INCOMPLETE)
                        if (!posted) clear()
                        result.success(posted)
                    }
                    "track" -> {
                        if (permissionResult != null) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        clear()
                        tracking = call.argument<String>("token")
                        phase = Answer.fromPhase(call.argument<String>("phase"))
                        startedAt = System.currentTimeMillis() - (call.argument<Number>("elapsedMs")?.toLong() ?: 0L)
                        if (Build.VERSION.SDK_INT >= 33 &&
                            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                        ) {
                            val prefs = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                            if (prefs.getBoolean(ASKED_PERMISSION, false)) {
                                clear()
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            permissionResult = result
                            fun skip() {
                                permissionResult = null
                                clear()
                                result.success(false)
                            }
                            explainPermission(
                                "允许知新发送通知？",
                                "你可以在通知栏查看回答和云同步进度。不允许也能正常提问和同步，回答可在对话中查看，同步进度可在“我的”中查看。",
                                "暂不开启",
                                onAlternative = {
                                    prefs.edit().putBoolean(ASKED_PERMISSION, true).apply()
                                    skip()
                                },
                            ) {
                                try {
                                    permission.launch(Manifest.permission.POST_NOTIFICATIONS)
                                    prefs.edit().putBoolean(ASKED_PERMISSION, true).apply()
                                } catch (_: IllegalStateException) {
                                    skip()
                                }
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

    fun accept(intent: Intent?, fromNewIntent: Boolean) {
        val action = intent?.action ?: return
        if (!action.startsWith(ActionWidget.PREFIX) ||
            (!fromNewIntent && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0)
        ) return
        val key = action.removePrefix(ActionWidget.PREFIX)
        if (key !in setOf("resume", "new", "recent", "next", "review", "camera") &&
            !key.matches(Regex("live-[0-9a-f]{32}"))
        ) return
        pending = key
        channel?.invokeMethod("ready", null)
    }

    private fun visible() =
        runCatching { notifications.activeNotifications.any { it.id == ID } }.getOrDefault(false)

    // 胶囊里只显示图标与 shortText，标题与短文本都带上“知新”；短文本控制在五个字，
    // 避免被系统截断。
    private enum class Answer(
        val title: String, val shortText: String? = null, val hint: String = "点按返回讨论",
    ) {
        PREPARING("知新正在准备回答", "知新准备中"),
        THINKING("知新正在思考", "知新思考中"),
        READING("知新正在查阅资料", "知新查阅中"),
        WRITING("知新正在撰写回答", "知新撰写中"),
        COMPLETE("知新已生成回答", hint = "点按查看回答"),
        INCOMPLETE("知新未完整生成回答", hint = "点按查看讨论记录");

        companion object {
            fun fromPhase(value: String?) = when (value) {
                "thinking" -> THINKING
                "reading" -> READING
                "writing" -> WRITING
                else -> PREPARING
            }
        }
    }

    // 回答进度通知默认启用，系统决定是否提升为实时更新。
    private fun publish(state: Answer = phase): Boolean {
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
            val ongoing = state.shortText != null
            val promote = ongoing && importance > NotificationManager.IMPORTANCE_MIN && Build.VERSION.SDK_INT >= 36 &&
                runCatching { manager.canPostPromotedNotifications() }.getOrDefault(false)
            val notification = NotificationCompat.Builder(activity, CHANNEL)
                .setSmallIcon(R.drawable.ic_notification_mark)
                // 展开的卡片右侧显示彩色应用图标；系统对实时更新不接受自定义布局。
                .setLargeIcon(Icon.createWithResource(activity, R.mipmap.ic_launcher))
                .setColor(when (state) {
                    Answer.COMPLETE -> activity.getColor(R.color.widget_primary_moss)
                    Answer.INCOMPLETE -> activity.getColor(R.color.widget_primary_orange)
                    else -> WidgetTheme.primaryColor(activity)
                })
                .setContentTitle(state.title)
                .setContentText(state.hint)
                .apply {
                    if (ongoing) {
                        setShortCriticalText(state.shortText)
                        setWhen(startedAt)
                        setUsesChronometer(true)
                        setProgress(0, 0, true)
                    }
                }
                .setContentIntent(ActionWidget.pending(activity, token))
                .setOngoing(ongoing)
                .setAutoCancel(!ongoing)
                .setShowWhen(ongoing)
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

    private var syncPosted = false

    // 同步只使用已有的通知权限，不在登录时弹窗，也不替换回答的进度卡片。
    private fun publishSync(label: String, percent: Int?) {
        runCatching {
            val manager = notifications
            if (!manager.areNotificationsEnabled()) return
            if (syncPosted && manager.activeNotifications.none { it.id == SYNC_ID }) return
            if (!syncPosted) {
                manager.createNotificationChannel(
                    NotificationChannel(SYNC_CHANNEL, "云同步进度", NotificationManager.IMPORTANCE_LOW).apply {
                        setSound(null, null)
                        setShowBadge(false)
                    },
                )
            }
            if (manager.getNotificationChannel(SYNC_CHANNEL).importance == NotificationManager.IMPORTANCE_NONE) return
            val open = PendingIntent.getActivity(
                activity, SYNC_ID, Intent(activity, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
            )
            val notification = NotificationCompat.Builder(activity, SYNC_CHANNEL)
                .setSmallIcon(R.drawable.ic_notification_mark)
                .setContentTitle("知新正在同步")
                .setContentText(label)
                .setStyle(NotificationCompat.BigTextStyle().bigText(label))
                .setProgress(100, percent ?: 0, percent == null)
                .setContentIntent(open)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setOngoing(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setTimeoutAfter(300_000)
                .build()
            manager.notify(SYNC_ID, notification)
            syncPosted = true
        }
    }

    private fun clearSync() {
        syncPosted = false
        runCatching { notifications.cancel(SYNC_ID) }
    }

    private fun clear() {
        handler.removeCallbacks(refresh)
        tracking = null
        runCatching { notifications.cancel(ID) }
    }

    private companion object {
        const val CHANNEL = "study_generation"
        const val ID = 2071
        const val SYNC_CHANNEL = TransferService.CHANNEL
        const val SYNC_ID = TransferService.NOTICE_ID
        const val PREFS = "study_surface"
        const val ASKED_PERMISSION = "asked_notification_permission"
    }
}
