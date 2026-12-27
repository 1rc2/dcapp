import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/reminder/reminder_service.dart';
import '../../data/update/android_background_downloader.dart';
import '../../data/update/download_checkpoint_store.dart';
import '../../data/update/update_service.dart';
import '../../domain/reminder/reminder_controller.dart';
import '../../domain/reminder/reminder_settings.dart';
import '../../domain/update/update_port.dart';
import '../../platform/update/update_notification_permission.dart';
import 'providers.dart';

/// 后台下载（Android 前台服务）：其它平台返回 null，自动回退应用内下载。
final backgroundUpdateDownloaderProvider = Provider<BackgroundUpdateDownloader?>(
  (ref) {
    if (!Platform.isAndroid) return null;
    return AndroidBackgroundDownloader();
  },
);

/// 下载断点存档：进程被杀后恢复「已下载到哪」。
final downloadCheckpointStoreProvider = Provider<DownloadCheckpointStore>((ref) {
  return DownloadCheckpointStore.lazy(getTemporaryDirectory);
});

/// 通知权限：前台服务的进度只在通知栏可见，更新页要能查/申请。
final updateNotificationPermissionProvider = Provider<UpdateNotificationPermission>(
  (ref) => const PlatformNotificationPermission(),
);

/// 版本更新：手动检查 + 启动时静默检查。
final appUpdaterProvider = Provider<AppUpdater>((ref) {
  return HttpAppUpdater(
    settings: ref.watch(settingsRepositoryProvider),
    clock: ref.watch(clockProvider),
    background: ref.watch(backgroundUpdateDownloaderProvider),
    checkpoints: ref.watch(downloadCheckpointStoreProvider),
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
