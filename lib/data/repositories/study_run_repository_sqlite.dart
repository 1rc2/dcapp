import '../../core/clock.dart';
import '../../domain/repositories/analysis_repositories.dart';
import '../../domain/study/learning_stats.dart';
import '../db/app_database.dart';

/// 整局耗时落库：一局一条，主键为刷题会话 id，重复提交只会命中同一条。
class SqliteStudyRunRepository implements StudyRunRepository {
  SqliteStudyRunRepository({
    required AppDatabase database,
    Clock clock = const SystemClock(),
  }) : _database = database,
       _clock = clock;

  final AppDatabase _database;
  final Clock _clock;

  @override
  Future<void> record(StudyRunDraft draft) async {
    final db = await _database.database;
    await db.rawInsert(
      '''INSERT OR IGNORE INTO study_run
         (id, book_id, mode, study_day, started_at, finished_at, active_ms,
          answered, correct, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)''',
      [
        draft.id,
        draft.bookId,
        draft.mode,
        draft.day,
        draft.startedAt.millisecondsSinceEpoch,
        draft.finishedAt.millisecondsSinceEpoch,
        draft.activeMs < 0 ? 0 : draft.activeMs,
        draft.answered,
        draft.correct,
        _clock.now().millisecondsSinceEpoch,
      ],
    );
  }

  @override
  Future<List<StudyRunSample>> recent({int limit = 20}) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      '''SELECT r.id, r.book_id, r.mode, r.study_day, r.started_at,
                r.active_ms, r.answered, r.correct,
                COALESCE(b.name, '') AS book_name
         FROM study_run r
         LEFT JOIN word_book b ON b.id = r.book_id
         ORDER BY r.started_at DESC
         LIMIT ?''',
      [limit.clamp(1, 100)],
    );
    return rows.map(_toSample).toList(growable: false);
  }

  static StudyRunSample _toSample(Map<String, Object?> row) {
    return StudyRunSample(
      id: row['id'] as String,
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
    );
  }
}
