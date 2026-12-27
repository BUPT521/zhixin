package com.zhixin.app

import android.app.KeyguardManager
import android.content.ClipData
import android.content.ContentResolver
import android.content.Intent
import android.graphics.Color
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcelable
import android.os.PowerManager
import android.os.SystemClock
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.view.DragAndDropPermissions
import android.view.DragEvent
import android.view.View
import android.view.ViewGroup
import android.widget.Toast
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlin.concurrent.thread

class MainActivity : FlutterFragmentActivity() {
    private val voiceInput = VoiceInput(this)
    private val studySurface = StudySurface(this)
    private data class PendingExport(val source: File, val result: MethodChannel.Result)

    private data class UriMetadata(val displayName: String?, val sizeBytes: Long?)

    private sealed class IncomingKind {
        data object Image : IncomingKind()
        data object Docx : IncomingKind()
        data object Pdf : IncomingKind()
        data object Pptx : IncomingKind()
        data class TextDoc(val preferredExtension: String) : IncomingKind()
        data object Unsupported : IncomingKind()
    }

    private sealed class CopyResult {
        data class Success(val path: String) : CopyResult()
        data class Failure(val code: String, val message: String) : CopyResult()
    }

    private class FileSizeExceededException : IOException()

    private var pendingExport: PendingExport? = null
    private var shareChannel: MethodChannel? = null
    private var pendingShare: Map<String, Any?>? = null
    private var extractingInitialShare = false
    private var pendingTakeResult: MethodChannel.Result? = null
    private var dartIntakeAttached = false
    private var currentIntentHandled = false
    private var dragListenerTarget: View? = null
    private var lastDropSignature: String? = null
    private var lastDropUptimeMs: Long = 0L

    companion object {
        private const val SHARE_CHANNEL = "com.zhixin.app/share_intake"
        private const val SYSTEM_SHARE_CHANNEL = "com.zhixin.app/system_share"
        private const val SHARE_CACHE_DIR = "share-intake"
        private const val EXTRA_SHARE_HANDLED = "com.zhixin.app.SHARE_HANDLED"
        private const val STATE_SHARE_HANDLED = "com.zhixin.app.STATE_SHARE_HANDLED"

        private const val DOCX_MIME =
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        private const val PPTX_MIME = "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        private const val PDF_MIME = "application/pdf"
        private val TEXT_MIMES = setOf("text/plain", "text/markdown", "text/x-markdown")
        private val IMAGE_EXTENSIONS = setOf("jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "heif")

        private const val MAX_SHARE_IMAGES = 2
        private const val MAX_DOCX_BYTES = 16L * 1024L * 1024L
        private const val MAX_PDF_BYTES = 512L * 1024L * 1024L
        private const val MAX_TEXT_BYTES = 4L * 1024L * 1024L
        private const val MAX_IMAGE_BYTES = 32L * 1024L * 1024L
        private const val STALE_CACHE_MILLIS = 24L * 60L * 60L * 1000L
        private const val DROP_DEDUP_WINDOW_MS = 800L
    }

    // 保存位置选择器改用 Activity Result API：旧的 startActivityForResult
    // 从 API 30 起已弃用，只有 ComponentActivity 才能注册这个回调。
    private val createDocument =
        registerForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { uri ->
            val export = pendingExport
            if (export == null) {
                // 选择位置期间活动重建，先前的引擎与授权上下文已经失效。
                if (uri != null) {
                    Toast.makeText(this, "保存已中断，请回到原空间重新导出", Toast.LENGTH_LONG).show()
                }
                return@registerForActivityResult
            }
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
        pruneStaleShareCache()
        attachDragListenerIfNeeded()
        val restoredHandled = savedInstanceState?.getBoolean(STATE_SHARE_HANDLED, false) ?: false
        // 学习动作按一次性的 pending 消费，与分享是否已经处理过无关；恢复出来的
        // 旧动作由 StudySurface 按“来自历史记录”标记挡掉。
        studySurface.accept(intent, fromNewIntent = false)
        if (intent?.action?.startsWith(ActionWidget.PREFIX) == true) currentIntentHandled = true
        if (!restoredHandled) {
            handleShareIntent(intent, fromNewIntent = false)
        } else {
            currentIntentHandled = true
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_SHARE_HANDLED, currentIntentHandled)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        requestPreferredRefreshRate()
        attachDragListenerIfNeeded()
        window.decorView.post { attachDragListenerIfNeeded() }
    }

    // 切到后台时再刷新桌面卡片：主题色与深浅色在这之前已经落盘。
    override fun onPause() {
        voiceInput.interrupt()
        super.onPause()
        runCatching { WidgetTheme.refreshIfChanged(this) }
    }

    override fun onPostResume() {
        super.onPostResume()
        attachDragListenerIfNeeded()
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
        currentIntentHandled = false
        // 从桌面卡片或快捷方式启动时，系统可能先把已有任务按 MAIN/LAUNCHER 恢复，再把
        // 卡片的动作作为新意图送达。新意图即使带“来自历史记录”标记，
        // 也是用户刚刚按下的动作；onCreate 时则不能重放旧动作。
        studySurface.accept(intent, fromNewIntent = true)
        if (intent.action?.startsWith(ActionWidget.PREFIX) == true) currentIntentHandled = true
        handleShareIntent(intent, fromNewIntent = true)
    }

    private var onlineCallback: ConnectivityManager.NetworkCallback? = null

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        onlineCallback?.let { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) }
        stopService(Intent(this, TransferService::class.java))
        onlineCallback = null
        voiceInput.detach()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        voiceInput.attach(flutterEngine.dartExecutor.binaryMessenger)
        val online = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.zhixin.app/network")
        val manager = getSystemService(ConnectivityManager::class.java)
        online.setMethodCallHandler { call, result ->
            when (call.method) {
                "isUnmetered" -> {
                    val caps = manager.getNetworkCapabilities(manager.activeNetwork)
                    result.success(caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == true &&
                        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED))
                }
                "setTransferActive" -> {
                    val service = Intent(this, TransferService::class.java)
                    try {
                        if (call.arguments == true) startForegroundService(service) else stopService(service)
                        result.success(true)
                    } catch (_: IllegalStateException) {
                        result.success(false)
                    } catch (_: SecurityException) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }
        val callback = object : ConnectivityManager.NetworkCallback() {
            private var unmetered: Boolean? = null
            private var validated: Network? = null
            override fun onLost(network: Network) {
                if (validated == network) validated = null
            }
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                val free = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                if (unmetered != null && unmetered != free) {
                    runOnUiThread {
                        if (onlineCallback === this) online.invokeMethod("meteringChanged", null)
                    }
                }
                unmetered = free
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) {
                    validated = null
                } else if (validated != network) {
                    validated = network
                    runOnUiThread {
                        if (onlineCallback === this) online.invokeMethod("online", null)
                    }
                }
            }
        }
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(callback)
        onlineCallback = callback
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.zhixin.app/startup")
            .setMethodCallHandler { call, result ->
                if (call.method == "isFinishing") {
                    result.success(isFinishing || isDestroyed)
                } else {
                    result.notImplemented()
                }
            }
        studySurface.attach(flutterEngine.dartExecutor.binaryMessenger)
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

        // 出站纯文本分享：只把调用方给出的文本交给系统选择器，不附带文件或内部状态。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SYSTEM_SHARE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "shareText") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val text = call.argument<String>("text")
                if (text.isNullOrBlank()) {
                    result.error("invalid_text", "没有可以分享的文本", null)
                    return@setMethodCallHandler
                }
                val subject = call.argument<String>("subject")?.trim()?.takeIf { it.isNotEmpty() }
                try {
                    val send =
                        Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                            if (subject != null) putExtra(Intent.EXTRA_SUBJECT, subject)
                        }
                    startActivity(Intent.createChooser(send, "分享知新人格"))
                    result.success(true)
                } catch (error: Exception) {
                    result.error("share_unavailable", "当前设备无法打开系统分享面板", null)
                }
            }

        shareChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL).apply {
                setMethodCallHandler { call, result ->
                    if (call.method == "canPresentDrag") {
                        result.success(canPresentDrag())
                        return@setMethodCallHandler
                    }
                    if (call.method != "takeInitialShare") {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                    dartIntakeAttached = true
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

    // 拖拽来源窗口仍持有焦点。文件复制完成时，接收窗口可能已经隐藏或锁屏。
    private fun canPresentDrag(): Boolean {
        val target = dragListenerTarget ?: return false
        return isInMultiWindowMode && !isFinishing && !isDestroyed &&
            target.isShown && target.windowVisibility == View.VISIBLE &&
            getSystemService(PowerManager::class.java)?.isInteractive == true &&
            getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == false
    }

    private fun attachDragListenerIfNeeded() {
        val content = findViewById<View>(android.R.id.content) ?: return
        val target = findFlutterView(content) ?: content
        if (dragListenerTarget === target) return
        dragListenerTarget?.setOnDragListener(null)
        dragListenerTarget = target
        target.setOnDragListener { _, event -> handleDragEvent(event) }
    }

    private fun findFlutterView(root: View): FlutterView? {
        if (root is FlutterView) return root
        if (root is ViewGroup) {
            for (index in 0 until root.childCount) {
                val found = findFlutterView(root.getChildAt(index))
                if (found != null) return found
            }
        }
        return null
    }

    private fun notifyDragActive(active: Boolean) {
        if (!dartIntakeAttached) return
        shareChannel?.invokeMethod("onDragActive", active)
    }

    private fun handleDragEvent(event: DragEvent): Boolean {
        return when (event.action) {
            DragEvent.ACTION_DRAG_STARTED -> {
                if (event.localState != null) {
                    false
                } else {
                    val desc = event.clipDescription
                    desc != null && desc.mimeTypeCount > 0
                }
            }
            DragEvent.ACTION_DRAG_ENTERED -> {
                notifyDragActive(true)
                true
            }
            DragEvent.ACTION_DRAG_EXITED, DragEvent.ACTION_DRAG_ENDED -> {
                notifyDragActive(false)
                true
            }
            DragEvent.ACTION_DROP -> {
                notifyDragActive(false)
                val clipData = event.clipData ?: return true
                val (uris, text) = extractClipData(clipData)
                if (uris.isEmpty() && text == null) return true

                val signature = "${text.orEmpty()}|${uris.joinToString(",")}"
                val now = SystemClock.uptimeMillis()
                if (signature == lastDropSignature && now - lastDropUptimeMs < DROP_DEDUP_WINDOW_MS) {
                    return true
                }
                lastDropSignature = signature
                lastDropUptimeMs = now

                if (uris.isEmpty()) {
                    deliverSharePayload(
                        mapOf(
                            "deliveryId" to UUID.randomUUID().toString(),
                            "source" to "drag",
                            "text" to text,
                            "imagePaths" to emptyList<String>(),
                        ),
                        fromNewIntent = true,
                    )
                    return true
                }

                // Android 临时读取授权只能在 ACTION_DROP 内同步申请，读取完立即释放。
                val permissions: DragAndDropPermissions? = runCatching {
                    requestDragAndDropPermissions(event)
                }.getOrNull()
                val resolver = applicationContext.contentResolver
                val cacheRoot = File(cacheDir, SHARE_CACHE_DIR)
                thread(name = "zhixin-drop-intake") {
                    val payload =
                        try {
                            buildPayloadForUris(
                                resolver = resolver,
                                cacheRoot = cacheRoot,
                                uris = uris,
                                fallbackMime = clipData.description?.getMimeType(0),
                                accompanyingText = text,
                                source = "drag",
                            )
                        } finally {
                            try {
                                permissions?.release()
                            } catch (_: Exception) {
                            }
                        }
                    runOnUiThread {
                        if (payload != null) {
                            deliverSharePayload(payload, fromNewIntent = true)
                        }
                    }
                }
                true
            }
            else -> true
        }
    }

    private fun extractClipData(clipData: ClipData): Pair<List<Uri>, String?> {
        val uris = LinkedHashMap<String, Uri>()
        val texts = mutableListOf<String>()
        for (i in 0 until clipData.itemCount) {
            val item = clipData.getItemAt(i)
            val uri = item.uri
            if (uri != null) {
                uris.putIfAbsent(uri.toString(), uri)
                continue
            }
            val rawText = item.text?.toString()?.trim()
            if (!rawText.isNullOrEmpty()) {
                texts.add(rawText)
            } else if (!item.htmlText.isNullOrBlank()) {
                val coerced = item.coerceToText(this)?.toString()?.trim()
                if (!coerced.isNullOrEmpty()) {
                    texts.add(coerced)
                }
            }
        }
        val combinedText = texts.joinToString("\n").trim().takeIf { it.isNotEmpty() }
        return uris.values.toList() to combinedText
    }

    private fun handleShareIntent(intent: Intent?, fromNewIntent: Boolean) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        if (intent.getBooleanExtra(EXTRA_SHARE_HANDLED, false)) return
        intent.putExtra(EXTRA_SHARE_HANDLED, true)
        currentIntentHandled = true

        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim()?.takeIf { it.isNotEmpty() }
        val uris = collectSharedUris(intent, action)
        if (text == null && uris.isEmpty()) {
            val mime = intent.type?.lowercase().orEmpty()
            if (mime.startsWith("image/") || mime == DOCX_MIME || mime == PDF_MIME || mime == PPTX_MIME) {
                deliverSharePayload(
                    errorPayload("share", "read_failed", "没有收到可读取的文件内容"),
                    fromNewIntent,
                )
            }
            return
        }

        if (uris.isEmpty()) {
            deliverSharePayload(
                mapOf(
                    "deliveryId" to UUID.randomUUID().toString(),
                    "source" to "share",
                    "text" to text,
                    "imagePaths" to emptyList<String>(),
                ),
                fromNewIntent,
            )
            return
        }

        if (!fromNewIntent) {
            extractingInitialShare = true
        }
        val resolver = applicationContext.contentResolver
        val cacheRoot = File(cacheDir, SHARE_CACHE_DIR)
        thread(name = "zhixin-share-intake") {
            val payload =
                runCatching {
                    buildPayloadForUris(
                        resolver = resolver,
                        cacheRoot = cacheRoot,
                        uris = uris,
                        fallbackMime = intent.type,
                        accompanyingText = text,
                        source = "share",
                    )
                }.getOrElse {
                    errorPayload("share", "read_failed", "读取分享内容失败，请重试")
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

    private fun buildPayloadForUris(
        resolver: ContentResolver,
        cacheRoot: File,
        uris: List<Uri>,
        fallbackMime: String?,
        accompanyingText: String?,
        source: String,
    ): Map<String, Any?>? {
        if (uris.isEmpty()) return null
        if (!cacheRoot.exists()) cacheRoot.mkdirs()

        val entries =
            uris.map { uri ->
                val mime =
                    runCatching { resolver.getType(uri) }.getOrNull()
                        ?.ifBlank { null }
                        ?: fallbackMime
                val normalizedMime = mime?.lowercase()?.substringBefore(';')?.trim()
                val meta = queryUriMetadata(resolver, uri)
                val sanitizedName = sanitizeFileName(meta.displayName ?: uri.lastPathSegment)
                val kind = classifyIncomingUri(sanitizedName, normalizedMime)
                Triple(uri, sanitizedName to normalizedMime, kind to meta.sizeBytes)
            }

        if (entries.any { it.third.first is IncomingKind.Unsupported }) {
            return errorPayload(
                source,
                "unsupported_format",
                "暂不支持这种文件格式，目前支持 .pdf、.docx、.pptx、.txt、.md 文档和常见图片",
            )
        }

        val hasDocument =
            entries.any {
                it.third.first is IncomingKind.Docx ||
                    it.third.first is IncomingKind.Pdf ||
                    it.third.first is IncomingKind.Pptx ||
                    it.third.first is IncomingKind.TextDoc
            }
        if (hasDocument) {
            if (entries.size > 1) {
                return errorPayload(
                    source,
                    "too_many_files",
                    "每次只能导入一份文档，请单独分享或拖入一个文件",
                )
            }
            val (uri, nameAndMime, kindAndSize) = entries.single()
            val rawName = nameAndMime.first
            val mime = nameAndMime.second
            val kind = kindAndSize.first
            val sizeBytes = kindAndSize.second
            val isDocx = kind is IncomingKind.Docx
            val maxBytes =
                when (kind) {
                    is IncomingKind.Docx, is IncomingKind.Pptx -> MAX_DOCX_BYTES
                    is IncomingKind.Pdf -> MAX_PDF_BYTES
                    else -> MAX_TEXT_BYTES
                }
            val tooLargeMessage =
                when (kind) {
                    is IncomingKind.Docx -> "Word 文件超过 16 MB 上限"
                    is IncomingKind.Pptx -> "PPTX 文件超过 16 MB 上限"
                    is IncomingKind.Pdf -> "PDF 文件超过 512 MB 上限"
                    else -> "文本文件超过 4 MB 上限"
                }
            val preferredExt =
                when (kind) {
                    is IncomingKind.Docx -> ".docx"
                    is IncomingKind.Pptx -> ".pptx"
                    is IncomingKind.Pdf -> ".pdf"
                    is IncomingKind.TextDoc -> kind.preferredExtension
                    else -> ""
                }
            val fileName = ensureExtension(rawName, preferredExt, isDocx = isDocx)
            if (sizeBytes != null && sizeBytes > maxBytes) {
                return errorPayload(source, "file_too_large", tooLargeMessage)
            }
            val targetExt =
                when {
                    fileName.lowercase().endsWith(".docx") -> ".docx"
                    fileName.lowercase().endsWith(".pptx") -> ".pptx"
                    fileName.lowercase().endsWith(".pdf") -> ".pdf"
                    fileName.lowercase().endsWith(".md") -> ".md"
                    fileName.lowercase().endsWith(".markdown") -> ".md"
                    else -> ".txt"
                }
            return when (
                val copied =
                    copyUriToCache(
                        resolver,
                        cacheRoot,
                        uri,
                        targetExt,
                        maxBytes,
                        tooLargeMessage,
                    )
            ) {
                is CopyResult.Success ->
                    mapOf(
                        "deliveryId" to UUID.randomUUID().toString(),
                        "source" to source,
                        "imagePaths" to emptyList<String>(),
                        "file" to
                            mapOf(
                                "path" to copied.path,
                                "name" to fileName,
                                "mimeType" to mime,
                            ),
                    )
                is CopyResult.Failure -> errorPayload(source, copied.code, copied.message)
            }
        }

        // 全是图片：保留最多 2 张，超过上限的张数传给界面提示。
        val droppedImageCount = (entries.size - MAX_SHARE_IMAGES).coerceAtLeast(0)
        val copiedImages = mutableListOf<String>()
        var firstError: CopyResult.Failure? = null
        for ((uri, nameAndMime, kindAndSize) in entries.take(MAX_SHARE_IMAGES)) {
            val sizeBytes = kindAndSize.second
            if (sizeBytes != null && sizeBytes > MAX_IMAGE_BYTES) {
                firstError = firstError ?: CopyResult.Failure("file_too_large", "图片超过 32 MB 上限")
                continue
            }
            val ext = imageExtensionFor(nameAndMime.first, nameAndMime.second)
            when (
                val copied =
                    copyUriToCache(
                        resolver,
                        cacheRoot,
                        uri,
                        ext,
                        MAX_IMAGE_BYTES,
                        "图片超过 32 MB 上限",
                    )
            ) {
                is CopyResult.Success -> copiedImages.add(copied.path)
                is CopyResult.Failure -> firstError = firstError ?: copied
            }
        }

        if (accompanyingText == null && copiedImages.isEmpty()) {
            val failure = firstError
            return if (failure != null) {
                errorPayload(source, failure.code, failure.message)
            } else {
                null
            }
        }

        return mapOf(
            "deliveryId" to UUID.randomUUID().toString(),
            "source" to source,
            "text" to accompanyingText,
            "imagePaths" to copiedImages,
            "droppedImageCount" to droppedImageCount,
        )
    }

    private fun errorPayload(source: String, code: String, message: String): Map<String, Any?> =
        mapOf(
            "deliveryId" to UUID.randomUUID().toString(),
            "source" to source,
            "imagePaths" to emptyList<String>(),
            "error" to mapOf("code" to code, "message" to message),
        )

    private fun deliverSharePayload(payload: Map<String, Any?>, fromNewIntent: Boolean) {
        val waiting = pendingTakeResult
        if (waiting != null) {
            pendingTakeResult = null
            waiting.success(payload)
            return
        }
        if (fromNewIntent && dartIntakeAttached && shareChannel != null) {
            shareChannel?.invokeMethod("onShare", payload)
            return
        }
        pendingShare = payload
    }

    private fun collectSharedUris(intent: Intent, action: String): List<Uri> {
        val collected = LinkedHashMap<String, Uri>()
        when (action) {
            Intent.ACTION_SEND -> {
                extraParcelable(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let {
                    collected.putIfAbsent(it.toString(), it)
                }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                extraParcelableArrayList(intent, Intent.EXTRA_STREAM, Uri::class.java).forEach {
                    collected.putIfAbsent(it.toString(), it)
                }
            }
        }
        val clipData = intent.clipData
        if (clipData != null) {
            for (i in 0 until clipData.itemCount) {
                val uri = clipData.getItemAt(i).uri ?: continue
                collected.putIfAbsent(uri.toString(), uri)
            }
        }
        return collected.values.toList()
    }

    private fun queryUriMetadata(resolver: ContentResolver, uri: Uri): UriMetadata {
        return runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use UriMetadata(null, null)
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                val name = if (nameIndex >= 0 && !cursor.isNull(nameIndex)) cursor.getString(nameIndex) else null
                val size = if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) cursor.getLong(sizeIndex) else null
                UriMetadata(name, size)
            }
        }.getOrNull() ?: UriMetadata(null, null)
    }

    private fun sanitizeFileName(raw: String?): String {
        val segment = raw?.substringAfterLast('/')?.substringAfterLast('\\')?.trim().orEmpty()
        val cleaned = segment.replace(Regex("[\\x00-\\x1f]"), "")
        return cleaned
    }

    private fun classifyIncomingUri(fileName: String, mime: String?): IncomingKind {
        val ext = fileName.substringAfterLast('.', "").lowercase()
        if (ext == "docx" || mime == DOCX_MIME) {
            return IncomingKind.Docx
        }
        if (ext == "pptx" || mime == PPTX_MIME) return IncomingKind.Pptx
        if (ext == "pdf" || mime == PDF_MIME) {
            return IncomingKind.Pdf
        }
        if (ext == "md" || ext == "markdown" || mime == "text/markdown" || mime == "text/x-markdown") {
            return IncomingKind.TextDoc(".md")
        }
        if (ext == "txt" || mime == "text/plain") {
            return IncomingKind.TextDoc(".txt")
        }
        if (mime?.startsWith("image/") == true || ext in IMAGE_EXTENSIONS) {
            return IncomingKind.Image
        }
        return IncomingKind.Unsupported
    }

    private fun ensureExtension(fileName: String, preferredExtension: String, isDocx: Boolean): String {
        val trimmed = fileName.trim()
        val lower = trimmed.lowercase()
        if (isDocx) {
            if (lower.endsWith(".docx")) return trimmed
            return if (trimmed.isEmpty()) "分享的文档.docx" else "$trimmed.docx"
        }
        if (lower.endsWith(".pptx") || lower.endsWith(".txt") ||
            lower.endsWith(".md") ||
            lower.endsWith(".markdown") ||
            lower.endsWith(".pdf")
        ) {
            return trimmed
        }
        return if (trimmed.isEmpty()) "分享的文档$preferredExtension" else "$trimmed$preferredExtension"
    }

    private fun imageExtensionFor(fileName: String, mime: String?): String {
        val lowerName = fileName.lowercase()
        return when {
            mime == "image/png" || lowerName.endsWith(".png") -> ".png"
            mime == "image/webp" || lowerName.endsWith(".webp") -> ".webp"
            mime == "image/gif" || lowerName.endsWith(".gif") -> ".gif"
            else -> ".jpg"
        }
    }

    private fun copyUriToCache(
        resolver: ContentResolver,
        cacheRoot: File,
        uri: Uri,
        ext: String,
        maxBytes: Long,
        tooLargeMessage: String,
    ): CopyResult {
        val target = File(cacheRoot, "share-${UUID.randomUUID()}$ext")
        return try {
            val stream = resolver.openInputStream(uri)
                ?: return CopyResult.Failure("read_denied", "没有读取该文件的权限，请改用其他方式导入")
            stream.use { input ->
                target.outputStream().use { output ->
                    val buffer = ByteArray(16 * 1024)
                    var total = 0L
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > maxBytes) {
                            throw FileSizeExceededException()
                        }
                        output.write(buffer, 0, read)
                    }
                }
            }
            CopyResult.Success(target.absolutePath)
        } catch (_: SecurityException) {
            target.delete()
            CopyResult.Failure("read_denied", "没有读取该文件的权限，可以改用分享或复制正文")
        } catch (_: FileSizeExceededException) {
            target.delete()
            CopyResult.Failure("file_too_large", tooLargeMessage)
        } catch (_: Exception) {
            target.delete()
            CopyResult.Failure("read_failed", "无法读取分享的文件，请确认文件完整后重试")
        }
    }

    private fun pruneStaleShareCache() {
        val cacheRoot = File(cacheDir, SHARE_CACHE_DIR)
        if (!cacheRoot.exists()) return
        val cutoff = System.currentTimeMillis() - STALE_CACHE_MILLIS
        thread(name = "zhixin-share-prune") {
            try {
                cacheRoot.listFiles()?.forEach { file ->
                    if (file.isFile && file.lastModified() < cutoff) {
                        file.delete()
                    }
                }
            } catch (_: Exception) {
            }
        }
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
