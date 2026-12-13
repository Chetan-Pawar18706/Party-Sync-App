package com.partysync.party_sync

import android.content.Intent
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "party_sync/background"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        try {
                            val intent = Intent(this, PlaybackService::class.java)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                            result.success(null)
                        } catch (error: Exception) {
                            // The OS may refuse a foreground service started from
                            // the background. Playback itself is unaffected.
                            result.error("foreground_service_failed", error.message, null)
                        }
                    }

                    "stop" -> {
                        try {
                            stopService(Intent(this, PlaybackService::class.java))
                        } catch (_: Exception) {
                            // Nothing to stop.
                        }
                        result.success(null)
                    }

                    else -> result.notImplemented()
                }
            }
    }
}
