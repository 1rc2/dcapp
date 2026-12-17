/// 每日提醒设置与文案（纯 Dart，可单测）。
///
/// 口径（06 文档 §C）：
///   * 默认关闭、默认普通通知、默认 20:30；
///   * 提醒里的「今天」按 04:00 学习日算，数字与计划页同源；
///   * 普通通知约 20:30（系统可能延迟），闹钟方式才是准点。
library;

enum ReminderMode {
  notification('notification', '普通通知'),
  alarm('alarm', '闹钟（精确到点）');

  const ReminderMode(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static ReminderMode fromDb(String? value) =>
      value == ReminderMode.alarm.dbValue
      ? ReminderMode.alarm
      : ReminderMode.notification;
}

class ReminderSettings {
  const ReminderSettings({
    this.enabled = false,
    this.mode = ReminderMode.notification,
    this.hour = 20,
    this.minute = 30,
    this.onlyWhenPending = true,
  });

  final bool enabled;
  final ReminderMode mode;
  final int hour;
  final int minute;

  /// 只在有到期复习或未完成新词时提醒；关闭则每天固定提醒一次。
  final bool onlyWhenPending;

  static const ReminderSettings defaults = ReminderSettings();

  String get timeLabel =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  String get scheduleLabel =>
      mode == ReminderMode.alarm ? '每天 $timeLabel 准点响铃' : '每天约 $timeLabel 提醒';

  String get modeLabelWithDowngrade =>
      mode == ReminderMode.alarm ? '闹钟（精确到点）' : '普通通知';

  ReminderSettings copyWith({
    bool? enabled,
    ReminderMode? mode,
    int? hour,
    int? minute,
    bool? onlyWhenPending,
  }) {
    return ReminderSettings(
      enabled: enabled ?? this.enabled,
      mode: mode ?? this.mode,
      hour: hour ?? this.hour,
      minute: minute ?? this.minute,
      onlyWhenPending: onlyWhenPending ?? this.onlyWhenPending,
    );
  }

  /// 时间选择器步进 5 分钟：把用户选的任意分钟吸到最近的 5 分钟刻度。
  static (int, int) roundToStep(int hour, int minute) {
    final rounded = ((minute + 2) ~/ 5) * 5;
    if (rounded >= 60) return ((hour + 1) % 24, 0);
    return (hour, rounded);
  }

  /// 设置页预览 / 通知正文。数字取计划页同源数据。
  String message({required int reviews, required int newWords}) {
    if (reviews > 0 && newWords > 0) {
      return '今天还有 $reviews 个词要复习、$newWords 个新词没学';
    }
    if (reviews > 0) return '今天还有 $reviews 个词要复习';
    if (newWords > 0) return '今天还有 $newWords 个新词没学';
    return '今天的任务已完成，想加练可以再开一局。';
  }

  String preview({required int reviews, required int newWords}) =>
      '$scheduleLabel：${message(reviews: reviews, newWords: newWords)}';

  Map<String, String> toStored() => {
    'enabled': enabled ? '1' : '0',
    'mode': mode.dbValue,
    'hour': '$hour',
    'minute': '$minute',
    'onlyWhenPending': onlyWhenPending ? '1' : '0',
  };
}
