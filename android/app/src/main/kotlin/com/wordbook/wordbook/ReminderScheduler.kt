package com.wordbook.wordbook

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.os.Build
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/**
 * 每日提醒调度。
 *
 * 设计取舍（06 文档 §C）：
 *   * 普通通知用 `setAndAllowWhileIdle`，不需要特殊权限，系统可能延迟十几分钟；
 *   * 闹钟方式用 `setExactAndAllowWhileIdle`，需要 Android 12+ 的「闹钟和提醒」授权；
 *   * 不做全屏 Intent，不申请 USE_EXACT_ALARM（学习类应用属滥用）；
 *   * 每次触发后立刻排下一天，BOOT_COMPLETED / 改时间 / 换时区都会重排。
 */
object ReminderScheduler {
    const val ACTION_TICK = "com.wordbook.wordbook.REMINDER_TICK"

    private const val PREFS = "wordbook_reminder"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_HOUR = "hour"
    private const val KEY_MINUTE = "minute"
    private const val KEY_EXACT_USED = "exact_used"
    private const val KEY_ONLY_PENDING = "only_pending"
    private const val KEY_LAST_DELIVERED_DAY = "last_delivered_day"
    private const val REQUEST_CODE = 4310
    private const val NOTIFICATION_ID = 4301
    private const val CHANNEL_NORMAL = "study_reminder_normal"
    private const val CHANNEL_ALARM = "study_reminder_alarm"

    fun schedule(
        context: Context,
        hour: Int,
        minute: Int,
        exact: Boolean,
        onlyWhenPending: Boolean,
    ): Boolean {
        val usedExact = exact && canScheduleExact(context)
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putBoolean(KEY_ENABLED, true)
            .putInt(KEY_HOUR, hour)
            .putInt(KEY_MINUTE, minute)
            .putBoolean(KEY_EXACT_USED, usedExact)
            .putBoolean(KEY_ONLY_PENDING, onlyWhenPending)
            .apply()
        scheduleNext(context, hour, minute, usedExact)
        return usedExact
    }

    fun cancel(context: Context) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putBoolean(KEY_ENABLED, false)
            .apply()
        val manager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        manager.cancel(pendingIntent(context))
        val notificationManager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        notificationManager.cancel(NOTIFICATION_ID)
    }

    /**
     * 开机 / 改时间 / 换时区后重排；未开启或权限被收回时按普通通知降级。
     *
     * [allowCatchUp] 只在「开机」时为 true：关机期间错过的提醒补发一次。
     * 其它入口（改时区、打开 App）一律排下一次，避免刚提醒完又立刻弹一条。
     */
    fun rescheduleIfEnabled(context: Context, allowCatchUp: Boolean = false) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (!prefs.getBoolean(KEY_ENABLED, false)) return
        val hour = prefs.getInt(KEY_HOUR, 20)
        val minute = prefs.getInt(KEY_MINUTE, 30)
        val exact = prefs.getBoolean(KEY_EXACT_USED, false) && canScheduleExact(context)
        // 同一天已经提醒过就不再补发：否则「20:30 提醒过，21:00 重启手机」
        // 会命中 3 小时补发窗口，又弹一条。
        val alreadyDeliveredToday =
            prefs.getString(KEY_LAST_DELIVERED_DAY, null) == studyDayKey()
        val catchUp = allowCatchUp && !alreadyDeliveredToday
        prefs.edit().putBoolean(KEY_EXACT_USED, exact).apply()
        scheduleNext(context, hour, minute, exact, catchUp)
    }

    fun deliver(context: Context) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (!prefs.getBoolean(KEY_ENABLED, false)) return
        prefs.edit().putString(KEY_LAST_DELIVERED_DAY, studyDayKey()).apply()
        val onlyPending = prefs.getBoolean(KEY_ONLY_PENDING, true)
        val counts = queryCounts(context)
        if (onlyPending && counts.first == 0 && counts.second == 0) {
            // 今天已完成：不发；仍要排下一天，否则明天就断了。
        } else {
            show(context, buildMessage(counts.first, counts.second), prefs.getBoolean(KEY_EXACT_USED, false))
        }
        val hour = prefs.getInt(KEY_HOUR, 20)
        val minute = prefs.getInt(KEY_MINUTE, 30)
        // 提醒已经发出去了，下一次必须是「明天这个点」。
        // 若这里仍允许补发，下一次触发时间会算成 now+1s，形成每秒重复提醒的死循环。
        scheduleNext(context, hour, minute, prefs.getBoolean(KEY_EXACT_USED, false), catchUp = false)
    }

    fun showTest(context: Context) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        show(context, "这是一条测试提醒，提醒功能正常。", prefs.getBoolean(KEY_EXACT_USED, false))
    }

    private fun scheduleNext(
        context: Context,
        hour: Int,
        minute: Int,
        exact: Boolean,
        catchUp: Boolean = false,
    ) {
        val manager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val pi = pendingIntent(context)
        manager.cancel(pi)
        val triggerAt = nextTriggerMillis(hour, minute, catchUp)
        if (exact && canScheduleExact(context)) {
            manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pi)
        } else {
            // 不精确：省电模式下系统可能延迟十几分钟，文案里已说明「约」。
            manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pi)
        }
    }

    /**
     * 下一次触发时间：
     *   * 今天的时间还没到 → 今天；
     *   * 已过但不超过 3 小时且允许补发 → 立即补发一次（关机/深度休眠错过）；
     *   * 其它情况 → 明天，避免深夜打扰。
     *
     * [catchUp] 必须在「提醒发出之后」传 false，否则会把自己刚发的提醒又排成
     * 1 秒后的下一次，陷入每秒弹一次的死循环。
     */
    private fun nextTriggerMillis(hour: Int, minute: Int, catchUp: Boolean): Long {
        val now = System.currentTimeMillis()
        val today = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val target = today.timeInMillis
        if (target > now) return target
        if (catchUp && now - target <= 3 * 60 * 60 * 1000L) return now + 1000L
        today.add(Calendar.DAY_OF_YEAR, 1)
        return today.timeInMillis
    }

    private fun pendingIntent(context: Context): PendingIntent {
        val intent = Intent(context, ReminderReceiver::class.java).apply {
            action = ACTION_TICK
        }
        return PendingIntent.getBroadcast(
            context,
            REQUEST_CODE,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun canScheduleExact(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val manager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        return manager.canScheduleExactAlarms()
    }

    private fun buildMessage(reviews: Int, news: Int): String {
        return when {
            reviews > 0 && news > 0 -> "今天还有 $reviews 个词要复习、$news 个新词没学"
            reviews > 0 -> "今天还有 $reviews 个词要复习"
            news > 0 -> "今天还有 $news 个新词没学"
            else -> "今天的任务已完成，想加练可以再开一局。"
        }
    }

    /**
     * 直接以只读方式打开 Flutter 的 SQLite 库取计划数字，保证和计划页一致。
     * 任何异常都回落到通用文案（不因为读库失败就不提醒）。
     */
    private fun queryCounts(context: Context): Pair<Int, Int> {
        return try {
            val path = context.getDatabasePath("wordbook.db")
            if (!path.exists()) return 0 to 0
            SQLiteDatabase.openDatabase(path.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
                val now = System.currentTimeMillis()
                val reviews = db.rawQuery(
                    """SELECT COUNT(*) FROM word_item i
                       JOIN word_book b ON b.id = i.word_book_id
                       WHERE i.deleted_at IS NULL AND b.deleted_at IS NULL AND b.state = 'active'
                         AND i.next_review_at IS NOT NULL AND i.next_review_at <= ?""",
                    arrayOf(now.toString()),
                ).use { cursor -> if (cursor.moveToFirst()) cursor.getInt(0) else 0 }

                val dayKey = studyDayKey()
                val news = db.rawQuery(
                    """SELECT COALESCE(SUM(MAX(0, b.daily_new_limit - COALESCE(l.c, 0))), 0)
                       FROM word_book b
                       LEFT JOIN (
                         SELECT r.word_book_id AS bid, COUNT(DISTINCT r.word_item_id) AS c
                         FROM review_log r
                         WHERE r.reviewed_day = ? AND r.is_new = 1
                         GROUP BY r.word_book_id
                       ) l ON l.bid = b.id
                       WHERE b.deleted_at IS NULL AND b.state = 'active'""",
                    arrayOf(dayKey),
                ).use { cursor -> if (cursor.moveToFirst()) cursor.getInt(0) else 0 }
                reviews to news
            }
        } catch (_: Exception) {
            0 to 0
        }
    }

    /** 学习日键：本地时间减 4 小时后的日期，与 Dart 的 04:00 切日一致。 */
    private fun studyDayKey(): String {
        val calendar = Calendar.getInstance()
        calendar.add(Calendar.HOUR_OF_DAY, -4)
        return SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date(calendar.timeInMillis))
    }

    private fun show(context: Context, message: String, highPriority: Boolean) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channelId = if (highPriority) CHANNEL_ALARM else CHANNEL_NORMAL
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val importance = if (highPriority) {
                NotificationManager.IMPORTANCE_HIGH
            } else {
                NotificationManager.IMPORTANCE_DEFAULT
            }
            val channel = NotificationChannel(
                channelId,
                if (highPriority) "学习提醒（闹钟）" else "学习提醒",
                importance,
            ).apply {
                description = "每天提醒你复习单词，不发广告"
                if (highPriority) enableVibration(true)
            }
            manager.createNotificationChannel(channel)
        }
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            // 点通知直接落到「计划」页，不要求用户再找。
            putExtra(MainActivity.EXTRA_OPEN_PLAN, true)
        }
        val contentIntent = PendingIntent.getActivity(
            context,
            REQUEST_CODE,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        builder
            .setSmallIcon(android.R.drawable.ic_popup_reminder)
            .setContentTitle("该复习单词了")
            .setContentText(message)
            .setStyle(Notification.BigTextStyle().bigText(message))
            .setContentIntent(contentIntent)
            .setAutoCancel(true)
        if (highPriority) {
            @Suppress("DEPRECATION")
            builder.setDefaults(Notification.DEFAULT_SOUND or Notification.DEFAULT_VIBRATE)
        }
        manager.notify(NOTIFICATION_ID, builder.build())
    }
}
