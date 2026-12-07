package com.zhixin.app

import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcelable
import android.provider.DocumentsContract
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlin.concurrent.thread

class MainActivity : FlutterFragmentActivity() {
    private data class PendingExport(val source: File, val result: MethodChannel.Result)

    private var pendingExport: PendingExport? = null
    private var shareChannel: MethodChannel? = null
    private var pendingShare: Map<String, Any?>? = null
    private var extractingInitialShare = false
    private var pendingTakeResult: MethodChannel.Result? = null

    // 保存位置选择器改用 Activity Result API：旧的 startActivityForResult
    // 从 API 30 起已弃用，只有 ComponentActivity 才能注册这个回调。
    private val createDocument =
        registerForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { uri ->
            val export = pendingExport ?: return@registerForActivityResult
            pendingExport = null
            if (uri == null) {
                export.result.success(null)
            } else {
                copyExport(export, uri)
            }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT),
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
        }
        super.onCreate(savedInstanceState)
        handleShareIntent(intent, fromNewIntent = false)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        requestPreferredRefreshRate()
    }

    // 请求同分辨率下的最高显示刷新率，避免部分高刷机型把 Flutter 窗口锁在 60Hz。
    private fun requestPreferredRefreshRate() {
        runCatching {
            val currentDisplay = display ?: return
            val currentMode = currentDisplay.mode
            val bestMode =
                currentDisplay.supportedModes
                    .filter {
                        it.physicalWidth == currentMode.physicalWidth &&
                            it.physicalHeight == currentMode.physicalHeight
                    }
                    .maxByOrNull { it.refreshRate }
                    ?: return
            if (bestMode.modeId != currentMode.modeId && bestMode.refreshRate > currentMode.refreshRate) {
                val params = window.attributes
                params.preferredDisplayModeId = bestMode.modeId
                window.attributes = params
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShareIntent(intent, fromNewIntent = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.zhixin.app/data_package")
            .setMethodCallHandler { call, result ->
                if (call.method != "save") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                val fileName = call.argument<String>("fileName")
                if (path == null || fileName.isNullOrBlank()) {
                    result.error("invalid_export", "缺少数据包路径或文件名", null)
                    return@setMethodCallHandler
                }
                if (pendingExport != null) {
                    result.error("export_busy", "已有数据包正在导出", null)
                    return@setMethodCallHandler
                }
                pendingExport = PendingExport(File(path), result)
                try {
                    createDocument.launch(fileName)
                } catch (error: Exception) {
                    pendingExport = null
                    result.error("export_picker_failed", "无法打开保存位置选择器", null)
                }
            }

        shareChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.zhixin.app/share_intake").apply {
                setMethodCallHandler { call, result ->
                    if (call.method != "takeInitialShare") {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                    val ready = pendingShare
                    if (ready != null) {
                        pendingShare = null
                        result.success(ready)
                    } else if (extractingInitialShare) {
                        pendingTakeResult?.success(null)
                        pendingTakeResult = result
                    } else {
                        result.success(null)
                    }
                }
            }
    }

    private fun handleShareIntent(intent: Intent?, fromNewIntent: Boolean) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim()?.takeIf { it.isNotEmpty() }
        val uris = collectSharedImageUris(intent, action)
        if (text == null && uris.isEmpty()) return

        if (uris.isEmpty()) {
            deliverSharePayload(mapOf("text" to text, "imagePaths" to emptyList<String>()), fromNewIntent)
            return
        }

        if (!fromNewIntent) {
            extractingInitialShare = true
        }
        val resolver = applicationContext.contentResolver
        val cacheRoot = File(cacheDir, "share-intake")
        thread(name = "zhixin-share-intake") {
            val copied =
                runCatching {
                    if (!cacheRoot.exists()) cacheRoot.mkdirs()
                    uris.take(2).mapNotNull { uri -> copySharedImage(resolver, cacheRoot, uri) }
                }.getOrDefault(emptyList())
            val payload =
                if (text == null && copied.isEmpty()) {
                    null
                } else {
                    mapOf("text" to text, "imagePaths" to copied)
                }
            runOnUiThread {
                if (!fromNewIntent) {
                    extractingInitialShare = false
                }
                if (payload != null) {
                    deliverSharePayload(payload, fromNewIntent)
                } else {
                    pendingTakeResult?.let { waiting ->
                        pendingTakeResult = null
                        waiting.success(null)
                    }
                }
            }
        }
    }

    private fun deliverSharePayload(payload: Map<String, Any?>, fromNewIntent: Boolean) {
        val waiting = pendingTakeResult
        if (waiting != null) {
            pendingTakeResult = null
            waiting.success(payload)
            return
        }
        if (fromNewIntent && shareChannel != null) {
            shareChannel?.invokeMethod("onShare", payload)
            return
        }
        pendingShare = payload
    }

    private fun collectSharedImageUris(intent: Intent, action: String): List<Uri> {
        val type = intent.type.orEmpty()
        if (type.isNotEmpty() && !type.startsWith("image/")) return emptyList()
        return when (action) {
            Intent.ACTION_SEND -> listOfNotNull(extraParcelable(intent, Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE -> extraParcelableArrayList(intent, Intent.EXTRA_STREAM, Uri::class.java)
            else -> emptyList()
        }
    }

    private fun copySharedImage(
        resolver: android.content.ContentResolver,
        cacheRoot: File,
        uri: Uri,
    ): String? {
        val ext =
            when (resolver.getType(uri)?.lowercase()) {
                "image/png" -> ".png"
                "image/webp" -> ".webp"
                else -> ".jpg"
            }
        val target = File(cacheRoot, "share-${UUID.randomUUID()}$ext")
        return runCatching {
            resolver.openInputStream(uri)?.use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            } ?: return null
            target.absolutePath
        }.onFailure {
            target.delete()
        }.getOrNull()
    }

    @Suppress("DEPRECATION")
    private fun <T : Parcelable> extraParcelable(intent: Intent, key: String, clazz: Class<T>): T? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(key, clazz)
        } else {
            intent.getParcelableExtra(key) as? T
        }

    @Suppress("DEPRECATION")
    private fun <T : Parcelable> extraParcelableArrayList(intent: Intent, key: String, clazz: Class<T>): List<T> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(key, clazz).orEmpty()
        } else {
            intent.getParcelableArrayListExtra<T>(key).orEmpty()
        }

    // 在后台线程把 zip 流式写进用户选定的位置；大包不整段读进内存。
    private fun copyExport(export: PendingExport, uri: Uri) {
        val resolver = applicationContext.contentResolver
        thread(name = "zhixin-data-export") {
            val copy =
                runCatching {
                    export.source.inputStream().use { input ->
                        val output =
                            resolver.openOutputStream(uri) ?: throw IOException("无法打开目标文件")
                        output.use { input.copyTo(it) }
                    }
                }
            if (copy.isFailure) {
                runCatching { DocumentsContract.deleteDocument(resolver, uri) }
            }
            runOnUiThread {
                copy.fold(
                    onSuccess = { export.result.success(uri.toString()) },
                    onFailure = {
                        export.result.error("export_write_failed", "无法写入所选位置", null)
                    },
                )
            }
        }
    }
}
