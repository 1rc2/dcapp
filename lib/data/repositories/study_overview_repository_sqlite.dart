import '../../core/clock.dart';
import '../../core/failure.dart';
import '../../core/study_day.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/repositories/study_overview.dart';
import '../db/app_database.dart';

/// 列表/计划/统计的聚合查询。
///
/// 页面只依赖 [StudyOverviewRepository]，SQL 与表结构变化不影响 UI。
class SqliteStudyOverviewRepository implements StudyOverviewRepository {
  SqliteStudyOverviewRepository({
    required AppDatabase database,
    Clock clock = const SystemClock(),
    this.dayStartHour = defaultStudyDayStartHour,
  }) : _database = database,
       _clock = clock;

  final AppDatabase _database;
  final Clock _clock;
  final int dayStartHour;

  @override
  Future<List<BookOverview>> bookOverviews({
    required DateTime now,
    bool includeRemoved = false,
  }) async {
    final db = await _database.database;
    final today = studyDayKey(now, dayStartHour: dayStartHour);
    final nowMillis = now.millisecondsSinceEpoch;

    final books = await db.rawQuery(
      '''SELECT id, name, description, source_book_id, edition, daily_new_limit, daily_review_limit,
                sort_order, state, created_at, updated_at, deleted_at
         FROM word_book
         WHERE deleted_at IS NULL${includeRemoved ? '' : " AND state = 'active'"}
         ORDER BY sort_order ASC, updated_at DESC''',
    );
    if (books.isEmpty) return const [];

    final itemRows = await db.rawQuery(
      '''SELECT i.word_book_id AS book_id,
                COUNT(*) AS total,
                COALESCE(SUM(CASE WHEN i.status IN ('learning','review','mastered') THEN 1 ELSE 0 END), 0) AS learned,
                COALESCE(SUM(CASE WHEN i.status = 'mastered' THEN 1 ELSE 0 END), 0) AS mastered,
                COALESCE(SUM(CASE WHEN i.next_review_at IS NOT NULL AND i.next_review_at <= ?
                                   AND i.status <> 'suspended' AND i.cut_at IS NULL THEN 1 ELSE 0 END), 0) AS due_today,
                COALESCE(SUM(CASE WHEN i.last_review_correct = 0 AND i.cut_at IS NULL THEN 1 ELSE 0 END), 0) AS wrong_count,
                COALESCE(SUM(CASE WHEN COALESCE(d.user_count, 0) > 0 THEN 1 ELSE 0 END), 0) AS user_words,
                COALESCE(SUM(CASE WHEN COALESCE(d.user_count, 0) = 0
                                   AND COALESCE(d.dict_count, 0) > 0 THEN 1 ELSE 0 END), 0) AS dict_words,
                COALESCE(SUM(CASE WHEN COALESCE(d.def_total, 0) = 0 THEN 1 ELSE 0 END), 0) AS missing_words,
                COALESCE(SUM(CASE WHEN i.cut_at IS NOT NULL THEN 1 ELSE 0 END), 0) AS cut_count
         FROM word_item i
         LEFT JOIN (
           SELECT word_item_id,
                  COUNT(*) AS def_total,
                  SUM(CASE WHEN source = 'user_import' THEN 1 ELSE 0 END) AS user_count,
                  SUM(CASE WHEN source = 'local_dict' THEN 1 ELSE 0 END) AS dict_count
           FROM word_definition WHERE deleted_at IS NULL
           GROUP BY word_item_id
         ) d ON d.word_item_id = i.id
         WHERE i.deleted_at IS NULL
         GROUP BY i.word_book_id''',
      [nowMillis],
    );

    final reviewRows = await db.rawQuery(
      '''SELECT word_book_id AS book_id,
                COUNT(*) AS total_reviews,
                COALESCE(SUM(is_correct), 0) AS correct_reviews,
                COUNT(DISTINCT CASE WHEN reviewed_day = ? AND is_new = 1 THEN word_item_id END) AS new_today,
                COUNT(DISTINCT CASE WHEN reviewed_day = ? AND is_new = 0
                  AND source = 'study'
                  AND word_item_id NOT IN (
                    SELECT l2.word_item_id FROM review_log l2
                    WHERE l2.reviewed_day = ? AND l2.is_new = 1
                  ) THEN word_item_id END) AS reviewed_today,
                MAX(created_at) AS last_at
         FROM review_log
         GROUP BY word_book_id''',
      [today, today, today],
    );

    final itemsByBook = {
      for (final row in itemRows) row['book_id'] as String: row,
    };
    final reviewsByBook = {
      for (final row in reviewRows) row['book_id'] as String: row,
    };

    return books
        .map((row) {
          final id = row['id'] as String;
          final item = itemsByBook[id];
          final review = reviewsByBook[id];
          final total = _int(item?['total']);
          final learned = _int(item?['learned']);
          final stats = BookStats(
            total: total,
            learned: learned,
            dueToday: _int(item?['due_today']),
            mastered: _int(item?['mastered']),
          );
          return BookOverview(
            book: WordBook(
              id: id,
              name: row['name'] as String,
              description: row['description'] as String?,
              sourceBookId: row['source_book_id'] as String?,
              edition: row['edition'] as String? ?? 'full',
              dailyNewLimit: _int(row['daily_new_limit'], fallback: 20),
              dailyReviewLimit: _int(
                row['daily_review_limit'],
                fallback: 60,
              ),
              sortOrder: _int(row['sort_order']),
              state: BookState.fromDb(row['state'] as String?),
              createdAt: DateTime.fromMillisecondsSinceEpoch(
                _int(row['created_at']),
              ),
              updatedAt: DateTime.fromMillisecondsSinceEpoch(
                _int(row['updated_at']),
              ),
            ),
            stats: stats,
            learnedTodayNew: _int(review?['new_today']),
            reviewedToday: _int(review?['reviewed_today']),
            wrongCount: _int(item?['wrong_count']),
            userDefinitionWords: _int(item?['user_words']),
            dictDefinitionWords: _int(item?['dict_words']),
            missingDefinitionWords: _int(item?['missing_words']),
            totalReviews: _int(review?['total_reviews']),
            correctReviews: _int(review?['correct_reviews']),
            cutCount: _int(item?['cut_count']),
            lastReviewedAt: review?['last_at'] == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(_int(review?['last_at'])),
          );
        })
        .toList(growable: false);
  }

  @override
  Future<BookOverview?> bookOverview(
    String bookId, {
    required DateTime now,
    bool includeRemoved = true,
  }) async {
    final overviews = await bookOverviews(
      now: now,
      includeRemoved: includeRemoved,
    );
    for (final overview in overviews) {
      if (overview.book.id == bookId) return overview;
    }
    return null;
  }

  @override
  Future<StudySummary> summary({required DateTime now}) async {
    final books = await bookOverviews(now: now);
    final db = await _database.database;
    final today = studyDayKey(now, dayStartHour: dayStartHour);
    final todayStart = studyDayStart(now, dayStartHour: dayStartHour);

    final aggregate = await db.rawQuery(
      '''SELECT COUNT(DISTINCT CASE WHEN reviewed_day = ? THEN word_item_id END) AS learned_today,
                COUNT(*) AS total_reviews
         FROM review_log''',
      [today],
    );

    // 列必须显式别名成 day：读取端统一用 row['day']，否则拿到的永远是 null。
    final dayRows = await db.rawQuery(
      'SELECT DISTINCT reviewed_day AS day FROM review_log ORDER BY reviewed_day DESC LIMIT 400',
    );
    final allDays = dayRows.map((row) => row['day'] as String).toSet();

    final from = DateTime(
      todayStart.year,
      todayStart.month,
      todayStart.day,
    ).subtract(const Duration(days: 6));
    final weekRows = await db.rawQuery(
      '''SELECT reviewed_day AS day,
                SUM(CASE WHEN source = 'study' THEN is_new ELSE 0 END) AS new_words,
                SUM(CASE WHEN source = 'study' THEN 1 ELSE 0 END) AS reviews,
                SUM(CASE WHEN source = 'wrong_book' THEN 1 ELSE 0 END) AS retrain,
                SUM(CASE WHEN is_correct = 0 THEN 1 ELSE 0 END) AS wrong
         FROM review_log
         WHERE reviewed_day BETWEEN ? AND ?
         GROUP BY reviewed_day
         ORDER BY reviewed_day ASC''',
      [formatStudyDay(from), today],
    );
    final byDay = {
      for (final row in weekRows)
        row['day'] as String: DailyCount(
          day: row['day'] as String,
          newWords: _int(row['new_words']),
          reviews: _int(row['reviews']),
          wrong: _int(row['wrong']),
          retrain: _int(row['retrain']),
        ),
    };
    final last7 = <DailyCount>[
      for (var i = 0; i < 7; i++)
        () {
          final day = formatStudyDay(from.add(Duration(days: i)));
          return byDay[day] ??
              DailyCount(day: day, newWords: 0, reviews: 0, wrong: 0);
        }(),
    ];

    final monthStart = DateTime(todayStart.year, todayStart.month, 1);
    final monthEnd = DateTime(todayStart.year, todayStart.month + 1, 0);
    final monthRows = await db.rawQuery(
      'SELECT DISTINCT reviewed_day FROM review_log WHERE reviewed_day BETWEEN ? AND ?',
      [formatStudyDay(monthStart), formatStudyDay(monthEnd)],
    );

    final dueToday = books.fold<int>(
      0,
      (sum, book) => sum + book.stats.dueToday,
    );
    return StudySummary(
      books: books,
      learnedToday: _int(aggregate.first['learned_today']),
      dueToday: dueToday,
      wrongTotal: books.fold<int>(0, (sum, book) => sum + book.wrongCount),
      totalWords: books.fold<int>(0, (sum, book) => sum + book.stats.total),
      streakDays: _streak(allDays, todayStart),
      last7Days: last7,
      activeDays: monthRows.map((row) => row['reviewed_day'] as String).toSet(),
      totalReviews: _int(aggregate.first['total_reviews']),
    );
  }

  @override
  Future<void> setDailyNewLimit(String bookId, int limit) async {
    if (limit < 0 || limit > 200) {
      throw const ValidationFailure(
        '每日新词上限需要在 0~200 之间。',
        field: 'dailyNewLimit',
      );
    }
    final db = await _database.database;
    final affected = await db.update(
      'word_book',
      {
        'daily_new_limit': limit,
        'updated_at': _clock.now().millisecondsSinceEpoch,
      },
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [bookId],
    );
    if (affected == 0) {
      throw const ValidationFailure('词书不存在或已删除。');
    }
  }

  @override
  Future<void> setDailyReviewLimit(String bookId, int limit) async {
    if (limit < 0 || limit > 300) {
      throw const ValidationFailure(
        '每日复习上限需要在 0~300 之间。',
        field: 'dailyReviewLimit',
      );
    }
    final db = await _database.database;
    final affected = await db.update(
      'word_book',
      {
        'daily_review_limit': limit,
        'updated_at': _clock.now().millisecondsSinceEpoch,
      },
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [bookId],
    );
    if (affected == 0) {
      throw const ValidationFailure('词书不存在或已删除。');
    }
  }

  /// 连续打卡：今天没学但昨天学了，仍显示到昨天的连续天数。
  static int _streak(Set<String> days, DateTime todayStart) {
    var cursor = DateTime(todayStart.year, todayStart.month, todayStart.day);
    if (!days.contains(formatStudyDay(cursor))) {
      cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
    }
    var streak = 0;
    while (days.contains(formatStudyDay(cursor))) {
      streak++;
      cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
    }
    return streak;
  }

  static int _int(Object? value, {int fallback = 0}) =>
      value == null ? fallback : (value as num).toInt();
}
