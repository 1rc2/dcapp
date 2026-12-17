import 'reminder_settings.dart';

enum ReminderApplyStatus {
  /// 已登记调度（普通通知或闹钟）。
  scheduled,

  /// 用户关闭了提醒，已取消全部调度。
  disabled,

  /// 通知权限被拒：开关回弹为关，设置页显示黄条。
  notificationDenied,

  /// 精确闹钟权限没给，自动降级为普通通知。
  downgraded,

  /// 当前平台没有原生提醒实现。
  unsupported,
}

class ReminderApplyResult {
  const ReminderApplyResult({
    required this.status,
    required this.settings,
    this.exactUsed = false,
  });

  final ReminderApplyStatus status;
  final ReminderSettings settings;
  final bool exactUsed;
}

/// 提醒设置 + 原生调度的端口。
abstract interface class ReminderController {
  Future<ReminderSettings> load();

  Future<ReminderApplyResult> apply(ReminderSettings settings);

  Future<ReminderPermissionInfo> permissions();

  Future<bool> requestNotificationPermission();

  Future<bool> requestExactAlarmPermission();

  Future<void> openNotificationSettings();

  Future<void> sendTest();

  Future<void> disable();
}

class ReminderPermissionInfo {
  const ReminderPermissionInfo({
    required this.notifications,
    required this.exactAlarms,
  });

  final bool notifications;
  final bool exactAlarms;
}
