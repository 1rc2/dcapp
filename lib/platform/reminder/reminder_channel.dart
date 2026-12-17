import 'package:flutter/services.dart';

/// 每日提醒的原生桥（Android：AlarmManager + NotificationManager）。
///
/// 为什么要走原生而不是只靠 Dart 定时器：App 被杀死后 Dart 定时器不会触发，
/// 重启手机后也不恢复。普通通知用 `setAndAllowWhileIdle`（系统可能延迟十几分钟），
/// 闹钟方式用精确闹钟（需要用户显式授权）。
class ReminderChannel {
  const ReminderChannel();

  static const MethodChannel _channel = MethodChannel('wordbook/platform');

  Future<bool> notificationPermission() async =>
      await _invokeBool('notificationPermission');

  Future<bool> requestNotificationPermission() async =>
      await _invokeBool('requestNotificationPermission');

  Future<bool> canScheduleExactAlarms() async =>
      await _invokeBool('canScheduleExactAlarms');

  /// 打开系统「闹钟和提醒」授权页；返回当前授权状态（通常仍是 false）。
  Future<bool> requestExactAlarmPermission() async =>
      await _invokeBool('requestExactAlarmPermission');

  Future<void> openNotificationSettings() async {
    await _invoke('openNotificationSettings');
  }

  /// 返回实际使用的调度方式：true = 精确闹钟，false = 普通（可能延迟）。
  Future<bool> schedule({
    required int hour,
    required int minute,
    required bool exact,
    required bool onlyWhenPending,
  }) async {
    try {
      final result = await _channel.invokeMethod<bool>('scheduleReminder', {
        'hour': hour,
        'minute': minute,
        'exact': exact,
        'onlyWhenPending': onlyWhenPending,
      });
      return result ?? false;
    } on MissingPluginException {
      throw const ReminderUnsupported();
    } on PlatformException {
      throw const ReminderUnsupported();
    }
  }

  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancelReminder');
    } on MissingPluginException {
      // 没装原生实现时无需报错：本来就什么都没排。
    } on PlatformException {
      // 同上。
    }
  }

  Future<void> showTest() async {
    try {
      await _channel.invokeMethod<void>('showTestReminder');
    } on MissingPluginException {
      throw const ReminderUnsupported();
    } on PlatformException {
      throw const ReminderUnsupported();
    }
  }

  Future<bool> _invokeBool(String method) async {
    try {
      return await _channel.invokeMethod<bool>(method) ?? false;
    } on MissingPluginException {
      throw const ReminderUnsupported();
    } on PlatformException {
      throw const ReminderUnsupported();
    }
  }

  Future<void> _invoke(String method) async {
    try {
      await _channel.invokeMethod<void>(method);
    } on MissingPluginException {
      throw const ReminderUnsupported();
    } on PlatformException {
      throw const ReminderUnsupported();
    }
  }
}

/// 当前平台没有提醒实现（例如本次只在 Android 落地）。
class ReminderUnsupported implements Exception {
  const ReminderUnsupported();

  @override
  String toString() => '当前平台暂不支持每日提醒。';
}

class ReminderPermissionState {
  const ReminderPermissionState({
    required this.notifications,
    required this.exactAlarms,
  });

  final bool notifications;
  final bool exactAlarms;
}
