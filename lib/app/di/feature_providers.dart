import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/dict/local_dictionary_repository.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/repositories/study_overview.dart';
import '../../core/settings_keys.dart';
import 'providers.dart';

/// 启动自检：打开主库并做完整性校验。
/// v4 以下旧库或损坏库会抛 [DatabaseFailure]，由启动页展示阻断页。
final bootstrapProvider = FutureProvider<void>((ref) async {
  await ref.watch(appDatabaseProvider).verifyIntegrity();
});

final booksOverviewProvider = FutureProvider.autoDispose<List<BookOverview>>((ref) async {
  final repository = ref.watch(studyOverviewRepositoryProvider);
  return repository.bookOverviews(now: ref.watch(clockProvider).now());
});

final bookOverviewProvider =
    FutureProvider.autoDispose.family<BookOverview?, String>((ref, bookId) async {
  final repository = ref.watch(studyOverviewRepositoryProvider);
  return repository.bookOverview(bookId, now: ref.watch(clockProvider).now());
});

final studySummaryProvider = FutureProvider.autoDispose<StudySummary>((ref) async {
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
  });

  final BoldMode boldMode;
  final DateTime? lastExportAt;
  final int wordsAtLastExport;
  final String? reminderDismissedOn;
  final bool storageNoticeShown;
}

final appSettingsProvider = FutureProvider.autoDispose<AppSettingsSnapshot>((ref) async {
  final settings = ref.watch(settingsRepositoryProvider);
  final mode = BoldMode.fromDb((await settings.read(SettingKeys.boldMode)) ?? 'source');
  final lastExportRaw = await settings.read(SettingKeys.lastExportAt);
  return AppSettingsSnapshot(
    boldMode: mode,
    lastExportAt: lastExportRaw == null ? null : DateTime.tryParse(lastExportRaw),
    wordsAtLastExport: await settings.readInt(SettingKeys.wordsAtLastExport, fallback: 0),
    reminderDismissedOn: await settings.read(SettingKeys.backupReminderDismissedOn),
    storageNoticeShown: await settings.readBool(SettingKeys.storageNoticeShown, fallback: false),
  );
});

class DictionaryInfo {
  const DictionaryInfo({this.meta, required this.wordCount});

  final DictionaryMeta? meta;
  final int wordCount;
}

final dictionaryInfoProvider = FutureProvider.autoDispose<DictionaryInfo>((ref) async {
  final repository = await ref.watch(dictionaryRepositoryProvider.future);
  return DictionaryInfo(meta: await repository.meta(), wordCount: await repository.wordCount());
});
