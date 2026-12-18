import 'dart:convert';

import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../domain/ai/reading_test.dart';
import '../db/app_database.dart';

/// 阅读测试落库：只写 `reading_test_record`。
///
/// 明确不写 `word_item` 的任何调度字段（ease_factor / interval_days /
/// next_review_at / last_review_correct 等），也不写 `review_log`。
class SqliteReadingTestRepository implements ReadingTestRepository {
  SqliteReadingTestRepository({
    required AppDatabase database,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
  }) : _database = database,
       _ids = ids,
       _clock = clock;

  final AppDatabase _database;
  final IdGenerator _ids;
  final Clock _clock;

  @override
  Future<String> save(ReadingRecordDraft draft) async {
    final db = await _database.database;
    final id = _ids.next();
    await db.insert('reading_test_record', {
      'id': id,
      'book_id': draft.bookId,
      'word_ids': jsonEncode(draft.wordIds),
      'passage': draft.set.passage,
      'questions_json': draft.set.questionsJson(),
      'answers_json': jsonEncode({
        for (final entry in draft.answers.entries) '${entry.key}': entry.value,
      }),
      'score': draft.score,
      'model': draft.model,
      'prompt_version': draft.promptVersion,
      'created_at': _clock.now().millisecondsSinceEpoch,
      'duration_ms': draft.durationMs,
    });
    return id;
  }
}
