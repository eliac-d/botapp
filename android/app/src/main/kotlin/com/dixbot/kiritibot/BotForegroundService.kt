package com.dixbot.kiritibot

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.system.Os
import android.system.OsConstants
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.EventChannel
import java.io.File

object BotLogBus {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ansi = Regex("\u001B\\[[0-9;?]*[A-Za-z]")
    var sink: EventChannel.EventSink? = null

    fun emit(line: String) {
        val clean = line.replace(ansi, "")
        if (clean.isNotEmpty() && clean[0] in '\u2800'..'\u28FF') return
        mainHandler.post {
            sink?.success(clean)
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

        @Volatile
        private var processRef: Process? = null

        fun sendInput(text: String): Boolean {
            val proc = processRef ?: return false
            return try {
                proc.outputStream.write((text + "\n").toByteArray())
                proc.outputStream.flush()
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var workerThread: Thread? = null
    @Volatile private var shouldRun = false
    @Volatile private var generation = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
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
        return START_REDELIVER_INTENT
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

    private fun isSymlink(file: File): Boolean {
        return try {
            OsConstants.S_ISLNK(Os.lstat(file.absolutePath).st_mode)
        } catch (_: Exception) {
            false
        }
    }

    private fun persist(workDir: File, dataDir: File, name: String, isDir: Boolean) {
        val link = File(workDir, name)
        val target = File(dataDir, name)
        target.parentFile?.mkdirs()
        if (isDir) target.mkdirs()
        if (isSymlink(link)) return
        if (link.exists()) {
            link.copyRecursively(target, overwrite = false) { _, _ -> OnErrorAction.SKIP }
            link.deleteRecursively()
        }
        link.parentFile?.mkdirs()
        Os.symlink(target.absolutePath, link.absolutePath)
    }

    private fun launchSupervisor(
        runtimeRoot: String,
        nodeBinary: String,
        entry: String,
        dataDir: String
    ) {
        shouldRun = true
        isRunning = true
        val id = ++generation

        val thread = Thread {
            val nodeFile = File(runtimeRoot, nodeBinary)
            val entryFile = File(runtimeRoot, entry)
            val workDir = entryFile.parentFile ?: File(runtimeRoot)
            val prefix = nodeFile.parentFile?.parentFile ?: File(runtimeRoot)
            var ready = nodeFile.exists()

            if (!ready) {
                BotLogBus.emit("[ERROR] No existe binario Node en: ${nodeFile.absolutePath}")
            }

            if (ready && dataDir.isNotEmpty()) {
                try {
                    persist(workDir, File(dataDir), "sessions", true)
                    persist(workDir, File(dataDir), "database_data", true)
                    persist(workDir, File(dataDir), "database/local_db.json", false)
                } catch (e: Exception) {
                    BotLogBus.emit("[ERROR] No se pudieron preparar los datos: ${e.message}")
                    ready = false
                }
            }

            var attempt = 0
            while (ready && shouldRun && id == generation) {
                attempt++
                updateNotification("Activo · Intento #$attempt (${entryFile.name})")
                BotLogBus.emit("[SUPERVISOR] Arrancando ${entryFile.name}")

                try {
                    val command = mutableListOf(nodeFile.absolutePath, entryFile.absolutePath)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        command.add(0, "/system/bin/linker64")
                    }
                    val pb = ProcessBuilder(command)
                    pb.directory(workDir)
                    pb.redirectErrorStream(true)
                    val env = pb.environment()
                    env["LD_LIBRARY_PATH"] = File(prefix, "lib").absolutePath
                    env["OPENSSL_CONF"] = "/dev/null"
                    env["SSL_CERT_FILE"] = File(prefix, "etc/tls/cert.pem").absolutePath
                    env["NODE_EXTRA_CA_CERTS"] = File(prefix, "etc/tls/cert.pem").absolutePath
                    env["HOME"] = filesDir.absolutePath
                    env["TMPDIR"] = cacheDir.absolutePath
                    if (dataDir.isNotEmpty()) {
                        env["BOT_DATA_DIR"] = dataDir
                    }

                    val proc = pb.start()
                    processRef = proc

                    proc.inputStream.bufferedReader().use { reader ->
                        while (shouldRun && id == generation) {
                            val line = reader.readLine() ?: break
                            BotLogBus.emit(line)
                        }
                    }

                    val exitCode = proc.waitFor()
                    BotLogBus.emit("[SUPERVISOR] Proceso terminado con código $exitCode")
                } catch (e: Exception) {
                    if (shouldRun) {
                        BotLogBus.emit("[SUPERVISOR] Excepción: ${e.message}")
                    }
                }

                if (!shouldRun || id != generation) break
                val backoffMs = (attempt * 3000L).coerceAtMost(30000L)
                updateNotification("Reconectando en ${backoffMs / 1000}s...")
                BotLogBus.emit("[SUPERVISOR] Reintentando en ${backoffMs / 1000}s")
                try {
                    Thread.sleep(backoffMs)
                } catch (_: InterruptedException) {
                    break
                }
            }

            if (id == generation) {
                isRunning = false
                releaseWakeLock()
            }
        }
        thread.isDaemon = true
        workerThread = thread
        thread.start()
    }

    private fun stopBotProcess() {
        val wasRunning = isRunning
        shouldRun = false
        isRunning = false
        generation++
        processRef?.destroy()
        processRef = null
        workerThread?.interrupt()
        workerThread = null
        releaseWakeLock()
        if (wasRunning) BotLogBus.emit("[SUPERVISOR] Bot detenido por el usuario.")
    }

    private fun acquireWifiLock() {
        if (wifiLock?.isHeld == true) return
        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        @Suppress("DEPRECATION")
        wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "DixBot::WifiLock").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun acquireWakeLock() {
        acquireWifiLock()
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DixBot::WakeLock").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
            }
        } catch (_: Exception) {
        }
        wifiLock = null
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
            if (!isRunning) return@post
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(NOTIFICATION_ID, buildNotification(text))
        }
    }

    override fun onDestroy() {
        stopBotProcess()
        super.onDestroy()
    }
}
