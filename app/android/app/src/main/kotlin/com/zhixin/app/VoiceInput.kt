package com.zhixin.app

import android.Manifest
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import androidx.activity.result.contract.ActivityResultContracts
import androidx.lifecycle.Lifecycle
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

/** One foreground microphone session. PCM never goes through a file or a system recognizer. */
internal class VoiceInput(private val activity: FlutterFragmentActivity) : EventChannel.StreamHandler {
    private var permission: MethodChannel.Result? = null
    private val request = activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        permission?.success(it)
        permission = null
    }
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null

    @Volatile private var sink: EventChannel.EventSink? = null

    fun attach(messenger: BinaryMessenger) {
        methods = MethodChannel(messenger, "com.zhixin.app/voice").also { channel ->
            channel.setMethodCallHandler { call, result ->
                when {
                    call.method == "hasPermission" -> result.success(
                        activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                            PackageManager.PERMISSION_GRANTED
                    )
                    call.method != "requestPermission" -> result.notImplemented()
                    permission != null -> result.error("busy", null, null)
                    activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                        PackageManager.PERMISSION_GRANTED -> result.success(true)
                    else -> {
                        permission = result
                        request.launch(Manifest.permission.RECORD_AUDIO)
                    }
                }
            }
        }
        events = EventChannel(messenger, "com.zhixin.app/voice/pcm").also { it.setStreamHandler(this) }
    }

    fun detach() {
        onCancel(null)
        permission?.success(false)
        permission = null
        methods?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
    }

    fun interrupt() {
        val current = sink ?: return
        sink = null
        current.error("interrupted", null, null)
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onListen(arguments: Any?, output: EventChannel.EventSink) {
        if (!activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) ||
            activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED
        ) {
            output.error("unavailable", null, null)
            return
        }
        sink = output
        thread(name = "voice-input") {
            try {
                val channel = AudioFormat.CHANNEL_IN_MONO
                val encoding = AudioFormat.ENCODING_PCM_16BIT
                val min = AudioRecord.getMinBufferSize(16000, channel, encoding)
                check(min > 0)
                val recorder = AudioRecord(
                    MediaRecorder.AudioSource.VOICE_RECOGNITION, 16000, channel,
                    encoding, maxOf(min, 4 * FRAME_BYTES),
                )
                try {
                    if (sink !== output) return@thread
                    recorder.startRecording()
                    check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING)
                    while (sink === output) {
                        val pcm = ByteArray(FRAME_BYTES)
                        var offset = 0
                        while (offset < pcm.size && sink === output) {
                            val count = recorder.read(pcm, offset, pcm.size - offset)
                            check(count > 0)
                            offset += count
                        }
                        activity.runOnUiThread { if (sink === output) output.success(pcm) }
                    }
                } finally {
                    recorder.release()
                }
            } catch (_: RuntimeException) {
                activity.runOnUiThread {
                    if (sink === output) {
                        sink = null
                        output.error("microphone", null, null)
                    }
                }
            }
        }
    }

    private companion object {
        const val FRAME_BYTES = 5120 // 160 ms, mono 16-bit PCM at 16 kHz
    }
}
