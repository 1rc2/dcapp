import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db/app_database.dart';
import '../../data/dict/local_dictionary_repository.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/library/official_library.dart';
import '../../domain/repositories/study_overview.dart';
import '../../core/settings_keys.dart';
import '../../core/startup_trace.dart';
import '../../core/study_day.dart';
import 'providers.dart';

/// 启动门：只打开主库并校验版本。
/// v4 以下旧库、损坏到打不开的库会抛 [DatabaseFailure]，由启动页展示阻断页。
/// 完整性扫描见 [integrityCheckProvider]，首屏渲染后再跑，避免拖慢启动。
final bootstrapProvider = FutureProvider<void>((ref) async {
  final database = ref.watch(appDatabaseProvider);
  await database.database;
  StartupTrace.mark('dbReady');
  await _autoBackupOncePerDay(ref, database);
});

/// 每日自动备份：启动时主库还没有写入，拷出来的 -wal/-shm 是自洽的。
/// 备份失败只影响「能不能回滚」，不能让 App 起不来。
Future<void> _autoBackupOncePerDay(Ref ref, AppDatabase database) async {
  try {
    final settings = ref.read(settingsRepositoryProvider);
    final today = formatStudyDay(DateTime.now());
    if (await settings.read(SettingKeys.lastAutoBackupAt) == today) return;
    await database.backupDatabase();
    await settings.write(SettingKeys.lastAutoBackupAt, today);
  } on Object {
    // 忽略：磁盘满、只读目录等都不应该阻断启动。
  }
}

/// 完整性自检：全库 integrity_check + 外键 + 孤儿释义检查。
/// 不属于首屏必需工作，由启动页在首帧后延迟触发；失败时切到阻断页。
final integrityCheckProvider = FutureProvider<void>((ref) async {
  await ref.watch(appDatabaseProvider).verifyIntegrity();
  StartupTrace.mark('integrityDone');
});

final booksOverviewProvider = FutureProvider.autoDispose<List<BookOverview>>((
  ref,
) async {
  final repository = ref.watch(studyOverviewRepositoryProvider);
  return repository.bookOverviews(now: ref.watch(clockProvider).now());
});

/// 词书库「我的词书」：包含已移出计划的词书，便于重新加入（AC-2340 类比）。
final libraryBooksOverviewProvider =
    FutureProvider.autoDispose<List<BookOverview>>((ref) async {
      final repository = ref.watch(studyOverviewRepositoryProvider);
      return repository.bookOverviews(
        now: ref.watch(clockProvider).now(),
        includeRemoved: true,
      );
    });

/// 词书库：六本官方词书的计划状态、进度与重叠提示。
final officialBookCardsProvider =
    FutureProvider.autoDispose<List<OfficialBookSummary>>((ref) async {
      final repository = await ref.watch(officialBookRepositoryProvider.future);
      return repository.list();
    });

final bookOverviewProvider = FutureProvider.autoDispose
    .family<BookOverview?, String>((ref, bookId) async {
      final repository = ref.watch(studyOverviewRepositoryProvider);
      return repository.bookOverview(
        bookId,
        now: ref.watch(clockProvider).now(),
      );
    });

final studySummaryProvider = FutureProvider.autoDispose<StudySummary>((
  ref,
) async {
  final repository = ref.watch(studyOverviewRepositoryProvider);
  return repository.summary(now: ref.watch(clockProvider).now());
});

class AppSettingsSnapshot {
  const AppSettingsSnapshot({
    required this.boldMode,
    this.lastExportAt,
    this.wordsAtLastExport = 0,
    this.reminderDismissedOn,
    this.storageNoticeShown = false,
    this.ttsEnabled = true,
    this.ttsRate = 0.45,
    this.ttsLocale = 'en-US',
  });

  final BoldMode boldMode;
  final DateTime? lastExportAt;
  final int wordsAtLastExport;
  final String? reminderDismissedOn;
  final bool storageNoticeShown;

  /// 发音：开关、语速（0.2~0.9）、口音（en-US / en-GB）。
  final bool ttsEnabled;
  final double ttsRate;
  final String ttsLocale;
}

final appSettingsProvider = FutureProvider.autoDispose<AppSettingsSnapshot>((
  ref,
) async {
  final settings = ref.watch(settingsRepositoryProvider);
  final mode = BoldMode.fromDb(
    (await settings.read(SettingKeys.boldMode)) ?? 'source',
  );
  final lastExportRaw = await settings.read(SettingKeys.lastExportAt);
  return AppSettingsSnapshot(
    boldMode: mode,
    lastExportAt: lastExportRaw == null
        ? null
        : DateTime.tryParse(lastExportRaw),
    wordsAtLastExport: await settings.readInt(
      SettingKeys.wordsAtLastExport,
      fallback: 0,
    ),
    reminderDismissedOn: await settings.read(
      SettingKeys.backupReminderDismissedOn,
    ),
    storageNoticeShown: await settings.readBool(
      SettingKeys.storageNoticeShown,
      fallback: false,
    ),
    ttsEnabled: await settings.readBool(SettingKeys.ttsEnabled, fallback: true),
    ttsRate: double.tryParse(await settings.read('tts.rate') ?? '') ?? 0.45,
    ttsLocale: await settings.read('tts.voice_locale') ?? 'en-US',
  );
});

class DictionaryInfo {
  const DictionaryInfo({this.meta, required this.wordCount});

  final DictionaryMeta? meta;
  final int wordCount;
}

final dictionaryInfoProvider = FutureProvider.autoDispose<DictionaryInfo>((
  ref,
) async {
  final repository = await ref.watch(dictionaryRepositoryProvider.future);
  return DictionaryInfo(
    meta: await repository.meta(),
    wordCount: await repository.wordCount(),
  );
});
