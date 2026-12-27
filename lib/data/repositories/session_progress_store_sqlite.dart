import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import '../../domain/study/session_progress.dart';
import '../db/app_database.dart';

/// `quiz_progress` 的读写：一局一条，按 bookId + mode 定位。
///
/// 恢复失败（JSON 损坏 / 词条被删）一律当作「没有可续的局」，由控制器重新开局，
/// 不能让一条脏记录把刷题入口卡死。
class SqliteSessionProgressStore implements SessionProgressStore {
  SqliteSessionProgressStore({required AppDatabase database})
      : _database = database;

  final AppDatabase _database;

  @override
  Future<SessionProgress?> load({
    required String bookId,
    required String mode,
  }) async {
    final db = await _database.database;
    final rows = await db.query(
      'quiz_progress',
      where: 'book_id = ? AND mode = ?',
      whereArgs: [bookId, mode],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    return SessionProgress.decode(
      bookId: bookId,
      mode: mode,
      cursorFallback: (row['cursor'] as num?)?.toInt() ?? 0,
      cardsJson: row['queue_json'] as String? ?? '',
      runsJson: row['runs_json'] as String? ?? '',
      metaJson: row['meta_json'] as String? ?? '',
    );
  }

  @override
  Future<void> save(SessionProgress progress) async {
    final db = await _database.database;
    await db.insert(
      'quiz_progress',
      {
        'book_id': progress.bookId,
        'mode': progress.mode,
        'session_id': progress.sessionId,
        'started_at': progress.startedAt.millisecondsSinceEpoch,
        'updated_at': progress.updatedAt.millisecondsSinceEpoch,
        'cursor': progress.cursor,
        'queue_json': progress.encodeCards(),
        'runs_json': progress.encodeRuns(),
        'meta_json': progress.encodeMeta(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> clear({required String bookId, required String mode}) async {
    final db = await _database.database;
    await db.delete(
      'quiz_progress',
      where: 'book_id = ? AND mode = ?',
      whereArgs: [bookId, mode],
    );
  }
}
