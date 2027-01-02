package com.kiritobot.app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val runtimeChannelName = "kirito.bot/runtime"
    private val logChannelName = "kirito.bot/logs"
    private val notifReqCode = 9001

    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, logChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    BotLogBus.sink = events
                }

                override fun onCancel(arguments: Any?) {
                    BotLogBus.sink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, runtimeChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasNotificationPermission" -> {
                        result.success(hasNotificationPermission())
                    }
                    "requestNotificationPermission" -> {
                        if (hasNotificationPermission()) {
                            result.success(true)
                        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            pendingPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                notifReqCode
                            )
                        } else {
                            result.success(true)
                        }
                    }
                    "openNotificationSettings" -> {
                        val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                            putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        }
                        startActivity(intent)
                        result.success(null)
                    }
                    "isIgnoringBatteryOptimizations" -> {
                        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                        val ignoring = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            pm.isIgnoringBatteryOptimizations(packageName)
                        } else {
                            true
                        }
                        result.success(ignoring)
                    }
                    "openBatteryOptimizationSettings" -> {
                        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                data = Uri.parse("package:$packageName")
                            }
                        } else {
                            Intent(Settings.ACTION_SETTINGS)
                        }
                        startActivity(intent)
                        result.success(null)
                    }
                    "startBot" -> {
                        val runtimeRoot = call.argument<String>("runtimeRoot") ?: ""
                        val nodeBinary = call.argument<String>("nodeBinary") ?: "runtime/bin/node"
                        val entry = call.argument<String>("entry") ?: "bot/index.js"
                        val dataDir = call.argument<String>("dataDir") ?: ""

                        val intent = Intent(this, BotForegroundService::class.java).apply {
                            action = BotForegroundService.ACTION_START
                            putExtra(BotForegroundService.EXTRA_RUNTIME_ROOT, runtimeRoot)
                            putExtra(BotForegroundService.EXTRA_NODE_BINARY, nodeBinary)
                            putExtra(BotForegroundService.EXTRA_ENTRY, entry)
                            putExtra(BotForegroundService.EXTRA_DATA_DIR, dataDir)
                        }
                        ContextCompat.startForegroundService(this, intent)
                        result.success(null)
                    }
                    "stopBot" -> {
                        val intent = Intent(this, BotForegroundService::class.java).apply {
                            action = BotForegroundService.ACTION_STOP
                        }
                        startService(intent)
                        result.success(null)
                    }
                    "sendInput" -> {
                        val text = call.argument<String>("text") ?: ""
                        result.success(BotForegroundService.sendInput(text))
                    }
                    "restartBot" -> {
                        result.success(BotForegroundService.restart())
                    }
                    "stats" -> {
                        result.success(BotStats.snapshot())
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "isRunning" -> {
                        result.success(BotForegroundService.isRunning)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun hasNotificationPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == notifReqCode) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
    }
}
