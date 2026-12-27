package com.wordbook.wordbook

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.ServiceCompat
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Locale

/**
 * 应用内更新的后台下载服务。
 *
 * 为什么必须用前台服务：Flutter 的 Dart 下载在 App 切后台后会被引擎/系统挂起，
 * 用户切出去看两眼再回来下载就断了。前台服务是 Android 官方允许「切后台继续跑」
 * 的唯一正经途径，通知栏同时承担进度展示与暂停/继续/取消三个操作入口。
 *
 * 设计取舍：
 *   * 换源与断点续传沿用 Dart 侧既有语义：按直链 → 镜像顺序，单源 15s 无数据就换；
 *     换源不删文件，用 HTTP Range 接着下；服务端不认 Range（200）才从头写；
 *   * 每 1s 把已下载字节 fsync + 落 SharedPreferences，进程被杀后重新进入
 *     直接按文件实际长度续传，不会从头再来；
 *   * 完成一定过 sha1，不匹配删包整体重下一次，第二次仍失败报「校验失败」，
 *     绝不把坏包交给安装器；
 *   * 下载完成且 App 在前台时直接拉起系统安装器；在后台就发「点击安装」通知，
 *     点通知回到 App 后再拉起安装器（Android 10+ 不允许后台直接弹出安装界面）。
 */
class UpdateDownloadService : Service() {
    private var worker: Thread? = null
    private var spec: UpdateDownloadSpec? = null
    private var wakeLock: PowerManager.WakeLock? = null

    @Volatile
    private var pauseRequested = false

    @Volatile
    private var cancelRequested = false

    @Volatile
    private var running = false

    /** 主动收尾（暂停/完成/失败/取消）时不要被 onDestroy 再改写成「已暂停」。 */
    @Volatile
    private var finishedNormally = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        isAlive = true
        active = this
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START, ACTION_RESUME -> beginFromStoredSpec()
            ACTION_PAUSE -> {
                requestPause()
                if (!running) {
                    publish(UpdateDownloadStatus.PAUSED, force = true)
                    stopForegroundCompat(keepNotification = true)
                    stopSelf()
                }
            }
            ACTION_CANCEL -> {
                requestCancel()
                if (!running) finishCancelled()
            }
            else -> stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun beginFromStoredSpec() {
        val loaded = UpdateDownloadState.loadSpec(this)
        if (loaded == null) {
            stopSelf()
            return
        }
        spec = loaded
        pauseRequested = false
        cancelRequested = false
        finishedNormally = false
        // startForegroundService 之后必须在 5 秒内 startForeground，先挂上通知再干活。
        startForegroundCompat()
        if (worker?.isAlive == true) return
        running = true
        acquireWakeLock()
        publish(UpdateDownloadStatus.DOWNLOADING, force = true)
        worker = Thread({ downloadLoop(loaded) }, "update-download").also { it.start() }
    }

    /** 逐源下载 + 换源 + 校验，语义与 Dart 的 ResumableDownloader 保持一致。 */
    private fun downloadLoop(target: UpdateDownloadSpec) {
        val file = File(target.path)
        try {
            if (file.exists() && file.length() > target.size) {
                // 本地残留比清单还大，肯定不是同一份包。
                file.delete()
            }
            var checksumRetried = false
            var attempt = 0
            while (true) {
                if (pauseRequested) return finishPaused()
                if (cancelRequested) return finishCancelled()

                val alreadyComplete = file.exists() && target.size > 0 && file.length() == target.size
                var failure: String? = null
                if (!alreadyComplete) {
                    val sources = rotate(target.sources, target.startSource)
                    for ((index, url) in sources.withIndex()) {
                        if (pauseRequested) return finishPaused()
                        if (cancelRequested) return finishCancelled()
                        val realIndex = (target.startSource + index) % sources.size
                        try {
                            fetch(target, url, realIndex, sources.size)
                            failure = null
                            break
                        } catch (paused: PauseSignal) {
                            return finishPaused()
                        } catch (cancelled: CancelSignal) {
                            return finishCancelled()
                        } catch (error: Exception) {
                            failure = readableMessage(error)
                            if (!networkAvailable()) break
                        }
                    }
                }

                if (failure != null) {
                    // 换网/断网抖动：稍等再整轮重试，进度都在文件里，Range 会接上。
                    if (attempt < MAX_ATTEMPTS - 1 && networkAvailable()) {
                        attempt++
                        publish(UpdateDownloadStatus.DOWNLOADING, force = true, message = failure)
                        Thread.sleep(RETRY_DELAY_MS)
                        continue
                    }
                    return finishFailed(failure, "network")
                }

                publish(UpdateDownloadStatus.VERIFYING, force = true, received = file.length())
                if (verifySha1(file, target.sha1)) return finishReady()
                // 校验不过：文件不可信，删掉整体重下一次（只重试一次）。
                file.delete()
                if (!checksumRetried) {
                    checksumRetried = true
                    publish(UpdateDownloadStatus.DOWNLOADING, force = true, received = 0)
                    continue
                }
                return finishFailed("安装包校验失败（sha1 不匹配），已删除，请稍后重试。", "checksum")
            }
        } catch (cancelled: CancelSignal) {
            finishCancelled()
        } catch (paused: PauseSignal) {
            finishPaused()
        } catch (error: Exception) {
            finishFailed(readableMessage(error), "network")
        } finally {
            running = false
            releaseWakeLock()
        }
    }

    /** 从某个源续传；只有断点/取消会中断，网络错误一律抛 IOException 交给换源逻辑。 */
    private fun fetch(target: UpdateDownloadSpec, url: String, sourceIndex: Int, sourceCount: Int) {
        val file = File(target.path)
        val existing = if (file.exists()) file.length() else 0L
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = HEADER_TIMEOUT_MS
            readTimeout = STALL_TIMEOUT_MS
            instanceFollowRedirects = true
            requestMethod = "GET"
            // 安装包已是压缩格式，禁用传输压缩：否则 Content-Length / Range 对不上。
            setRequestProperty("Accept-Encoding", "identity")
            setRequestProperty("User-Agent", "wordbook-android")
            if (existing in 1 until target.size) setRequestProperty("Range", "bytes=$existing-")
        }
        try {
            var offset = existing
            var total = target.size
            var truncate = false
            when (val code = connection.responseCode) {
                HttpURLConnection.HTTP_PARTIAL -> {
                    contentRangeTotal(connection.getHeaderField("Content-Range"))?.let {
                        if (it > 0) total = it
                    }
                }
                HttpURLConnection.HTTP_OK -> {
                    // 服务端不支持 Range：只能从头写，进度会回退。
                    offset = 0
                    truncate = true
                    val length = connection.contentLengthLong
                    if (length > 0) total = length
                }
                416 -> {
                    file.delete()
                    throw IOException("下载缓存与服务器文件不一致，已重新开始。")
                }
                else -> throw IOException("下载源返回 HTTP $code，已换源。")
            }
            if (truncate && file.exists()) file.delete()

            RandomAccessFile(file, "rw").use { raf ->
                raf.seek(offset)
                var received = offset
                var windowBytes = 0L
                var windowStart = System.currentTimeMillis()
                var lastPublish = 0L
                var lastSync = System.currentTimeMillis()
                val buffer = ByteArray(BUFFER_SIZE)

                publish(
                    UpdateDownloadStatus.DOWNLOADING,
                    received = received,
                    total = total,
                    speed = 0.0,
                    sourceIndex = sourceIndex,
                    sourceCount = sourceCount,
                    force = true,
                )

                connection.inputStream.use { input ->
                    while (true) {
                        if (cancelRequested) throw CancelSignal()
                        if (pauseRequested) throw PauseSignal()
                        val read = input.read(buffer)
                        if (read <= 0) break
                        raf.write(buffer, 0, read)
                        received += read
                        windowBytes += read
                        val now = System.currentTimeMillis()
                        if (now - lastPublish >= PUBLISH_INTERVAL_MS) {
                            publish(
                                UpdateDownloadStatus.DOWNLOADING,
                                received = received,
                                total = total,
                                speed = speedOf(windowBytes, windowStart, now),
                                sourceIndex = sourceIndex,
                                sourceCount = sourceCount,
                            )
                            lastPublish = now
                            windowStart = now
                            windowBytes = 0
                        }
                        if (now - lastSync >= SYNC_INTERVAL_MS) {
                            // 落盘后才算数：进程被杀时已下载字节不会凭空消失。
                            raf.fd.sync()
                            lastSync = now
                        }
                    }
                }
                if (cancelRequested) throw CancelSignal()
                if (pauseRequested) throw PauseSignal()
                raf.fd.sync()
                publish(
                    UpdateDownloadStatus.DOWNLOADING,
                    received = received,
                    total = total,
                    speed = 0.0,
                    sourceIndex = sourceIndex,
                    sourceCount = sourceCount,
                )
                if (total > 0 && received < total) {
                    throw IOException("下载中断，已保留进度，可继续。")
                }
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun verifySha1(file: File, expected: String): Boolean {
        if (!file.exists() || file.length() <= 0) return false
        val digest = MessageDigest.getInstance("SHA-1")
        file.inputStream().use { input ->
            val buffer = ByteArray(VERIFY_BUFFER_SIZE)
            while (true) {
                if (cancelRequested) throw CancelSignal()
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        val actual = digest.digest().joinToString("") { byte ->
            "%02x".format(byte.toInt() and 0xff)
        }
        return actual.equals(expected, ignoreCase = true)
    }

    private fun finishPaused() {
        val target = spec
        val received = target?.let { File(it.path).length() } ?: 0L
        finishedNormally = true
        publish(UpdateDownloadStatus.PAUSED, received = received, speed = 0.0, force = true)
        stopForegroundCompat(keepNotification = true)
        stopSelf()
    }

    private fun finishCancelled() {
        finishedNormally = true
        spec?.let { runCatching { File(it.path).delete() } }
        publish(UpdateDownloadStatus.CANCELLED, received = 0, force = true)
        UpdateDownloadState.clear(this)
        notifications().cancel(NOTIFICATION_ID)
        stopForegroundCompat(keepNotification = false)
        stopSelf()
    }

    private fun finishFailed(message: String, kind: String) {
        val target = spec
        val received = target?.let { File(it.path).length() } ?: 0L
        finishedNormally = true
        publish(
            UpdateDownloadStatus.FAILED,
            received = received,
            speed = 0.0,
            message = message,
            kind = kind,
            force = true,
        )
        // 失败也要留着通知：用户可能是从通知栏点「继续」重试的。
        stopForegroundCompat(keepNotification = true)
        stopSelf()
    }

    private fun finishReady() {
        val target = spec ?: return
        finishedNormally = true
        if (!MainActivity.isVisible) {
            // 后台：Android 10+ 不允许后台直接弹安装界面，留一条「点击安装」通知。
            publish(UpdateDownloadStatus.READY, received = target.size, speed = 0.0, force = true)
            stopForegroundCompat(keepNotification = true)
            stopSelf()
            return
        }
        // 前台：直接进安装流程，通知用不上。
        stopForegroundCompat(keepNotification = false)
        val result = MainActivity.launchInstaller(this, target.path)
        val hint = when (result) {
            "ok" -> null
            "permission" -> "还没允许「安装未知应用」，系统安装器无法安装。可点「打开安装器」按提示授权，或用浏览器下载页安装。"
            else -> "系统安装器没能拉起，点「打开安装器」重试，或用浏览器下载页安装。"
        }
        publish(
            UpdateDownloadStatus.READY,
            received = target.size,
            speed = 0.0,
            message = hint,
            force = true,
        )
        notifications().cancel(NOTIFICATION_ID)
        stopSelf()
    }

    private fun requestPause() {
        pauseRequested = true
    }

    private fun requestCancel() {
        cancelRequested = true
    }

    // ---- 状态与通知 ----

    private fun publish(
        status: UpdateDownloadStatus,
        received: Long = 0,
        total: Long = 0,
        speed: Double = 0.0,
        sourceIndex: Int = 0,
        sourceCount: Int = 1,
        message: String? = null,
        kind: String? = null,
        force: Boolean = false,
    ) {
        val target = spec
        val realTotal = if (total > 0) total else target?.size ?: 0L
        val realReceived = if (received > 0) received else target?.let { File(it.path).length() } ?: 0L
        UpdateDownloadState.publish(
            context = this,
            status = status,
            received = realReceived,
            total = realTotal,
            speed = speed,
            sourceIndex = sourceIndex,
            sourceCount = sourceCount,
            sha1 = target?.sha1 ?: "",
            path = target?.path,
            message = message,
            kind = kind,
            forcePersist = force,
        )
        renderNotification(status, realReceived, realTotal, speed, sourceIndex, sourceCount, message)
    }

    private fun renderNotification(
        status: UpdateDownloadStatus,
        received: Long,
        total: Long,
        speed: Double,
        sourceIndex: Int,
        sourceCount: Int,
        message: String?,
    ) {
        notifications().notify(
            NOTIFICATION_ID,
            buildNotification(status, received, total, speed, sourceIndex, sourceCount, message),
        )
    }

    private fun buildNotification(
        status: UpdateDownloadStatus,
        received: Long,
        total: Long,
        speed: Double,
        sourceIndex: Int,
        sourceCount: Int,
        message: String?,
    ): Notification {
        val target = spec
        val version = target?.title?.takeIf { it.isNotBlank() } ?: "应用更新"
        val title = when (status) {
            UpdateDownloadStatus.DOWNLOADING -> "正在下载 $version"
            UpdateDownloadStatus.PAUSED -> "更新下载已暂停"
            UpdateDownloadStatus.VERIFYING -> "正在校验安装包"
            UpdateDownloadStatus.READY -> "更新包已下载完成"
            UpdateDownloadStatus.FAILED -> "更新下载失败"
            UpdateDownloadStatus.CANCELLED -> "已取消下载"
            UpdateDownloadStatus.IDLE -> "应用更新"
        }
        val text = when (status) {
            UpdateDownloadStatus.DOWNLOADING -> buildString {
                append(formatBytes(received))
                append(" / ")
                append(formatBytes(total))
                if (speed > 0) {
                    append(" · ")
                    append(formatSpeed(speed))
                    append(" · ")
                    append(formatRemaining(total, received, speed))
                }
                if (sourceCount > 1) {
                    append(" · 来源 ")
                    append(sourceIndex + 1)
                    append("/")
                    append(sourceCount)
                }
            }
            UpdateDownloadStatus.PAUSED -> "已下载 ${formatBytes(received)} / ${formatBytes(total)}，点「继续」接着下"
            UpdateDownloadStatus.VERIFYING -> "校验通过后会自动拉起安装"
            UpdateDownloadStatus.READY -> "$version 已就绪，点击安装"
            UpdateDownloadStatus.FAILED -> message ?: "下载中断，进度已保留，可以重试"
            UpdateDownloadStatus.CANCELLED -> "已删除未完成的安装包"
            UpdateDownloadStatus.IDLE -> ""
        }

        val contentIntent = PendingIntent.getActivity(
            this,
            REQUEST_OPEN,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra(MainActivity.EXTRA_OPEN_UPDATE, true)
                if (status == UpdateDownloadStatus.READY) {
                    putExtra(MainActivity.EXTRA_INSTALL_PATH, target?.path)
                }
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(contentIntent)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_PROGRESS)
        when (status) {
            UpdateDownloadStatus.DOWNLOADING -> {
                builder.setOngoing(true)
                if (total > 0) {
                    val progress = ((received * 1000) / total).toInt().coerceIn(0, 1000)
                    builder.setProgress(1000, progress, false)
                } else {
                    builder.setProgress(0, 0, true)
                }
                builder.addAction(action(REQUEST_PAUSE, "暂停", ACTION_PAUSE, foreground = false))
                builder.addAction(action(REQUEST_CANCEL, "取消", ACTION_CANCEL, foreground = false))
            }
            UpdateDownloadStatus.VERIFYING -> {
                builder.setOngoing(true)
                builder.setProgress(0, 0, true)
                builder.addAction(action(REQUEST_CANCEL, "取消", ACTION_CANCEL, foreground = false))
            }
            UpdateDownloadStatus.PAUSED, UpdateDownloadStatus.FAILED -> {
                builder.setOngoing(false)
                if (total > 0) {
                    builder.setProgress(1000, ((received * 1000) / total).toInt().coerceIn(0, 1000), false)
                }
                builder.addAction(action(REQUEST_RESUME, "继续", ACTION_RESUME, foreground = true))
                builder.addAction(action(REQUEST_CANCEL, "取消", ACTION_CANCEL, foreground = false))
            }
            UpdateDownloadStatus.READY -> builder.setAutoCancel(true)
            else -> builder.setAutoCancel(true)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    private fun action(
        requestCode: Int,
        label: String,
        action: String,
        foreground: Boolean,
    ): Notification.Action {
        val intent = Intent(this, UpdateDownloadService::class.java).apply {
            this.action = action
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val pending = if (foreground && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            PendingIntent.getForegroundService(this, requestCode, intent, flags)
        } else {
            PendingIntent.getService(this, requestCode, intent, flags)
        }
        return Notification.Action.Builder(
            android.R.drawable.stat_sys_download,
            label,
            pending,
        ).build()
    }

    private fun startForegroundCompat() {
        val target = spec
        val notification = buildNotification(
            UpdateDownloadStatus.DOWNLOADING,
            target?.let { File(it.path).length() } ?: 0L,
            target?.size ?: 0L,
            0.0,
            target?.startSource ?: 0,
            target?.sources?.size ?: 1,
            null,
        )
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        } else {
            0
        }
        ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, type)
    }

    private fun stopForegroundCompat(keepNotification: Boolean) {
        ServiceCompat.stopForeground(
            this,
            if (keepNotification) ServiceCompat.STOP_FOREGROUND_DETACH else ServiceCompat.STOP_FOREGROUND_REMOVE,
        )
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "应用更新下载",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "显示更新包的下载进度，可暂停、继续或取消"
            setShowBadge(false)
        }
        notifications().createNotificationChannel(channel)
    }

    private fun notifications() = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val power = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "wordbook:update_download").apply {
            setReferenceCounted(false)
            // 超时兜底：万一逻辑里漏了释放，也不会一直吊着 CPU。
            acquire(WAKE_LOCK_TIMEOUT_MS)
        }
    }

    private fun releaseWakeLock() {
        runCatching { if (wakeLock?.isHeld == true) wakeLock?.release() }
        wakeLock = null
    }

    private fun networkAvailable(): Boolean {
        return try {
            val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            manager.activeNetwork != null
        } catch (_: Exception) {
            true
        }
    }

    override fun onDestroy() {
        isAlive = false
        if (active === this) active = null
        if (running) {
            // 系统直接回收服务：把「下载中」改成「已暂停」，界面上别装成还在下。
            pauseRequested = true
            if (!finishedNormally) spec?.let { target ->
                val received = File(target.path).length()
                UpdateDownloadState.publish(
                    context = this,
                    status = UpdateDownloadStatus.PAUSED,
                    received = received,
                    total = target.size,
                    speed = 0.0,
                    sourceIndex = target.startSource,
                    sourceCount = target.sources.size,
                    sha1 = target.sha1,
                    path = target.path,
                    message = "下载被系统中断，进度已保留，可以继续。",
                    kind = null,
                    forcePersist = true,
                )
            }
        }
        releaseWakeLock()
        super.onDestroy()
    }

    private class PauseSignal : Exception()

    private class CancelSignal : Exception()

    companion object {
        const val ACTION_START = "com.wordbook.wordbook.UPDATE_DOWNLOAD_START"
        const val ACTION_PAUSE = "com.wordbook.wordbook.UPDATE_DOWNLOAD_PAUSE"
        const val ACTION_RESUME = "com.wordbook.wordbook.UPDATE_DOWNLOAD_RESUME"
        const val ACTION_CANCEL = "com.wordbook.wordbook.UPDATE_DOWNLOAD_CANCEL"

        private const val CHANNEL_ID = "update_download"
        private const val NOTIFICATION_ID = 4302
        private const val REQUEST_OPEN = 4320
        private const val REQUEST_PAUSE = 4321
        private const val REQUEST_RESUME = 4322
        private const val REQUEST_CANCEL = 4323

        private const val BUFFER_SIZE = 64 * 1024
        private const val VERIFY_BUFFER_SIZE = 128 * 1024
        private const val HEADER_TIMEOUT_MS = 15_000
        private const val STALL_TIMEOUT_MS = 15_000
        private const val PUBLISH_INTERVAL_MS = 500L
        private const val SYNC_INTERVAL_MS = 1_000L
        private const val RETRY_DELAY_MS = 1_500L
        private const val MAX_ATTEMPTS = 3
        private const val WAKE_LOCK_TIMEOUT_MS = 30 * 60 * 1000L

        @Volatile
        var isAlive = false
            private set

        @Volatile
        private var active: UpdateDownloadService? = null

        /** 建任务：写参数 → 拉起前台服务（服务自己负责 5s 内 startForeground）。 */
        fun start(context: Context, spec: UpdateDownloadSpec) {
            UpdateDownloadState.saveSpec(context, spec)
            val intent = Intent(context, UpdateDownloadService::class.java).apply {
                action = ACTION_START
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun pause(context: Context) {
            val service = active
            if (service != null && isAlive) {
                service.requestPause()
                return
            }
            // 服务已经不在：把落盘状态改成暂停即可，重新进入时可继续。
            val spec = UpdateDownloadState.loadSpec(context)
            if (spec != null) {
                UpdateDownloadState.publish(
                    context = context,
                    status = UpdateDownloadStatus.PAUSED,
                    received = File(spec.path).length(),
                    total = spec.size,
                    speed = 0.0,
                    sourceIndex = spec.startSource,
                    sourceCount = spec.sources.size,
                    sha1 = spec.sha1,
                    path = spec.path,
                    message = null,
                    kind = null,
                    forcePersist = true,
                )
            }
        }

        fun resume(context: Context) {
            val spec = UpdateDownloadState.loadSpec(context) ?: return
            val service = active
            if (service != null && isAlive) {
                service.pauseRequested = false
                service.beginFromStoredSpec()
                return
            }
            start(context, spec)
        }

        fun cancel(context: Context) {
            val service = active
            if (service != null && isAlive) {
                service.requestCancel()
                return
            }
            UpdateDownloadState.loadSpec(context)?.let { runCatching { File(it.path).delete() } }
            UpdateDownloadState.clear(context)
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(NOTIFICATION_ID)
        }

        private fun rotate(sources: List<String>, start: Int): List<String> {
            if (sources.isEmpty()) return emptyList()
            val index = start % sources.size
            return sources.subList(index, sources.size) + sources.subList(0, index)
        }

        private fun speedOf(bytes: Long, start: Long, end: Long): Double {
            val millis = end - start
            if (millis <= 0) return 0.0
            return bytes * 1000.0 / millis
        }

        private fun contentRangeTotal(header: String?): Long? {
            if (header == null) return null
            val slash = header.lastIndexOf('/')
            if (slash < 0 || slash == header.length - 1) return null
            return header.substring(slash + 1).trim().toLongOrNull()
        }

        private fun readableMessage(error: Exception): String {
            val message = error.message
            return when {
                message.isNullOrBlank() -> "下载中断，已保留进度，可以重试。"
                message.startsWith("下载源") || message.startsWith("下载缓存") || message.startsWith("下载中断") -> message
                else -> "下载中断（$message），已保留进度，可以重试。"
            }
        }

        fun formatBytes(bytes: Long): String {
            if (bytes >= 1024L * 1024L) {
                return String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
            }
            if (bytes >= 1024L) return "${bytes / 1024} KB"
            return "$bytes B"
        }

        private fun formatSpeed(speed: Double): String = "${formatBytes(speed.toLong())}/s"

        private fun formatRemaining(total: Long, received: Long, speed: Double): String {
            if (speed <= 0 || total <= received) return "正在估算…"
            val seconds = ((total - received) / speed).toLong()
            if (seconds < 60) return "剩余约 $seconds 秒"
            return "剩余约 ${(seconds + 59) / 60} 分钟"
        }
    }
}
