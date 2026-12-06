package com.alexkohanim.meeting_recorder

import android.content.Intent
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val main = Handler(Looper.getMainLooper())

        // lib/ui/decoder.dart: "Transcribe a file…" without ffmpeg.
        MethodChannel(messenger, "meeting_recorder/decode").setMethodCallHandler { call, result ->
            if (call.method != "decode") return@setMethodCallHandler result.notImplemented()
            val source = call.argument<String>("source")!!
            val out = call.argument<String>("out")!!
            thread(name = "decode") {
                try {
                    AudioDecode.decode(source, out)
                    main.post { result.success(null) }
                } catch (e: Exception) {
                    main.post { result.error("decode", "Android could not read this file: ${e.message}", null) }
                }
            }
        }

        // lib/record/stay_running.dart: keep recording, downloading and transcribing with the screen off.
        MethodChannel(messenger, "meeting_recorder/keep_alive").setMethodCallHandler { call, result ->
            val service = Intent(this, WorkService::class.java)
            when (call.method) {
                "start" -> {
                    service.putExtra("text", call.argument<String>("text") ?: "Working")
                    service.putExtra("mic", call.argument<Boolean>("mic") ?: false)
                    service.putExtra("work", call.argument<Boolean>("work") ?: false)
                    startForegroundService(service)
                    result.success(null)
                }
                "stop" -> {
                    stopService(service)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
