import '../../core/study_day.dart';
import '../../domain/repositories/analysis_repositories.dart';
import '../../domain/study/learning_stats.dart';
import '../db/app_database.dart';

/// 近 N 天的作答、整局与计划进度聚合。
///
/// 只读：不修改 review_log / word_item / word_book 的任何字段。
class SqliteLearningStatsRepository implements LearningStatsRepository {
  SqliteLearningStatsRepository({
    required AppDatabase database,
    this.dayStartHour = defaultStudyDayStartHour,
  }) : _database = database;

  final AppDatabase _database;
  final int dayStartHour;

  @override
  Future<LearningStats> load({
    required DateTime now,
    int windowDays = 14,
  }) async {
    final db = await _database.database;
    final todayStart = studyDayStart(now, dayStartHour: dayStartHour);
    final window = windowDays.clamp(1, 90).toInt();
    final fromStart = DateTime(
      todayStart.year,
      todayStart.month,
      todayStart.day - (window - 1),
    );
    final fromKey = formatStudyDay(fromStart);
    final toKey = formatStudyDay(todayStart);

    final answerRows = await db.rawQuery(
      '''SELECT l.word_item_id AS word_item_id,
                COALESCE(i.word, '') AS word,
                l.question_type AS question_type,
                l.is_correct AS is_correct,
                COALESCE(l.duration_ms, 0) AS duration_ms,
                l.reviewed_day AS reviewed_day,
                l.is_new AS is_new
         FROM review_log l
         LEFT JOIN word_item i ON i.id = l.word_item_id
         WHERE l.reviewed_day BETWEEN ? AND ?
         ORDER BY l.created_at ASC''',
      [fromKey, toKey],
    );
    final answers = answerRows
        .map(
          (row) => StudyAnswerSample(
            wordItemId: (row['word_item_id'] as String?) ?? '',
            word: (row['word'] as String?) ?? '',
            questionType: (row['question_type'] as String?) ?? '',
            day: (row['reviewed_day'] as String?) ?? '',
            correct: ((row['is_correct'] as num?)?.toInt() ?? 0) == 1,
            durationMs: (row['duration_ms'] as num?)?.toInt() ?? 0,
            isNew: ((row['is_new'] as num?)?.toInt() ?? 0) == 1,
          ),
        )
        .toList(growable: false);

    final runRows = await db.rawQuery(
      '''SELECT r.id, r.book_id, r.mode, r.study_day, r.started_at,
                r.active_ms, r.answered, r.correct,
                COALESCE(b.name, '') AS book_name
         FROM study_run r
         LEFT JOIN word_book b ON b.id = r.book_id
         WHERE r.study_day BETWEEN ? AND ?
         ORDER BY r.started_at DESC''',
      [fromKey, toKey],
    );
    final runs = runRows
        .map(
          (row) => StudyRunSample(
            id: (row['id'] as String?) ?? '',
            bookId: (row['book_id'] as String?) ?? '',
            bookName: (row['book_name'] as String?) ?? '',
            mode: (row['mode'] as String?) ?? 'today',
            day: (row['study_day'] as String?) ?? '',
            startedAt: DateTime.fromMillisecondsSinceEpoch(
              (row['started_at'] as num?)?.toInt() ?? 0,
            ),
            activeMs: (row['active_ms'] as num?)?.toInt() ?? 0,
            answered: (row['answered'] as num?)?.toInt() ?? 0,
            correct: (row['correct'] as num?)?.toInt() ?? 0,
          ),
        )
        .toList(growable: false);

    final planRows = await db.rawQuery(
      '''SELECT b.id AS id,
                b.name AS name,
                b.daily_new_limit AS daily_new_limit,
                COUNT(i.id) AS total,
                COALESCE(SUM(CASE WHEN i.status IN ('learning','review','mastered')
                                  THEN 1 ELSE 0 END), 0) AS learned
         FROM word_book b
         LEFT JOIN word_item i
           ON i.word_book_id = b.id
          AND i.deleted_at IS NULL
          AND i.cut_at IS NULL
         WHERE b.deleted_at IS NULL AND b.state = 'active'
         GROUP BY b.id
         ORDER BY b.sort_order ASC, b.updated_at DESC''',
    );
    final plans = planRows
        .map(
          (row) => BookPlanSample(
            bookId: (row['id'] as String?) ?? '',
            name: (row['name'] as String?) ?? '',
            total: (row['total'] as num?)?.toInt() ?? 0,
            learned: (row['learned'] as num?)?.toInt() ?? 0,
            dailyNewLimit: (row['daily_new_limit'] as num?)?.toInt() ?? 0,
          ),
        )
        .toList(growable: false);

    // 今日任务量里的「到期复习」：只统计计划中的词书，口径与计划页一致。
    final dueRows = await db.rawQuery(
      '''SELECT COUNT(*) AS due
         FROM word_item i
         JOIN word_book b ON b.id = i.word_book_id
         WHERE i.deleted_at IS NULL
           AND i.cut_at IS NULL
           AND i.status <> 'suspended'
           AND i.next_review_at IS NOT NULL
           AND i.next_review_at <= ?
           AND b.deleted_at IS NULL
           AND b.state = 'active' ''',
      [now.millisecondsSinceEpoch],
    );
    final dueToday = (dueRows.first['due'] as num?)?.toInt() ?? 0;

    // 趋势固定按近 7 个学习日展示（稀疏数据也补齐 0，不用「有记录的天」冒充趋势）。
    final trendDays = <String>[
      for (var i = LearningStatsThresholds.trendDays - 1; i >= 0; i--)
        formatStudyDay(
          DateTime(todayStart.year, todayStart.month, todayStart.day - i),
        ),
    ];

    return LearningStats.build(
      answers: answers,
      runs: runs,
      plans: plans,
      days: trendDays,
      generatedAt: now,
      windowDays: window,
      dueToday: dueToday,
    );
  }
}
