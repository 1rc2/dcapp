import '../../core/settings_keys.dart';
import '../../domain/reminder/reminder_controller.dart';
import '../../domain/reminder/reminder_settings.dart';
import '../../domain/repositories/repositories.dart';
import '../../platform/reminder/reminder_channel.dart';

/// 提醒设置 + 原生调度的编排。
///
/// 顺序很重要：先确认通知权限，再决定是否降级精确闹钟，最后才登记调度。
/// 任何一步失败都返回明确状态，让设置页显示黄条，而不是「看起来开着但不响」。
class ReminderService implements ReminderController {
  ReminderService({
    required SettingsRepository settings,
    ReminderChannel channel = const ReminderChannel(),
  }) : _settings = settings,
       _channel = channel;

  final SettingsRepository _settings;
  final ReminderChannel _channel;

  @override
  Future<ReminderSettings> load() async {
    final enabled = await _settings.readBool(
      SettingKeys.reminderEnabled,
      fallback: false,
    );
    final mode = ReminderMode.fromDb(
      await _settings.read(SettingKeys.reminderMode),
    );
    final hour = (await _settings.readInt(
      SettingKeys.reminderHour,
      fallback: 20,
    )).clamp(0, 23);
    final minute = (await _settings.readInt(
      SettingKeys.reminderMinute,
      fallback: 30,
    )).clamp(0, 59);
    final onlyPending = await _settings.readBool(
      SettingKeys.reminderOnlyWhenPending,
      fallback: true,
    );
    return ReminderSettings(
      enabled: enabled,
      mode: mode,
      hour: hour,
      minute: minute,
      onlyWhenPending: onlyPending,
    );
  }

  @override
  Future<ReminderApplyResult> apply(ReminderSettings settings) async {
    if (!settings.enabled) {
      await _channel.cancel();
      await _persist(settings);
      return ReminderApplyResult(
        status: ReminderApplyStatus.disabled,
        settings: settings,
      );
    }

    try {
      var granted = await _channel.notificationPermission();
      if (!granted) {
        granted = await _channel.requestNotificationPermission();
      }
      if (!granted) {
        // 权限被拒：开关回弹为关，但保留时间设置，用户下次可以直接再开。
        final disabled = settings.copyWith(enabled: false);
        await _persist(disabled);
        return ReminderApplyResult(
          status: ReminderApplyStatus.notificationDenied,
          settings: disabled,
        );
      }

      var mode = settings.mode;
      final exact =
          mode == ReminderMode.alarm && await _channel.canScheduleExactAlarms();
      var downgraded = false;
      if (mode == ReminderMode.alarm && !exact) {
        mode = ReminderMode.notification;
        downgraded = true;
      }

      final actualExact = await _channel.schedule(
        hour: settings.hour,
        minute: settings.minute,
        exact: exact,
        onlyWhenPending: settings.onlyWhenPending,
      );
      final applied = settings.copyWith(
        mode: exact && actualExact ? ReminderMode.alarm : mode,
      );
      await _persist(applied);
      return ReminderApplyResult(
        status: downgraded
            ? ReminderApplyStatus.downgraded
            : ReminderApplyStatus.scheduled,
        settings: applied,
        exactUsed: actualExact,
      );
    } on ReminderUnsupported {
      await _persist(settings.copyWith(enabled: false));
      return ReminderApplyResult(
        status: ReminderApplyStatus.unsupported,
        settings: settings.copyWith(enabled: false),
      );
    }
  }

  @override
  Future<ReminderPermissionInfo> permissions() async {
    try {
      return ReminderPermissionInfo(
        notifications: await _channel.notificationPermission(),
        exactAlarms: await _channel.canScheduleExactAlarms(),
      );
    } on ReminderUnsupported {
      return const ReminderPermissionInfo(
        notifications: false,
        exactAlarms: false,
      );
    }
  }

  @override
  Future<bool> requestNotificationPermission() async {
    try {
      return await _channel.requestNotificationPermission();
    } on ReminderUnsupported {
      return false;
    }
  }

  @override
  Future<bool> requestExactAlarmPermission() async {
    try {
      return await _channel.requestExactAlarmPermission();
    } on ReminderUnsupported {
      return false;
    }
  }

  @override
  Future<void> openNotificationSettings() async {
    try {
      await _channel.openNotificationSettings();
    } on ReminderUnsupported {
      // 无原生实现时静默，页面已经给了说明。
    }
  }

  @override
  Future<void> sendTest() => _channel.showTest();

  @override
  Future<void> disable() async {
    await _channel.cancel();
    final current = await load();
    await _persist(current.copyWith(enabled: false));
  }

  Future<void> _persist(ReminderSettings settings) async {
    final stored = settings.toStored();
    await _settings.write(SettingKeys.reminderEnabled, stored['enabled']!);
    await _settings.write(SettingKeys.reminderMode, stored['mode']!);
    await _settings.write(SettingKeys.reminderHour, stored['hour']!);
    await _settings.write(SettingKeys.reminderMinute, stored['minute']!);
    await _settings.write(
      SettingKeys.reminderOnlyWhenPending,
      stored['onlyWhenPending']!,
    );
  }
}
