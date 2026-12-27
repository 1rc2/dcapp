import '../../core/ids.dart';
import '../../core/study_day.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/study/review_source.dart';
import '../db/app_database.dart';

/// 复习流水仓储：统计、打卡、AI 诊断的数据源。
class SqliteReviewRepository implements ReviewRepository {
  SqliteReviewRepository({
    required AppDatabase database,
    required IdGenerator ids,
    this.dayStartHour = defaultStudyDayStartHour,
  })  : _database = database,
        _ids = ids;

  final AppDatabase _database;
  final IdGenerator _ids;
  final int dayStartHour;

  @override
  Future<void> logReview({
    required String wordItemId,
    required String wordBookId,
    required String questionType,
    required int quality,
    required bool correct,
    required bool isNew,
    required Duration elapsed,
    required DateTime reviewedAt,
    ReviewSource source = ReviewSource.study,
  }) async {
    final db = await _database.database;
    await db.insert('review_log', {
      'id': _ids.next(),
      'word_item_id': wordItemId,
      'word_book_id': wordBookId,
      'question_type': questionType,
      'quality': quality.clamp(0, 5),
      'is_correct': correct ? 1 : 0,
      'is_new': isNew ? 1 : 0,
      'duration_ms': elapsed.inMilliseconds,
      'reviewed_day': studyDayKey(reviewedAt, dayStartHour: dayStartHour),
      'created_at': reviewedAt.millisecondsSinceEpoch,
      'source': source.dbValue,
    });
  }

  @override
  Future<Map<String, int>> ratingCounts({String? bookId}) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      'SELECT rating, COUNT(*) AS c FROM review_log '
      'WHERE rating IS NOT NULL'
      '${bookId == null ? '' : ' AND word_book_id = ?'} '
      'GROUP BY rating',
      [?bookId],
    );
    return {
      for (final row in rows)
        row['rating'] as String: (row['c'] as num).toInt(),
    };
  }

  @override
  Future<int> newLearnedToday(String bookId, DateTime now) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      '''SELECT COUNT(DISTINCT word_item_id) AS c FROM review_log
         WHERE word_book_id = ? AND reviewed_day = ? AND is_new = 1''',
      [bookId, studyDayKey(now, dayStartHour: dayStartHour)],
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<List<DailyCount>> dailyCounts({
    String? bookId,
    required DateTime from,
    required DateTime to,
  }) async {
    final db = await _database.database;
    final fromKey = studyDayKey(from, dayStartHour: dayStartHour);
    final toKey = studyDayKey(to, dayStartHour: dayStartHour);
    final rows = await db.rawQuery(
      '''SELECT reviewed_day AS day,
                SUM(CASE WHEN source = 'study' THEN is_new ELSE 0 END) AS new_words,
                SUM(CASE WHEN source = 'study' THEN 1 ELSE 0 END) AS reviews,
                SUM(CASE WHEN source = 'wrong_book' THEN 1 ELSE 0 END) AS retrain,
                SUM(CASE WHEN is_correct = 0 THEN 1 ELSE 0 END) AS wrong
         FROM review_log
         WHERE reviewed_day BETWEEN ? AND ?
           ${bookId == null ? '' : 'AND word_book_id = ?'}
         GROUP BY reviewed_day
         ORDER BY reviewed_day ASC''',
      [fromKey, toKey, ?bookId],
    );
    return rows
        .map((row) => DailyCount(
              day: row['day'] as String,
              newWords: (row['new_words'] as num?)?.toInt() ?? 0,
              reviews: (row['reviews'] as num?)?.toInt() ?? 0,
              wrong: (row['wrong'] as num?)?.toInt() ?? 0,
              retrain: (row['retrain'] as num?)?.toInt() ?? 0,
            ))
        .toList(growable: false);
  }
}
