package com.dixbot.kiritibot

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.EventChannel
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader

object BotLogBus {
    private val mainHandler = Handler(Looper.getMainLooper())
    var sink: EventChannel.EventSink? = null

    fun emit(line: String) {
        mainHandler.post {
            sink?.success(line)
        }
    }
}

class BotForegroundService : Service() {

    companion object {
        const val CHANNEL_ID = "dix_bot_persistent_channel"
        const val NOTIFICATION_ID = 4041
        const val ACTION_START = "com.dixbot.kiritibot.action.START"
        const val ACTION_STOP = "com.dixbot.kiritibot.action.STOP"

        const val EXTRA_RUNTIME_ROOT = "runtimeRoot"
        const val EXTRA_NODE_BINARY = "nodeBinary"
        const val EXTRA_ENTRY = "entry"
        const val EXTRA_DATA_DIR = "dataDir"

        @Volatile
        var isRunning: Boolean = false
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null
    private var workerThread: Thread? = null
    private var processRef: Process? = null
    @Volatile private var shouldRun = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopBotProcess()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(true)
                }
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_START, null -> {
                createNotificationChannel()
                startForegroundCompat("Iniciando sistema de automatización...")
                acquireWakeLock()

                val runtimeRoot = intent?.getStringExtra(EXTRA_RUNTIME_ROOT) ?: ""
                val nodeBinary = intent?.getStringExtra(EXTRA_NODE_BINARY) ?: "runtime/bin/node"
                val entry = intent?.getStringExtra(EXTRA_ENTRY) ?: "bot/index.js"
                val dataDir = intent?.getStringExtra(EXTRA_DATA_DIR) ?: ""

                if (runtimeRoot.isNotEmpty() && !isRunning) {
                    launchSupervisor(runtimeRoot, nodeBinary, entry, dataDir)
                }
                return START_STICKY
            }
        }
        return START_STICKY
    }

    private fun startForegroundCompat(text: String) {
        val notification = buildNotification(text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun launchSupervisor(
        runtimeRoot: String,
        nodeBinary: String,
        entry: String,
        dataDir: String
    ) {
        shouldRun = true
        isRunning = true

        workerThread = Thread {
            val nodeFile = File(runtimeRoot, nodeBinary)
            val entryFile = File(runtimeRoot, entry)
            val workDir = entryFile.parentFile ?: File(runtimeRoot)

            if (!nodeFile.exists()) {
                BotLogBus.emit("[ERROR] No existe binario Node en: ${nodeFile.absolutePath}")
                shouldRun = false
            }

            try {
                nodeFile.setExecutable(true, true)
            } catch (_: Exception) {
            }

            var attempt = 0
            while (shouldRun) {
                attempt++
                updateNotification("Activo · Intento #$attempt (${entryFile.name})")
                BotLogBus.emit("[SUPERVISOR] Arrancando ${nodeFile.absolutePath} ${entryFile.absolutePath}")

                try {
                    val pb = ProcessBuilder(nodeFile.absolutePath, entryFile.absolutePath)
                    pb.directory(workDir)
                    pb.redirectErrorStream(true)
                    if (dataDir.isNotEmpty()) {
                        pb.environment()["BOT_DATA_DIR"] = dataDir
                    }

                    val proc = pb.start()
                    processRef = proc

                    BufferedReader(InputStreamReader(proc.inputStream)).use { reader ->
                        var line: String? = null
                        while (shouldRun && reader.readLine().also { line = it } != null) {
                            BotLogBus.emit(line ?: "")
                        }
                    }

                    val exitCode = proc.waitFor()
                    BotLogBus.emit("[SUPERVISOR] Proceso terminado con código $exitCode")
                } catch (e: Exception) {
                    if (shouldRun) {
                        BotLogBus.emit("[SUPERVISOR] Excepción: ${e.message}")
                    }
                } finally {
                    processRef = null
                }

                if (!shouldRun) break
                val backoffMs = (attempt * 3000L).coerceAtMost(30000L)
                updateNotification("Reconectando en ${backoffMs / 1000}s...")
                BotLogBus.emit("[SUPERVISOR] Reintentando en ${backoffMs / 1000}s")
                try {
                    Thread.sleep(backoffMs)
                } catch (_: InterruptedException) {
                    break
                }
            }

            isRunning = false
            releaseWakeLock()
        }.apply {
            isDaemon = true
            start()
        }
    }

    private fun stopBotProcess() {
        shouldRun = false
        isRunning = false
        try {
            processRef?.destroyForcibly()
        } catch (_: Exception) {
        }
        processRef = null
        releaseWakeLock()
        BotLogBus.emit("[SUPERVISOR] Bot detenido por el usuario.")
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DixBot::WakeLock").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Exception) {
        }
        wakeLock = null
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "dix-bot Persistente",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Mantiene activo el servicio en primer plano del bot."
                setShowBadge(false)
            }
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(text: String): Notification {
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingOpen = PendingIntent.getActivity(
            this,
            0,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = Intent(this, BotForegroundService::class.java).apply {
            action = ACTION_STOP
        }
        val pendingStop = PendingIntent.getService(
            this,
            1,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle("dix-bot · Activo")
            .setContentText(text)
            .setContentIntent(pendingOpen)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Detener", pendingStop)
            .build()
    }

    private fun updateNotification(text: String) {
        mainHandler.post {
            createNotificationChannel()
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(NOTIFICATION_ID, buildNotification(text))
        }
    }

    override fun onDestroy() {
        stopBotProcess()
        super.onDestroy()
    }
}
