import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/dict/local_dictionary_repository.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/library/official_library.dart';
import '../../domain/repositories/study_overview.dart';
import '../../core/settings_keys.dart';
import '../../core/startup_trace.dart';
import 'providers.dart';

/// 启动门：只打开主库并校验版本。
/// v4 以下旧库、损坏到打不开的库会抛 [DatabaseFailure]，由启动页展示阻断页。
/// 完整性扫描见 [integrityCheckProvider]，首屏渲染后再跑，避免拖慢启动。
final bootstrapProvider = FutureProvider<void>((ref) async {
  await ref.watch(appDatabaseProvider).database;
  StartupTrace.mark('dbReady');
});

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
  });

  final BoldMode boldMode;
  final DateTime? lastExportAt;
  final int wordsAtLastExport;
  final String? reminderDismissedOn;
  final bool storageNoticeShown;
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
