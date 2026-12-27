import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../data/content/sqlite_word_content_repository.dart';
import '../../data/db/app_database.dart';
import '../../data/dict/local_dictionary_repository.dart';
import '../../data/export/file_word_export_service.dart';
import '../../data/import/import_commit_service.dart';
import '../../data/import/import_pipeline.dart';
import '../../data/library/official_book_repository_sqlite.dart';
import '../../data/repositories/book_word_index.dart';
import '../../data/repositories/learning_preferences_repository_sqlite.dart';
import '../../data/repositories/review_commit_service.dart';
import '../../data/repositories/review_repository_sqlite.dart';
import '../../data/repositories/session_progress_store_sqlite.dart';
import '../../data/repositories/settings_repository_sqlite.dart';
import '../../data/repositories/study_overview_repository_sqlite.dart';
import '../../data/repositories/test_record_repository_sqlite.dart';
import '../../data/repositories/vocab_test_repository_sqlite.dart';
import '../../data/repositories/word_book_repository_sqlite.dart';
import '../../data/repositories/word_item_repository_sqlite.dart';
import '../../data/search/sqlite_search_repository.dart';
import '../../domain/import/import_ports.dart';
import '../../domain/library/official_library.dart';
import '../../domain/content/word_content.dart';
import '../../domain/repositories/export_port.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/repositories/study_overview.dart';
import '../../domain/search/search.dart';
import '../../domain/settings/learning_preferences.dart';
import '../../domain/study/review_committer.dart';
import '../../domain/study/session_progress.dart';
import '../../domain/study/test_records.dart';
import '../../domain/study/vocab_estimate.dart';
import '../../platform/secure/key_store.dart';
import '../../platform/tts/speech_service.dart';

/// 依赖装配集中在一处：feature 只拿接口，不 import 实现。
final clockProvider = Provider<Clock>((ref) => const SystemClock());

final idGeneratorProvider = Provider<IdGenerator>((ref) => UuidIdGenerator());

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final database = AppDatabase();
  ref.onDispose(database.close);
  return database;
});

final keyStoreProvider = Provider<SecureKeyStore>((ref) => const FlutterSecureKeyStore());

final speechServiceProvider = Provider<SpeechService>((ref) {
  final service = FlutterSpeechService();
  ref.onDispose(service.dispose);
  return service;
});

// ---------- 数据层仓储 / 服务 ----------

final wordBookRepositoryProvider = Provider<WordBookRepository>((ref) {
  return SqliteWordBookRepository(
    database: ref.watch(appDatabaseProvider),
    ids: ref.watch(idGeneratorProvider),
    clock: ref.watch(clockProvider),
  );
});

final wordItemRepositoryProvider = Provider<WordItemRepository>((ref) {
  return SqliteWordItemRepository(
    ref.watch(appDatabaseProvider),
    clock: ref.watch(clockProvider),
    ids: ref.watch(idGeneratorProvider),
  );
});

final studyOverviewRepositoryProvider = Provider<StudyOverviewRepository>((ref) {
  return SqliteStudyOverviewRepository(
    database: ref.watch(appDatabaseProvider),
    clock: ref.watch(clockProvider),
  );
});

final exportPortProvider = Provider<WordExportPort>((ref) {
  return FileWordExportService(
    database: ref.watch(appDatabaseProvider),
    clock: ref.watch(clockProvider),
  );
});

final reviewRepositoryProvider = Provider<ReviewRepository>((ref) {
  return SqliteReviewRepository(
    database: ref.watch(appDatabaseProvider),
    ids: ref.watch(idGeneratorProvider),
  );
});

/// 三档自评分布：只统计 0.6 起写入 rating 的记录（旧记录为 NULL）。
final ratingCountsProvider = FutureProvider<Map<String, int>>((ref) {
  return ref.watch(reviewRepositoryProvider).ratingCounts();
});

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  return SqliteSettingsRepository(
    database: ref.watch(appDatabaseProvider),
    clock: ref.watch(clockProvider),
  );
});

/// 学习偏好 v1（单行表 `app_settings`）。
final learningPreferencesRepositoryProvider =
    Provider<LearningPreferencesRepository>((ref) {
  return SqliteLearningPreferencesRepository(
    database: ref.watch(appDatabaseProvider),
    clock: ref.watch(clockProvider),
  );
});

final learningPreferencesProvider =
    FutureProvider<LearningPreferences>((ref) async {
  return ref.watch(learningPreferencesRepositoryProvider).load();
});

/// 0.13 内容线：例句 / 词组 / 词根。首次查询时从 asset 幂等铺库。
final wordContentRepositoryProvider = Provider<WordContentRepository>((ref) {
  return SqliteWordContentRepository(database: ref.watch(appDatabaseProvider));
});

final bookWordIndexProvider = Provider<BookWordIndexPort>((ref) {
  return SqliteBookWordIndex(ref.watch(appDatabaseProvider));
});

/// 0.14 测试局记录：独立表，与日常学习流水完全分离。
final testRecordRepositoryProvider = Provider<TestRecordRepository>((ref) {
  return SqliteTestRecordRepository(
    database: ref.watch(appDatabaseProvider),
    ids: ref.watch(idGeneratorProvider),
    clock: ref.watch(clockProvider),
  );
});

final testHistoryProvider =
    FutureProvider.autoDispose<List<TestSessionRecord>>((ref) {
  return ref.watch(testRecordRepositoryProvider).history(limit: 20);
});

/// 0.14 词汇量快速测评：只读内置词库，结果只写 vocab_test。
final vocabTestRepositoryProvider = FutureProvider<VocabTestRepository>((
  ref,
) async {
  final dictionary = await ref.watch(dictionaryRepositoryProvider.future);
  return SqliteVocabTestRepository(
    database: ref.watch(appDatabaseProvider),
    dictionary: dictionary,
    ids: ref.watch(idGeneratorProvider),
    clock: ref.watch(clockProvider),
  );
});

final vocabHistoryProvider =
    FutureProvider.autoDispose<List<VocabTestRecord>>((ref) async {
  final repository = await ref.watch(vocabTestRepositoryProvider.future);
  return repository.history();
});

final importCommitServiceProvider = Provider<ImportCommitService>((ref) {
  return ImportCommitService(
    database: ref.watch(appDatabaseProvider),
    ids: ref.watch(idGeneratorProvider),
    clock: ref.watch(clockProvider),
  );
});

final reviewCommitServiceProvider = Provider<ReviewCommitter>((ref) {
  return ReviewCommitService(
    database: ref.watch(appDatabaseProvider),
    ids: ref.watch(idGeneratorProvider),
    clock: ref.watch(clockProvider),
  );
});

/// 0.15 单局断点续做：冷启动回到未结算处继续。
final sessionProgressStoreProvider = Provider<SessionProgressStore>((ref) {
  return SqliteSessionProgressStore(database: ref.watch(appDatabaseProvider));
});

/// 内置词库首次使用时从 asset 安装到应用支持目录（独立只读库）。
final dictionaryRepositoryProvider = FutureProvider<LocalDictionaryRepository>((ref) async {
  final support = await getApplicationSupportDirectory();
  final repository = LocalDictionaryRepository(directoryPath: support.path);
  ref.onDispose(repository.close);
  return repository;
});

/// 导入管线：三路入口共用，依赖词库与书内查重。
final importPipelineProvider = FutureProvider<ImportPipeline>((ref) async {
  final dictionary = await ref.watch(dictionaryRepositoryProvider.future);
  return ImportPipeline(
    dictionary: dictionary,
    bookIndex: ref.watch(bookWordIndexProvider),
  );
});

/// 词书库：官方词书模板 + 加入/移出计划。
final officialBookRepositoryProvider = FutureProvider<OfficialBookRepository>((ref) async {
  final dictionary = await ref.watch(dictionaryRepositoryProvider.future);
  return SqliteOfficialBookRepository(
    database: ref.watch(appDatabaseProvider),
    dictionary: dictionary,
    ids: ref.watch(idGeneratorProvider),
    clock: ref.watch(clockProvider),
  );
});

/// 搜索：官方词库 + 我的词书两路召回。
final searchRepositoryProvider = FutureProvider<SearchRepository>((ref) async {
  final dictionary = await ref.watch(dictionaryRepositoryProvider.future);
  return SqliteSearchRepository(
    database: ref.watch(appDatabaseProvider),
    dictionary: dictionary,
    ids: ref.watch(idGeneratorProvider),
    clock: ref.watch(clockProvider),
  );
});
