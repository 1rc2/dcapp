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
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 原生能力桥：每日提醒、安装 APK、打开浏览器。
 *
 * 提醒走 AlarmManager + 通知（不依赖 WorkManager 依赖），
 * 普通通知用不精确闹钟（系统可能延迟），闹钟方式用精确闹钟（需用户授权）。
 */
class MainActivity : FlutterActivity() {
    private var pendingPermissionResult: MethodChannel.Result? = null

    /** 通知点击的目标页：冷启动先存着，等 Dart consume；前台时直接回调。 */
    private var pendingOpenTarget: String? = null
    private var channel: MethodChannel? = null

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
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !packageManager.canRequestPackageInstalls()
            ) {
                return "permission"
            }
            val file = File(path)
            if (!file.exists()) return "error"
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            "ok"
        } catch (_: Exception) {
            "error"
        }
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
        // App 已在前台：直接把目标推给 Dart，不用再走 consume。
        val target = openTargetOf(intent)
        if (target != null) {
            pendingOpenTarget = target
            channel?.invokeMethod("openTarget", target)
        }
    }

    private fun handleOpenIntent(intent: Intent?) {
        val target = openTargetOf(intent) ?: return
        pendingOpenTarget = target
    }

    private fun openTargetOf(intent: Intent?): String? {
        if (intent == null) return null
        return if (intent.getBooleanExtra(EXTRA_OPEN_PLAN, false)) "plan" else null
    }

    companion object {
        private const val CHANNEL = "wordbook/platform"
        private const val PERMISSION_REQUEST = 4301
        const val EXTRA_OPEN_PLAN = "open_plan"
    }
}
