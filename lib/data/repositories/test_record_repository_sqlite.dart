import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/study/test_records.dart';
import '../db/app_database.dart';

/// 0.14 测试局记录：独立表，不写 review_log / session_word_result，
/// 也不改 word_item 的任何调度字段。
class SqliteTestRecordRepository implements TestRecordRepository {
  SqliteTestRecordRepository({
    required AppDatabase database,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
  })  : _database = database,
        _ids = ids,
        _clock = clock;

  final AppDatabase _database;
  final IdGenerator _ids;
  final Clock _clock;

  @override
  Future<TestSessionRecord> saveSession({
    required String? bookId,
    required String bookName,
    required DateTime startedAt,
    required DateTime finishedAt,
    required List<TestAnswerDraft> answers,
  }) async {
    final db = await _database.database;
    final id = _ids.next();
    final createdAt = _clock.now();
    final correct = answers.where((answer) => answer.correct).length;
    final wrong = answers.length - correct;

    await db.transaction((txn) async {
      await txn.insert('test_session', {
        'id': id,
        'book_id': bookId,
        'book_name': bookName,
        'question_count': answers.length,
        'correct_count': correct,
        'wrong_count': wrong,
        'started_at': startedAt.millisecondsSinceEpoch,
        'finished_at': finishedAt.millisecondsSinceEpoch,
        'created_at': createdAt.millisecondsSinceEpoch,
      });
      for (final answer in answers) {
        await txn.insert('test_answer', {
          'id': _ids.next(),
          'session_id': id,
          'word_item_id': answer.wordItemId,
          'word': answer.word,
          'question_type': answer.questionType,
          'correct': answer.correct ? 1 : 0,
          'chosen': answer.chosen,
          'correct_text': answer.correctText,
          'source': answer.source,
          'created_at': finishedAt.millisecondsSinceEpoch,
        });
      }
    });

    return TestSessionRecord(
      id: id,
      bookId: bookId,
      bookName: bookName,
      questionCount: answers.length,
      correctCount: correct,
      wrongCount: wrong,
      startedAt: startedAt,
      finishedAt: finishedAt,
      createdAt: createdAt,
    );
  }

  @override
  Future<List<TestSessionRecord>> history({int limit = 20}) async {
    final db = await _database.database;
    final rows = await db.query(
      'test_session',
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(_sessionFromRow).toList(growable: false);
  }

  @override
  Future<List<TestAnswerRecord>> answersFor(String sessionId) async {
    final db = await _database.database;
    final rows = await db.query(
      'test_answer',
      where: 'session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'created_at ASC, id ASC',
    );
    return rows.map(_answerFromRow).toList(growable: false);
  }

  static TestSessionRecord _sessionFromRow(Map<String, Object?> row) {
    return TestSessionRecord(
      id: row['id'] as String,
      bookId: row['book_id'] as String?,
      bookName: row['book_name'] as String? ?? '',
      questionCount: (row['question_count'] as num?)?.toInt() ?? 0,
      correctCount: (row['correct_count'] as num?)?.toInt() ?? 0,
      wrongCount: (row['wrong_count'] as num?)?.toInt() ?? 0,
      startedAt: _date(row['started_at']) ?? DateTime.now(),
      finishedAt: _date(row['finished_at']),
      createdAt: _date(row['created_at']) ?? DateTime.now(),
    );
  }

  static TestAnswerRecord _answerFromRow(Map<String, Object?> row) {
    return TestAnswerRecord(
      id: row['id'] as String,
      sessionId: row['session_id'] as String,
      wordItemId: row['word_item_id'] as String?,
      word: row['word'] as String? ?? '',
      questionType: row['question_type'] as String? ?? '',
      correct: (row['correct'] as num?)?.toInt() == 1,
      chosen: row['chosen'] as String? ?? '',
      correctText: row['correct_text'] as String? ?? '',
      source: row['source'] as String?,
      createdAt: _date(row['created_at']) ?? DateTime.now(),
    );
  }

  static DateTime? _date(Object? value) {
    final millis = (value as num?)?.toInt();
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }
}
