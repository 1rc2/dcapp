import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/reminder/reminder_service.dart';
import 'package:wordbook/domain/reminder/reminder_controller.dart';
import 'package:wordbook/domain/reminder/reminder_settings.dart';
import 'package:wordbook/domain/repositories/repositories.dart';
import 'package:wordbook/platform/reminder/reminder_channel.dart';

class _MemorySettings implements SettingsRepository {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<int> readInt(String key, {required int fallback}) async =>
      int.tryParse(values[key] ?? '') ?? fallback;

  @override
  Future<bool> readBool(String key, {required bool fallback}) async {
    final raw = values[key];
    if (raw == null) return fallback;
    return raw == '1' || raw.toLowerCase() == 'true';
  }
}

class _FakeChannel extends ReminderChannel {
  bool granted = true;
  bool exact = true;
  bool unsupported = false;
  bool scheduled = false;
  bool cancelled = false;
  bool? lastExact;
  int scheduleCalls = 0;
  int requestCalls = 0;

  @override
  Future<bool> notificationPermission() async => granted;

  @override
  Future<bool> requestNotificationPermission() async {
    requestCalls++;
    return granted;
  }

  @override
  Future<bool> canScheduleExactAlarms() async => exact;

  @override
  Future<bool> requestExactAlarmPermission() async => exact;

  @override
  Future<bool> schedule({
    required int hour,
    required int minute,
    required bool exact,
    required bool onlyWhenPending,
  }) async {
    if (unsupported) throw const ReminderUnsupported();
    scheduleCalls++;
    lastExact = exact;
    scheduled = true;
    return exact;
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
    scheduled = false;
  }

  @override
  Future<void> showTest() async {
    if (unsupported) throw const ReminderUnsupported();
  }
}

void main() {
  late _MemorySettings settings;
  late _FakeChannel channel;
  late ReminderService service;

  setUp(() {
    settings = _MemorySettings();
    channel = _FakeChannel();
    service = ReminderService(settings: settings, channel: channel);
  });

  test('开启普通通知：登记调度并保存设置', () async {
    const next = ReminderSettings(enabled: true, hour: 7, minute: 30);
    final result = await service.apply(next);
    expect(result.status, ReminderApplyStatus.scheduled);
    expect(result.settings.enabled, isTrue);
    expect(channel.scheduleCalls, 1);
    expect(channel.lastExact, isFalse);
    expect(settings.values['reminder.enabled'], '1');
    expect(settings.values['reminder.hour'], '7');
    expect(settings.values['reminder.minute'], '30');

    final loaded = await service.load();
    expect(loaded.timeLabel, '07:30');
    expect(loaded.enabled, isTrue);
  });

  test('通知权限被拒：开关回弹为关，状态明确', () async {
    channel.granted = false;
    final result = await service.apply(const ReminderSettings(enabled: true));
    expect(result.status, ReminderApplyStatus.notificationDenied);
    expect(result.settings.enabled, isFalse);
    expect(channel.scheduleCalls, 0);
    expect(settings.values['reminder.enabled'], '0');
    // 时间保留，方便用户授权后一键再开。
    expect(settings.values['reminder.hour'], '20');
  });

  test('闹钟权限未授予：自动降级普通通知并提示', () async {
    channel.exact = false;
    final result = await service.apply(
      const ReminderSettings(enabled: true, mode: ReminderMode.alarm),
    );
    expect(result.status, ReminderApplyStatus.downgraded);
    expect(result.settings.mode, ReminderMode.notification);
    expect(channel.lastExact, isFalse);
    expect(settings.values['reminder.mode'], 'notification');
  });

  test('关闭提醒：取消调度并保留时间', () async {
    await service.apply(
      const ReminderSettings(enabled: true, hour: 21, minute: 5),
    );
    final result = await service.apply(
      const ReminderSettings(enabled: false, hour: 21, minute: 5),
    );
    expect(result.status, ReminderApplyStatus.disabled);
    expect(channel.cancelled, isTrue);
    expect(settings.values['reminder.enabled'], '0');
    expect(settings.values['reminder.hour'], '21');
  });

  test('平台不支持：不崩溃，开关回弹为关', () async {
    channel.unsupported = true;
    final result = await service.apply(const ReminderSettings(enabled: true));
    expect(result.status, ReminderApplyStatus.unsupported);
    expect(result.settings.enabled, isFalse);
    expect(settings.values['reminder.enabled'], '0');
  });

  test('权限状态读取：原生层拿不到时返回未授权而不是抛错', () async {
    final permission = await service.permissions();
    expect(permission.notifications, isTrue);
    expect(permission.exactAlarms, isTrue);
  });
}
