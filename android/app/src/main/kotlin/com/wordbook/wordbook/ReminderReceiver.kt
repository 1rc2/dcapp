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
            // 只有开机能解释「提醒时间点设备是关着的」，此时补发一次；
            // 改时间/换时区/打开 App 都只排下一次，避免刚提醒完又立刻弹一条。
            Intent.ACTION_BOOT_COMPLETED,
            "android.intent.action.QUICKBOOT_POWERON" ->
                ReminderScheduler.rescheduleIfEnabled(context, allowCatchUp = true)
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED ->
                ReminderScheduler.rescheduleIfEnabled(context, allowCatchUp = false)
        }
    }
}
