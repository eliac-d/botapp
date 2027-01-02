package com.kiritobot.app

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
import android.os.SystemClock
import android.system.Os
import android.system.OsConstants
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.EventChannel
import java.io.File

object BotStats {
    @Volatile var startedAt = 0L
    @Volatile var restarts = 0
    @Volatile var state = "Detenido"
    @Volatile var lastLine = ""

    fun track(line: String) {
        if (line.contains("ONLINE")) state = "En línea"
        else if (line.contains("Desconectado")) state = "Reconectando"
        else if (line.contains("CÓDIGO DE VINCULACIÓN")) state = "Esperando vinculación"
        val text = line.trim()
        if (text.any { it.isLetterOrDigit() } && !text.startsWith("│")) lastLine = text.take(120)
    }

    fun ramMb(): Long {
        var total = 0L
        File("/proc").listFiles()?.forEach { dir ->
            if (dir.name.toIntOrNull() == null) return@forEach
            try {
                if (!File(dir, "cmdline").readText().contains("index.js")) return@forEach
                val rss = File(dir, "status").readLines().firstOrNull { it.startsWith("VmRSS:") }
                total += rss?.filter { it.isDigit() }?.toLongOrNull() ?: 0L
            } catch (_: Exception) {
            }
        }
        return total / 1024
    }

    fun uptimeSeconds(): Long =
        if (startedAt == 0L) 0L else (SystemClock.elapsedRealtime() - startedAt) / 1000

    fun snapshot(): Map<String, Any> = mapOf(
        "state" to state,
        "uptime" to uptimeSeconds(),
        "ram" to ramMb(),
        "restarts" to restarts
    )
}

object BotLogBus {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ansi = Regex("\u001B\\[[0-9;?]*[A-Za-z]")
    var sink: EventChannel.EventSink? = null

    fun emit(line: String) {
        val clean = line.replace(ansi, "")
        if (clean.isNotEmpty() && clean[0] in '\u2800'..'\u28FF') return
        BotStats.track(clean)
        mainHandler.post {
            sink?.success(clean)
        }
    }
}

class BotForegroundService : Service() {

    companion object {
        const val CHANNEL_ID = "kirito_bot_persistent_channel"
        const val NOTIFICATION_ID = 4041
        const val ACTION_START = "com.kiritobot.app.action.START"
        const val ACTION_STOP = "com.kiritobot.app.action.STOP"
        const val ACTION_RESTART = "com.kiritobot.app.action.RESTART"

        const val EXTRA_RUNTIME_ROOT = "runtimeRoot"
        const val EXTRA_NODE_BINARY = "nodeBinary"
        const val EXTRA_ENTRY = "entry"
        const val EXTRA_DATA_DIR = "dataDir"

        @Volatile
        var isRunning: Boolean = false

        @Volatile
        private var processRef: Process? = null

        @Volatile
        private var workerRef: Thread? = null

        @Volatile
        private var restartRequested = false

        fun restart(): Boolean {
            if (!isRunning) return false
            restartRequested = true
            BotStats.restarts++
            BotStats.state = "Reiniciando"
            BotLogBus.emit("[SUPERVISOR] Reiniciando el bot...")
            val proc = processRef
            if (proc != null) proc.destroy() else workerRef?.interrupt()
            return true
        }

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
    private val ticker = object : Runnable {
        override fun run() {
            if (!isRunning) return
            refreshNotification()
            mainHandler.postDelayed(this, 2000L)
        }
    }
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

        if (intent?.action == ACTION_RESTART) {
            restart()
            return START_NOT_STICKY
        }

        createNotificationChannel()
        startForegroundCompat()
        acquireWakeLock()

        val runtimeRoot = intent?.getStringExtra(EXTRA_RUNTIME_ROOT) ?: ""
        val nodeBinary = intent?.getStringExtra(EXTRA_NODE_BINARY) ?: "runtime/bin/node"
        val entry = intent?.getStringExtra(EXTRA_ENTRY) ?: "bot/index.js"
        val dataDir = intent?.getStringExtra(EXTRA_DATA_DIR) ?: ""

        if (runtimeRoot.isNotEmpty() && !isRunning) {
            BotStats.startedAt = SystemClock.elapsedRealtime()
            BotStats.restarts = 0
            BotStats.state = "Conectando"
            BotStats.lastLine = ""
            launchSupervisor(runtimeRoot, nodeBinary, entry, dataDir)
            mainHandler.removeCallbacks(ticker)
            mainHandler.post(ticker)
        }
        return START_REDELIVER_INTENT
    }

    private fun startForegroundCompat() {
        val notification = buildNotification()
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
                restartRequested = false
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
                    if (shouldRun && !restartRequested) {
                        BotLogBus.emit("[SUPERVISOR] Excepción: ${e.message}")
                    }
                }

                processRef = null
                if (!shouldRun || id != generation) break
                if (restartRequested) {
                    attempt = 0
                    continue
                }
                BotStats.state = "Reintentando"
                BotStats.restarts++
                val backoffMs = (attempt * 3000L).coerceAtMost(30000L)
                BotLogBus.emit("[SUPERVISOR] Reintentando en ${backoffMs / 1000}s")
                try {
                    Thread.sleep(backoffMs)
                } catch (_: InterruptedException) {
                    if (!restartRequested) break
                    attempt = 0
                }
            }

            if (id == generation) {
                isRunning = false
                releaseWakeLock()
            }
        }
        thread.isDaemon = true
        workerThread = thread
        workerRef = thread
        thread.start()
    }

    private fun stopBotProcess() {
        val wasRunning = isRunning
        shouldRun = false
        isRunning = false
        generation++
        mainHandler.removeCallbacks(ticker)
        BotStats.startedAt = 0L
        BotStats.state = "Detenido"
        restartRequested = false
        workerRef = null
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
        wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "KiritoBot::WifiLock").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun acquireWakeLock() {
        acquireWifiLock()
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "KiritoBot::WakeLock").apply {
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
                "Kirito-Bot MD Persistente",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Mantiene activo el servicio en primer plano del bot."
                setShowBadge(false)
            }
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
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

        val restartIntent = Intent(this, BotForegroundService::class.java).apply {
            action = ACTION_RESTART
        }
        val pendingRestart = PendingIntent.getService(
            this,
            2,
            restartIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val up = BotStats.uptimeSeconds()
        val time = String.format("%02d:%02d:%02d", up / 3600, (up % 3600) / 60, up % 60)
        val summary = "Activo $time · ${BotStats.ramMb()} MB · Reinicios ${BotStats.restarts}"

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat)
            .setColor(0xFFFF7A00.toInt())
            .setContentTitle("Kirito-Bot MD · ${BotStats.state}")
            .setContentText(summary)
            .setStyle(NotificationCompat.BigTextStyle().bigText("$summary\n${BotStats.lastLine}"))
            .setContentIntent(pendingOpen)
            .setOngoing(true)
            .setShowWhen(false)
            .setOnlyAlertOnce(true)
            .addAction(android.R.drawable.ic_popup_sync, "Reiniciar", pendingRestart)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Detener", pendingStop)
            .build()
    }

    private fun refreshNotification() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(NOTIFICATION_ID, buildNotification())
    }

    override fun onDestroy() {
        stopBotProcess()
        super.onDestroy()
    }
}
