package com.wordbook.wordbook

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * 提醒触发与系统事件接收器。
 *
 * AlarmManager 的闹钟不持久化，重启后必须重设；改时间/换时区也要重算，
 * 否则会出现「昨晚改时区，今天不响」。
 */
class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ReminderScheduler.ACTION_TICK -> ReminderScheduler.deliver(context)
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            "android.intent.action.QUICKBOOT_POWERON" -> ReminderScheduler.rescheduleIfEnabled(context)
        }
    }
}
