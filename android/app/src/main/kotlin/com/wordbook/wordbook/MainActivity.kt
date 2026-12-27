package com.wordbook.wordbook

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 原生能力桥：每日提醒、安装 APK、打开浏览器、应用内更新的后台下载。
 *
 * 提醒走 AlarmManager + 通知（不依赖 WorkManager 依赖），
 * 普通通知用不精确闹钟（系统可能延迟），闹钟方式用精确闹钟（需用户授权）。
 *
 * 更新下载走前台服务（UpdateDownloadService）：切后台/锁屏继续下，
 * 这里的通道只负责下指令、推状态、以及「通知点进来后拉起安装器」。
 */
class MainActivity : FlutterActivity() {
    private var pendingPermissionResult: MethodChannel.Result? = null

    /** 通知点击的目标页：冷启动先存着，等 Dart consume；前台时直接回调。 */
    private var pendingOpenTarget: String? = null
    private var pendingInstallPath: String? = null
    private var channel: MethodChannel? = null
    private var eventSink: EventChannel.EventSink? = null

    /** 下载状态监听器：只在 Dart 订阅期间存在。 */
    private val downloadListener: (Map<String, Any?>) -> Unit = { snapshot ->
        eventSink?.success(snapshot)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "consumeOpenTarget" -> {
                    val target = pendingOpenTarget
                    pendingOpenTarget = null
                    result.success(target)
                }
                "notificationPermission" -> result.success(hasNotificationPermission())
                "requestNotificationPermission" -> requestNotificationPermission(result)
                "canScheduleExactAlarms" -> result.success(canScheduleExactAlarms())
                "requestExactAlarmPermission" -> result.success(openExactAlarmSettings())
                "openNotificationSettings" -> {
                    openNotificationSettings()
                    result.success(null)
                }
                "scheduleReminder" -> {
                    val hour = call.argument<Int>("hour") ?: 20
                    val minute = call.argument<Int>("minute") ?: 30
                    val exact = call.argument<Boolean>("exact") ?: false
                    val onlyWhenPending = call.argument<Boolean>("onlyWhenPending") ?: true
                    result.success(
                        ReminderScheduler.schedule(this, hour, minute, exact, onlyWhenPending),
                    )
                }
                "cancelReminder" -> {
                    ReminderScheduler.cancel(this)
                    result.success(null)
                }
                "showTestReminder" -> {
                    ReminderScheduler.showTest(this)
                    result.success(null)
                }
                "supportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                "installApk" -> result.success(installApk(call.argument<String>("path")))
                "openUrl" -> result.success(openUrl(call.argument<String>("url")))
                else -> result.notImplemented()
            }
        }
        bindDownloadChannel(flutterEngine)
    }

    /** 后台下载通道：指令走 MethodChannel，状态走 EventChannel。 */
    private fun bindDownloadChannel(flutterEngine: FlutterEngine) {
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, DOWNLOAD_EVENTS).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
                    eventSink = sink
                    UpdateDownloadState.listen(downloadListener)
                    eventSink?.success(UpdateDownloadState.snapshot(this@MainActivity))
                }

                override fun onCancel(arguments: Any?) {
                    UpdateDownloadState.unlisten(downloadListener)
                    eventSink = null
                }
            },
        )
        MethodChannel(messenger, DOWNLOAD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(true)
                "start" -> result.success(startBackgroundDownload(call))
                "pause" -> {
                    UpdateDownloadService.pause(this)
                    result.success(null)
                }
                "resume" -> {
                    val spec = UpdateDownloadState.loadSpec(this)
                    if (spec == null) {
                        result.success(false)
                    } else {
                        UpdateDownloadService.resume(this)
                        result.success(true)
                    }
                }
                "cancel" -> {
                    UpdateDownloadService.cancel(this)
                    result.success(null)
                }
                "status" -> result.success(UpdateDownloadState.snapshot(this))
                else -> result.notImplemented()
            }
        }
    }

    private fun startBackgroundDownload(call: MethodCall): Boolean {
        val path = call.argument<String>("path")
        val sources = call.argument<List<String>>("sources")
        val sha1 = call.argument<String>("sha1")
        val size = call.argument<Number>("size")?.toLong() ?: 0L
        val startSource = call.argument<Int>("startSource") ?: 0
        if (path.isNullOrEmpty() || sources.isNullOrEmpty() || sha1.isNullOrEmpty() || size <= 0) {
            return false
        }
        return try {
            UpdateDownloadService.start(
                this,
                UpdateDownloadSpec(
                    sources = sources,
                    path = path,
                    sha1 = sha1,
                    size = size,
                    startSource = startSource,
                    title = call.argument<String>("title") ?: "应用更新",
                ),
            )
            true
        } catch (_: Exception) {
            // 系统不让起前台服务（后台限制/被安全软件拦）：让 Dart 回退应用内下载。
            false
        }
    }

    private fun hasNotificationPermission(): Boolean {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
            return granted && manager.areNotificationsEnabled()
        }
        return manager.areNotificationsEnabled()
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            pendingPermissionResult = result
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), PERMISSION_REQUEST)
            return
        }
        // 12 及以下没有运行时权限；如果通知被系统关掉，直接带用户去设置。
        if (!hasNotificationPermission()) openNotificationSettings()
        result.success(hasNotificationPermission())
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST) {
            pendingPermissionResult?.success(hasNotificationPermission())
            pendingPermissionResult = null
        }
    }

    private fun canScheduleExactAlarms(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val manager = getSystemService(Context.ALARM_SERVICE) as AlarmManager
        return manager.canScheduleExactAlarms()
    }

    private fun openExactAlarmSettings(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                startActivity(
                    Intent(
                        Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                        Uri.parse("package:$packageName"),
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            } catch (_: Exception) {
                // 个别系统没有这个页面，回落到应用详情页。
                openAppSettings()
            }
        }
        return canScheduleExactAlarms()
    }

    private fun openNotificationSettings() {
        try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:$packageName"))
            }
            startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: Exception) {
            openAppSettings()
        }
    }

    private fun openAppSettings() {
        try {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:$packageName"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (_: Exception) {
            // 打不开设置就只能提示用户手动去找，不崩溃。
        }
    }

    private fun installApk(path: String?): String {
        if (path.isNullOrEmpty()) return "error"
        return launchInstaller(this, path)
    }

    private fun openUrl(url: String?): String {
        if (url.isNullOrEmpty()) return "error"
        return try {
            startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse(url))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            "ok"
        } catch (_: Exception) {
            "error"
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleOpenIntent(intent)
        // 打开 App 时顺手校正一次：时区/时间被改过或系统清掉闹钟后能恢复。
        ReminderScheduler.rescheduleIfEnabled(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleOpenIntent(intent)
        // App 已在前台：直接把目标推给 Dart，不用再走 consume。
        val target = openTargetOf(intent)
        if (target != null) {
            channel?.invokeMethod("openTarget", target)
        }
        // 已在前台时不会再走 onResume，这里补一次「点通知安装」。
        consumePendingInstall()
    }

    override fun onResume() {
        super.onResume()
        isVisible = true
        consumePendingInstall()
    }

    override fun onPause() {
        isVisible = false
        super.onPause()
    }

    /** 下载完成时 App 在后台只能发通知；点通知回来在这里把安装器拉起来。 */
    private fun consumePendingInstall() {
        val installPath = pendingInstallPath ?: return
        pendingInstallPath = null
        installApk(installPath)
    }

    private fun handleOpenIntent(intent: Intent?) {
        if (intent == null) return
        val installPath = intent.getStringExtra(EXTRA_INSTALL_PATH)
        if (!installPath.isNullOrEmpty()) pendingInstallPath = installPath
        val target = openTargetOf(intent) ?: return
        pendingOpenTarget = target
    }

    private fun openTargetOf(intent: Intent?): String? {
        if (intent == null) return null
        return when {
            intent.getBooleanExtra(EXTRA_OPEN_PLAN, false) -> "plan"
            intent.getBooleanExtra(EXTRA_OPEN_UPDATE, false) -> "update"
            else -> null
        }
    }

    companion object {
        private const val CHANNEL = "wordbook/platform"
        private const val DOWNLOAD_CHANNEL = "wordbook/update_download"
        private const val DOWNLOAD_EVENTS = "wordbook/update_download/events"
        private const val PERMISSION_REQUEST = 4301
        const val EXTRA_OPEN_PLAN = "open_plan"
        const val EXTRA_OPEN_UPDATE = "open_update"
        const val EXTRA_INSTALL_PATH = "install_apk_path"

        /** App 是否在前台：前台服务据此决定「直接装」还是「发通知等用户点」。 */
        @Volatile
        var isVisible = false
            private set

        /** 供前台服务复用：下载完成后直接拉起系统安装器。 */
        fun launchInstaller(context: Context, path: String): String {
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                    !context.packageManager.canRequestPackageInstalls()
                ) {
                    return "permission"
                }
                val file = File(path)
                if (!file.exists()) return "error"
                val uri = FileProvider.getUriForFile(
                    context,
                    "${context.packageName}.fileprovider",
                    file,
                )
                val intent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, "application/vnd.android.package-archive")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(intent)
                "ok"
            } catch (_: Exception) {
                "error"
            }
        }
    }
}
