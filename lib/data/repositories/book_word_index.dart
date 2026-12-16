import '../../domain/import/import_ports.dart';
import '../db/app_database.dart';

/// 书内查重：只查 word_key，不加载整词。
/// 分块是为了避开 SQLite 999 个变量上限；1 万词约 25 次索引查询。
class SqliteBookWordIndex implements BookWordIndexPort {
  SqliteBookWordIndex(this._database);

  final AppDatabase _database;

  @override
  Future<Set<String>> existingWordKeys({
    required String wordBookId,
    required Iterable<String> wordKeys,
  }) async {
    final keys = wordKeys.toSet().toList(growable: false);
    if (keys.isEmpty) return const {};

    final db = await _database.database;
    final existing = <String>{};
    const chunkSize = 400;

    for (var start = 0; start < keys.length; start += chunkSize) {
      final end = (start + chunkSize < keys.length) ? start + chunkSize : keys.length;
      final chunk = keys.sublist(start, end);
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await db.rawQuery(
        '''SELECT word_key FROM word_item
           WHERE word_book_id = ? AND deleted_at IS NULL
             AND word_key IN ($placeholders)''',
        [wordBookId, ...chunk],
      );
      for (final row in rows) {
        final key = row['word_key'];
        if (key is String) existing.add(key);
      }
    }
    return existing;
  }
}
