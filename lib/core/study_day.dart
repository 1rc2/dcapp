/// 学习日工具：本地时间按「日界线小时」切日（默认 04:00）。
///
/// 为什么不是自然日：凌晨 1 点背单词属于前一天的任务，若按 00:00 切日，
/// 用户跨零点会被判定为「新的一天」，复习队列瞬间重置。
library;

/// 默认日界线：04:00。
const int defaultStudyDayStartHour = 4;

/// 返回 [moment] 所属学习日的起点（本地时间）。
DateTime studyDayStart(
  DateTime moment, {
  int dayStartHour = defaultStudyDayStartHour,
}) {
  final local = moment.toLocal();
  final todayStart = DateTime(local.year, local.month, local.day, dayStartHour);
  if (!local.isBefore(todayStart)) return todayStart;
  // 用「日历减一天」而不是减 24 小时：跨夏令时切换时 24 小时不等于一天，
  // 减 24h 会把日界线算错一小时。
  return DateTime(local.year, local.month, local.day - 1, dayStartHour);
}

/// 返回 [moment] 所属学习日的键：`yyyy-MM-dd`。
/// 落库到 `review_log.reviewed_day`，统计与打卡都按这个键聚合。
String studyDayKey(
  DateTime moment, {
  int dayStartHour = defaultStudyDayStartHour,
}) {
  final start = studyDayStart(moment, dayStartHour: dayStartHour);
  return formatStudyDay(start);
}

/// 只格式化年月日，不做时区转换。
String formatStudyDay(DateTime day) {
  final month = day.month.toString().padLeft(2, '0');
  final date = day.day.toString().padLeft(2, '0');
  return '${day.year.toString().padLeft(4, '0')}-$month-$date';
}

/// 解析 `yyyy-MM-dd`，失败返回 null。
DateTime? parseStudyDay(String value) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
  if (match == null) return null;
  final year = int.tryParse(match.group(1)!);
  final month = int.tryParse(match.group(2)!);
  final day = int.tryParse(match.group(3)!);
  if (year == null || month == null || day == null) return null;
  final parsed = DateTime(year, month, day);
  // 防止 2026-02-31 这类非法日期被 DateTime 自动进位
  if (parsed.year != year || parsed.month != month || parsed.day != day) {
    return null;
  }
  return parsed;
}
