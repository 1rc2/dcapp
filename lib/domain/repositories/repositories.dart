/// 仓储契约：UI/控制器只依赖这些接口，data 层实现可以整体替换（如未来换 drift）。
library;

import '../entities/word_book.dart';
import '../entities/word_item.dart';
import '../study/review_source.dart';
import '../study/test_records.dart';
import '../study/vocab_estimate.dart';

abstract interface class WordBookRepository {
  Future<List<WordBook>> listBooks({bool includeDeleted = false});
  Future<WordBook?> findById(String id);
  Future<WordBook> create({
    required String name,
    String? description,
    int dailyNewLimit = 20,
  });
  Future<void> rename(String id, String name);
  Future<void> softDelete(String id);

  /// 计划开关：只改 word_book.state，词条 / SM-2 / 错词 / 统计全部保留。
  /// 官方书与自制书同一套语义，重新加入后用原进度接着学。
  Future<void> setPlanState(String id, {required bool inPlan});

  Future<BookStats> stats(String bookId);
}

class BookStats {
  const BookStats({
    required this.total,
    required this.learned,
    required this.dueToday,
    required this.mastered,
  });

  final int total;
  final int learned;
  final int dueToday;
  final int mastered;

  double get progress => total == 0 ? 0 : learned / total;
}

abstract interface class WordItemRepository {
  Future<List<WordItem>> pageByBook(
    String bookId, {
    int limit = 50,
    int offset = 0,
    String? keyword,
    DefinitionFilter filter = DefinitionFilter.all,
  });

  /// 0.8：词书详情的分组目录，单元 → 小节 → 词数（只统计未删除词条）。
  Future<List<WordUnitSummary>> listUnits(String bookId);

  /// 0.8：某个单元下的词条，按导入顺序 position 返回（分组展示用，不影响刷题）。
  Future<List<WordItem>> pageByUnit(
    String bookId, {
    required int unitIndex,
    int limit = 100,
    int offset = 0,
    DefinitionFilter filter = DefinitionFilter.all,
  });

  Future<WordItem?> findById(String id);

  /// 复习/新词队列：每本词书独立取数，由上层合并配额。
  Future<List<WordItem>> dueQueue(
    String bookId, {
    required DateTime now,
    int limit = 100,
  });
  Future<List<WordItem>> newQueue(String bookId, {int limit = 20});

  /// 错词归集：最近一次作答错误且尚未答对的词，按答错时间倒序。
  /// P0 只用于队列内次日重练与调试入口，独立页面在 P1。
  Future<List<WordItem>> wrongWords(String bookId, {int limit = 100});

  /// 0.12 斩词：把词标为「斩掉（不再出现）」/ 撤销。
  /// 只写 cut_at，不删词条、不改任何调度与历史字段。
  Future<void> setCut(String wordItemId, {required bool cut});

  /// 已斩列表：按斩词时间倒序，供「已斩」页撤销。
  Future<List<WordItem>> cutWords(
    String bookId, {
    int limit = 200,
    int offset = 0,
  });
  Future<int> cutCount(String bookId);

  /// 0.12 手动移出错词本：只清「最近答错」标记，不改调度；
  /// 之后再次答错会照常重新进入错词本。
  Future<void> dismissWrongWord(String wordItemId);

  /// 0.14 测试局抽词：从整本词书随机抽（含已学词），排除斩词与无释义词。
  /// 只读，不写任何调度字段。
  Future<List<WordItem>> sampleForTest(String bookId, {required int limit});

  /// 0.14 测试局结果页「把这些词加入错词重练」：只有用户点按钮才调用。
  ///
  /// 只写 `last_review_correct = 0` + `wrong_at`（错词本口径），
  /// 不改 ease / interval / repetitions / next_review_at 等 SM-2 字段。
  Future<void> markWrongForRetry(String wordItemId);

  Future<void> updateDefinition({
    required String wordItemId,
    required String text,
    required String definitionId,
  });

  /// 给缺失释义的词补一条用户释义（编辑弹层用）。
  Future<void> addDefinition({
    required String wordItemId,
    required String text,
  });

  Future<void> deleteDefinition(String definitionId);

  /// 一次作答后的原子更新：调度状态 + 最近结果（错词本归集）。
  Future<void> updateAfterReview(
    String wordItemId,
    SchedulingState state, {
    required bool correct,
    required DateTime reviewedAt,
  });

  Future<void> softDelete(String wordItemId);
}

abstract interface class ReviewRepository {
  Future<void> logReview({
    required String wordItemId,
    required String wordBookId,
    required String questionType,
    required int quality,
    required bool correct,
    required bool isNew,
    required Duration elapsed,
    required DateTime reviewedAt,

    /// 0.15 来源标记：错词本重练不占当天复习名额。
    ReviewSource source = ReviewSource.study,
  });

  Future<int> newLearnedToday(String bookId, DateTime now);
  Future<List<DailyCount>> dailyCounts({
    String? bookId,
    required DateTime from,
    required DateTime to,
  });

  /// 三档自评分布（0.6 起才有 rating，旧记录不计入）。
  Future<Map<String, int>> ratingCounts({String? bookId});
}

class DailyCount {
  const DailyCount({
    required this.day,
    required this.newWords,
    required this.reviews,
    required this.wrong,
    this.retrain = 0,
  });

  final String day;
  final int newWords;

  /// 正常学习的作答次数（不含错词本重练，避免统计与复习名额对不上）。
  final int reviews;
  final int wrong;

  /// 错词本重练的作答次数（0.15 起单独统计）。
  final int retrain;
}

/// 词书详情按「主释义来源」筛选。
enum DefinitionFilter { all, userImport, localDict, ai, missing }

/// 单元内的小节（0.8 导入分组）。
class WordSectionSummary {
  const WordSectionSummary({
    required this.sectionIndex,
    this.title,
    required this.wordCount,
  });

  final int sectionIndex;
  final String? title;
  final int wordCount;
}

/// 词书的一个单元：标题可空（无标题的纯分隔线），词数用于折叠头展示。
class WordUnitSummary {
  const WordUnitSummary({
    required this.unitIndex,
    this.title,
    required this.wordCount,
    required this.sections,
  });

  final int unitIndex;
  final String? title;
  final int wordCount;
  final List<WordSectionSummary> sections;
}

abstract interface class SettingsRepository {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<int> readInt(String key, {required int fallback});
  Future<bool> readBool(String key, {required bool fallback});
}

/// 0.14 测试局记录：单独存表，与日常学习流水完全分离。
abstract interface class TestRecordRepository {
  /// 一局结束时一次性落库（会话 + 全部作答，一个事务）。
  Future<TestSessionRecord> saveSession({
    required String? bookId,
    required String bookName,
    required DateTime startedAt,
    required DateTime finishedAt,
    required List<TestAnswerDraft> answers,
  });

  /// 历史成绩：按完成时间倒序。
  Future<List<TestSessionRecord>> history({int limit = 20});

  Future<List<TestAnswerRecord>> answersFor(String sessionId);
}

/// 0.14 词汇量快速测评：从内置词库按词频档抽样，结果只存自己的表。
abstract interface class VocabTestRepository {
  /// 每档抽 [perBand] 个词，并返回每档词库总词数。
  Future<VocabSampleSet> sample({int perBand = 5});

  /// 最近几次测评（默认 5 次）。
  Future<List<VocabTestRecord>> history({int limit = 5});

  /// 保存一次测评，并只保留最近 5 次。
  Future<void> save(VocabTestRecord record);
}
