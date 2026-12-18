import '../../core/clock.dart';
import '../../domain/ai/reading_test.dart';
import '../db/app_database.dart';

/// 阅读测试的词源（06 文档 A3.1）：
///   * 只取已学（status ≠ new）或近 7 天有作答的词；
///   * 优先半熟（learning/review 且未答错），不足时用最近学习的词补；
///   * 只读，不写任何字段。
class SqliteReadingWordSource implements ReadingWordSource {
  SqliteReadingWordSource({
    required AppDatabase database,
    Clock clock = const SystemClock(),
  }) : _database = database,
       _clock = clock;

  final AppDatabase _database;
  final Clock _clock;

  static const String _from = '''
    FROM word_item i
    JOIN word_book b ON b.id = i.word_book_id
    WHERE i.deleted_at IS NULL AND b.deleted_at IS NULL AND b.state = 'active'
      AND (i.status <> 'new' OR EXISTS (
        SELECT 1 FROM review_log l2
        WHERE l2.word_item_id = i.id AND l2.created_at >= ?
      ))''';

  @override
  Future<int> learnedWordCount() async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c $_from',
      [_recentCutoff()],
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<List<ReadingWordCandidate>> pick({
    required int count,
    int offset = 0,
  }) async {
    if (count <= 0) return const [];
    final db = await _database.database;
    final rows = await db.rawQuery(
      '''SELECT i.id, i.word, i.status, i.last_review_correct,
                (SELECT d.text FROM word_definition d
                  WHERE d.word_item_id = i.id AND d.deleted_at IS NULL
                  ORDER BY CASE d.source
                             WHEN 'user_import' THEN 0
                             WHEN 'local_dict' THEN 1
                             ELSE 2 END,
                           d.position, d.created_at
                  LIMIT 1) AS definition
         $_from
           AND EXISTS (SELECT 1 FROM word_definition d2
                       WHERE d2.word_item_id = i.id AND d2.deleted_at IS NULL)
         ORDER BY CASE WHEN i.status IN ('learning','review')
                        AND (i.last_review_correct IS NULL OR i.last_review_correct = 1)
                       THEN 0 ELSE 1 END,
                  COALESCE((SELECT MAX(l3.created_at) FROM review_log l3
                            WHERE l3.word_item_id = i.id), i.last_review_at, 0) DESC,
                  i.position ASC, i.word_key ASC
         LIMIT ? OFFSET ?''',
      [_recentCutoff(), count, offset],
    );

    return rows
        .map((row) {
          final status = row['status'] as String? ?? 'new';
          final correct = (row['last_review_correct'] as num?)?.toInt();
          return ReadingWordCandidate(
            wordItemId: row['id'] as String,
            word: row['word'] as String,
            definition: (row['definition'] as String? ?? '').trim(),
            halfKnown:
                (status == 'learning' || status == 'review') && correct != 0,
          );
        })
        .where((candidate) => candidate.definition.isNotEmpty)
        .toList(growable: false);
  }

  int _recentCutoff() => _clock
      .now()
      .subtract(const Duration(days: 7))
      .millisecondsSinceEpoch;
}
