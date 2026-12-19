/// `app_setting` 的键名集中管理，避免 UI 与数据层各写一份字符串。
library;

abstract final class SettingKeys {
  static const boldMode = 'definition.bold_mode';
  static const dayStartHour = 'review.day_start_hour';
  static const ttsEnabled = 'tts.enabled';
  static const ttsRate = 'tts.rate';
  static const ttsLocale = 'tts.voice_locale';

  /// 最近一次导出/备份时间（ISO8601）与当时的词数。
  static const lastExportAt = 'backup.last_export_at';
  static const wordsAtLastExport = 'backup.words_at_last_export';

  /// 每日自动备份的日期键（yyyy-MM-dd），一天只备份一次。
  static const lastAutoBackupAt = 'backup.last_auto_backup_at';

  /// 「数据只存在这台设备」提示是否已展示。
  static const storageNoticeShown = 'storage.notice_shown';

  /// 备份提醒当天已关闭的日期键。
  static const backupReminderDismissedOn = 'backup.reminder_dismissed_on';

  /// 每日提醒（06 文档 §C）。
  static const reminderEnabled = 'reminder.enabled';
  static const reminderMode = 'reminder.mode';
  static const reminderHour = 'reminder.hour';
  static const reminderMinute = 'reminder.minute';
  static const reminderOnlyWhenPending = 'reminder.only_when_pending';

  /// 版本检查与提示频率（06 文档 §B）。
  static const updateLastCheckAt = 'update.last_check_at';
  static const updateLastPromptCode = 'update.last_prompt_code';
  static const updateLastPromptAt = 'update.last_prompt_at';

  /// 词书库/搜索加入官方考试词书时上次选的版本（full / core）。
  static const lastOfficialEdition = 'library.last_edition';
}
