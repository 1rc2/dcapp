import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/reminder/reminder_service.dart';
import '../../data/update/update_service.dart';
import '../../domain/reminder/reminder_controller.dart';
import '../../domain/reminder/reminder_settings.dart';
import '../../domain/update/update_port.dart';
import 'providers.dart';

/// 版本更新：手动检查 + 启动时静默检查。
final appUpdaterProvider = Provider<AppUpdater>((ref) {
  return HttpAppUpdater(
    settings: ref.watch(settingsRepositoryProvider),
    clock: ref.watch(clockProvider),
  );
});

/// 设备支持的 ABI：更新页按它选 arm64 / v7a / x86_64 分包。
final deviceAbisProvider = FutureProvider.autoDispose<List<String>>((ref) {
  return ref.watch(appUpdaterProvider).deviceAbis();
});

final reminderServiceProvider = Provider<ReminderController>((ref) {
  return ReminderService(settings: ref.watch(settingsRepositoryProvider));
});

final reminderSettingsProvider = FutureProvider.autoDispose<ReminderSettings>((
  ref,
) {
  return ref.watch(reminderServiceProvider).load();
});

final reminderPermissionsProvider =
    FutureProvider.autoDispose<ReminderPermissionInfo>((ref) {
      return ref.watch(reminderServiceProvider).permissions();
    });
