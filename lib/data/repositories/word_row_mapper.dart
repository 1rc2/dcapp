import '../../domain/entities/word_definition.dart';
import '../../domain/entities/word_item.dart';

/// 行映射集中在一处：列名与 02 文档的 schema 一一对应。
/// 约定：库中时间统一为 epoch 毫秒，读出来转本地时间供领域层使用。
class WordRowMapper {
  const WordRowMapper._();

  static const String itemColumns =
      'id, word_book_id, word, word_key, position, unit_index, unit_title, '
      'section_index, section_title, phonetic, extend, note, status, '
      'ease_factor, interval_days, repetitions, lapses, next_review_at, last_review_at, '
      'ai_mastery_score, ai_mastery_level, ai_mastery_at, user_marked_level, '
      'last_review_correct, wrong_at, import_session_id, cut_at, created_at, updated_at, deleted_at';

  static const String definitionColumns =
      'id, word_item_id, text, source, position, created_at, updated_at, deleted_at';

  static WordItem itemFromRow(
    Map<String, Object?> row, {
    List<WordDefinition> definitions = const [],
  }) {
    return WordItem(
      id: row['id'] as String,
      wordBookId: row['word_book_id'] as String,
      word: row['word'] as String,
      wordKey: row['word_key'] as String,
      position: (row['position'] as num?)?.toInt() ?? 0,
      unitIndex: (row['unit_index'] as num?)?.toInt() ?? 0,
      unitTitle: row['unit_title'] as String?,
      sectionIndex: (row['section_index'] as num?)?.toInt() ?? 0,
      sectionTitle: row['section_title'] as String?,
      phonetic: row['phonetic'] as String?,
      extend: row['extend'] as String?,
      note: row['note'] as String?,
      scheduling: SchedulingState(
        status: WordStatus.fromDb(row['status'] as String? ?? 'new'),
        easeFactor: (row['ease_factor'] as num?)?.toDouble() ?? 2.5,
        intervalDays: (row['interval_days'] as num?)?.toInt() ?? 0,
        repetitions: (row['repetitions'] as num?)?.toInt() ?? 0,
        lapses: (row['lapses'] as num?)?.toInt() ?? 0,
        nextReviewAt: _time(row['next_review_at']),
        lastReviewAt: _time(row['last_review_at']),
      ),
      aiMasteryScore: (row['ai_mastery_score'] as num?)?.toInt(),
      aiMasteryLevel: MasteryLevel.fromDb(row['ai_mastery_level'] as String?),
      aiMasteryAt: _time(row['ai_mastery_at']),
      userMarkedLevel: MasteryLevel.fromDb(row['user_marked_level'] as String?),
      lastReviewCorrect: _boolOrNull(row['last_review_correct']),
      wrongAt: _time(row['wrong_at']),
      importSessionId: row['import_session_id'] as String?,
      cutAt: _time(row['cut_at']),
      definitions: definitions,
      createdAt: _time(row['created_at']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      updatedAt: _time(row['updated_at']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      deletedAt: _time(row['deleted_at']),
    );
  }

  static WordDefinition definitionFromRow(Map<String, Object?> row) {
    return WordDefinition(
      id: row['id'] as String,
      wordItemId: row['word_item_id'] as String,
      text: row['text'] as String,
      source: DefinitionSource.fromDb(row['source'] as String? ?? 'user_import'),
      position: (row['position'] as num?)?.toInt() ?? 0,
      createdAt: _time(row['created_at']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      updatedAt: _time(row['updated_at']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      deletedAt: _time(row['deleted_at']),
    );
  }

  static DateTime? _time(Object? value) {
    final millis = (value as num?)?.toInt();
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }

  static bool? _boolOrNull(Object? value) {
    final flag = (value as num?)?.toInt();
    return flag == null ? null : flag != 0;
  }

  /// 写入用：DateTime -> epoch 毫秒。
  static int? millis(DateTime? value) => value?.millisecondsSinceEpoch;
}
