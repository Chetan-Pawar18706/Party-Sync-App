package com.partysync.party_sync

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.net.wifi.WifiManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "party_sync/background"
    private val routeChannelName = "party_sync/audio_route"
    private val notificationPermissionRequestCode = 4546
    private var notificationPermissionResult: MethodChannel.Result? = null

    companion object {
        private var multicastLock: WifiManager.MulticastLock? = null
        private var multicastLockUsers = 0
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestNotificationPermission" -> {
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                                PackageManager.PERMISSION_GRANTED
                        ) {
                            result.success(true)
                        } else if (notificationPermissionResult != null) {
                            result.error(
                                "permission_request_in_progress",
                                "A notification permission request is already in progress.",
                                null,
                            )
                        } else {
                            notificationPermissionResult = result
                            requestPermissions(
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                notificationPermissionRequestCode,
                            )
                        }
                    }

                    "acquireMulticastLock" -> {
                        try {
                            synchronized(MainActivity::class.java) {
                                if (multicastLock == null) {
                                    val wifiManager =
                                        applicationContext.getSystemService(
                                            Context.WIFI_SERVICE,
                                        ) as WifiManager
                                    multicastLock =
                                        wifiManager.createMulticastLock("party_sync_discovery")
                                            .apply { setReferenceCounted(false) }
                                }
                                if (multicastLockUsers == 0 && multicastLock?.isHeld != true) {
                                    multicastLock?.acquire()
                                }
                                multicastLockUsers++
                            }
                            result.success(null)
                        } catch (error: Exception) {
                            result.error("multicast_lock_failed", error.message, null)
                        }
                    }

                    "releaseMulticastLock" -> {
                        synchronized(MainActivity::class.java) {
                            if (multicastLockUsers > 0) multicastLockUsers--
                            if (multicastLockUsers == 0 && multicastLock?.isHeld == true) {
                                multicastLock?.release()
                            }
                        }
                        result.success(null)
                    }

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

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, routeChannelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "currentRoute") {
                    result.success(currentAudioRoute())
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun currentAudioRoute(): String {
        val manager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            ?: return "default"
        val outputs = manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        return when {
            outputs.any {
                it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
            } -> "bluetooth"

            outputs.any {
                it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                    it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                    it.type == AudioDeviceInfo.TYPE_USB_DEVICE ||
                    it.type == AudioDeviceInfo.TYPE_USB_HEADSET
            } -> "wired"

            outputs.any { it.type == AudioDeviceInfo.TYPE_SPEAKER } -> "speaker"

            else -> "default"
        }
    }

    @Deprecated("Deprecated in Android")
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != notificationPermissionRequestCode) return
        val result = notificationPermissionResult ?: return
        notificationPermissionResult = null
        result.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
    }
}
