import '../entities/word_book.dart';
import 'repositories.dart';

/// 词书列表/计划页共用的聚合视图（一次查询装好所有展示数字）。
class BookOverview {
  const BookOverview({
    required this.book,
    required this.stats,
    required this.learnedTodayNew,
    required this.reviewedToday,
    required this.wrongCount,
    required this.userDefinitionWords,
    required this.dictDefinitionWords,
    required this.missingDefinitionWords,
    required this.totalReviews,
    required this.correctReviews,
    this.cutCount = 0,
    this.lastReviewedAt,
  });

  final WordBook book;
  final BookStats stats;

  /// 今日已学新词（review_log.is_new=1，按词去重）。
  final int learnedTodayNew;

  /// 今日复习词数：不含新词，也不含新词当天的回炉（学习步骤）二次作答。
  /// 复习上限按这个数扣名额，否则「学了 20 个新词」会被误算成用掉 20 个复习名额。
  final int reviewedToday;
  final int wrongCount;

  /// 来源构成：至少一条用户释义 / 只有词库释义 / 无释义。
  final int userDefinitionWords;
  final int dictDefinitionWords;
  final int missingDefinitionWords;

  final int totalReviews;
  final int correctReviews;

  /// 0.12：已斩词数（计入口径，与「已斩」页一致）。
  final int cutCount;
  final DateTime? lastReviewedAt;

  int get newRemaining {
    final remaining = book.dailyNewLimit - learnedTodayNew;
    return remaining < 0 ? 0 : remaining;
  }

  double get accuracy => totalReviews == 0 ? 0 : correctReviews / totalReviews;

  bool get hasTodayTask =>
      stats.dueToday > 0 || newRemaining > 0 || wrongCount > 0;
}

class StudySummary {
  const StudySummary({
    required this.books,
    required this.learnedToday,
    required this.dueToday,
    required this.wrongTotal,
    required this.totalWords,
    required this.streakDays,
    required this.last7Days,
    required this.activeDays,
    required this.totalReviews,
  });

  final List<BookOverview> books;
  final int learnedToday;
  final int dueToday;
  final int wrongTotal;
  final int totalWords;
  final int streakDays;
  final List<DailyCount> last7Days;

  /// 本月有学习记录的日期键（yyyy-MM-dd），用于打卡日历。
  final Set<String> activeDays;
  final int totalReviews;

  bool get hasActivity => totalReviews > 0;
  int get totalNewToday =>
      books.fold(0, (sum, book) => sum + book.learnedTodayNew);
  int get totalNewLimit =>
      books.fold(0, (sum, book) => sum + book.book.dailyNewLimit);
}

abstract interface class StudyOverviewRepository {
  /// [includeRemoved] 为 true 时一并返回「已移出计划」的词书（详情页要用）。
  Future<List<BookOverview>> bookOverviews({
    required DateTime now,
    bool includeRemoved = false,
  });

  /// 详情/刷题入口默认包含已移出计划的词书，由调用方决定是否允许学习。
  Future<BookOverview?> bookOverview(
    String bookId, {
    required DateTime now,
    bool includeRemoved = true,
  });
  Future<StudySummary> summary({required DateTime now});
  Future<void> setDailyNewLimit(String bookId, int limit);

  /// 每日复习上限：0 = 只看新词不推复习（很少用），上限越小越不会被积压拖垮。
  Future<void> setDailyReviewLimit(String bookId, int limit);
}
