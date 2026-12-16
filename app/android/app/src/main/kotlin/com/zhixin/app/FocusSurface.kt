package com.zhixin.app

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 专注计时的常驻通知。
 *
 * 运行中使用系统计时器显示读数，暂停时写静态时长；系统没有授权或没有实现时
 * 返回 false，计时仍在应用内照常进行（通知降级）。通知只由 Dart 侧驱动，
 * 不自己改计时状态，避免两端各算一份时间。
 */
class FocusSurface(private val activity: MainActivity) {
    private val notifications get() = activity.getSystemService(NotificationManager::class.java)
    private var channel: MethodChannel? = null
    private var status: String? = null
    private var elapsedMs = 0L
    private var countdownSeconds: Int? = null
    private var permissionResult: MethodChannel.Result? = null
    private val permission = activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        val result = permissionResult
        permissionResult = null
        result?.success(if (it) publish() else false)
    }

    fun attach(messenger: BinaryMessenger) {
        clear()
        channel = MethodChannel(messenger, "com.zhixin.app/focus").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "sync" -> {
                        if (permissionResult != null) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        status = call.argument<String>("status")
                        elapsedMs = call.argument<Number>("elapsedMs")?.toLong() ?: 0L
                        countdownSeconds = call.argument<Number>("countdownSeconds")?.toInt()
                        if (status == null || status == "idle") {
                            clear()
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        if (Build.VERSION.SDK_INT >= 33 &&
                            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED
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
                    "clear" -> {
                        clear()
                        result.success(null)
                    }
                    "canPromote" -> result.success(
                        if (Build.VERSION.SDK_INT >= 36) {
                            runCatching { notifications.canPostPromotedNotifications() }.getOrDefault(false)
                        } else false
                    )
                    "settings" -> {
                        val opened = runCatching {
                            activity.startActivity(
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                    .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                            )
                        }.isSuccess
                        result.success(opened)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun publish(): Boolean {
        val current = status ?: return false
        return runCatching {
            val manager = notifications
            if (!manager.areNotificationsEnabled()) return false
            val channel = NotificationChannel(CHANNEL, "专注计时", NotificationManager.IMPORTANCE_LOW)
            channel.setSound(null, null)
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
            if (manager.getNotificationChannel(CHANNEL).importance == NotificationManager.IMPORTANCE_NONE) return false
            val running = current == "running"
            val promote = running && Build.VERSION.SDK_INT >= 36 &&
                runCatching { manager.canPostPromotedNotifications() }.getOrDefault(false)
            val builder = NotificationCompat.Builder(activity, CHANNEL)
                .setSmallIcon(R.drawable.ic_study)
                .setColor(WidgetTheme.primaryColor(activity))
                .setContentTitle(if (running) "正在专注" else "专注已暂停")
                .setContentIntent(openIntent())
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setRequestPromotedOngoing(promote)
            if (running) {
                builder.setWhen(System.currentTimeMillis() - elapsedMs)
                    .setUsesChronometer(true)
                    .setShowWhen(true)
                val target = countdownSeconds
                if (target != null) {
                    builder.setShortCriticalText(clock(target * 1000L - elapsedMs))
                    builder.setProgress(target * 1000, elapsedMs.toInt().coerceIn(0, target * 1000), false)
                } else {
                    builder.setShortCriticalText(clock(elapsedMs))
                }
            } else {
                builder.setShowWhen(false).setContentText("已暂停 · ${clock(elapsedMs)}")
            }
            try {
                manager.notify(ID, builder.build())
            } catch (error: SecurityException) {
                if (!promote) throw error
                // 厂商拒绝提升时沿用同一条通知，不让计时因此没有提示。
                manager.notify(ID, builder.setRequestPromotedOngoing(false).build())
            }
            true
        }.getOrDefault(false)
    }

    private fun clock(millis: Long): String {
        val total = (millis / 1000).coerceAtLeast(0)
        val hours = total / 3600
        val minutes = (total % 3600) / 60
        val seconds = total % 60
        return if (hours > 0) {
            "%d:%02d:%02d".format(hours, minutes, seconds)
        } else {
            "%02d:%02d".format(minutes, seconds)
        }
    }

    private fun openIntent(): PendingIntent {
        val intent = Intent(activity, MainActivity::class.java)
            .setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(
            activity,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun clear() {
        status = null
        runCatching { notifications.cancel(ID) }
    }

    private companion object {
        const val CHANNEL = "focus_timer"
        const val ID = 2072
    }
}
