import '../../core/clock.dart';
import '../../core/failure.dart';
import '../../core/ids.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/repositories/repositories.dart';
import '../db/app_database.dart';

/// 词书仓储：列表、创建、重命名、软删除、按书统计。
class SqliteWordBookRepository implements WordBookRepository {
  SqliteWordBookRepository({
    required AppDatabase database,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
  }) : _database = database,
       _ids = ids,
       _clock = clock;

  final AppDatabase _database;
  final IdGenerator _ids;
  final Clock _clock;

  static const String _columns =
      'id, name, description, source_book_id, edition, daily_new_limit, daily_review_limit, '
      'sort_order, state, created_at, updated_at, deleted_at';

  @override
  Future<List<WordBook>> listBooks({bool includeDeleted = false}) async {
    final db = await _database.database;
    final rows = await db.rawQuery('''SELECT $_columns FROM word_book
         ${includeDeleted ? '' : 'WHERE deleted_at IS NULL'}
         ORDER BY sort_order ASC, updated_at DESC''');
    return rows.map(_fromRow).toList(growable: false);
  }

  @override
  Future<WordBook?> findById(String id) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      'SELECT $_columns FROM word_book WHERE id = ? AND deleted_at IS NULL',
      [id],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  @override
  Future<WordBook> create({
    required String name,
    String? description,
    int dailyNewLimit = 20,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const ValidationFailure('词书名称不能为空。', field: 'name');
    }
    if (dailyNewLimit < 0) {
      throw const ValidationFailure('每日新词上限不能为负数。', field: 'dailyNewLimit');
    }

    final db = await _database.database;
    final now = _clock.now();
    final trimmedDescription = description?.trim();
    final book = WordBook(
      id: _ids.next(),
      name: trimmed,
      description: (trimmedDescription == null || trimmedDescription.isEmpty)
          ? null
          : trimmedDescription,
      dailyNewLimit: dailyNewLimit,
      createdAt: now,
      updatedAt: now,
    );

    await db.insert('word_book', {
      'id': book.id,
      'name': book.name,
      'description': book.description,
      'source_book_id': null,
      'daily_new_limit': book.dailyNewLimit,
      'daily_review_limit': book.dailyReviewLimit,
      'sort_order': 0,
      'state': BookState.active.dbValue,
      'created_at': now.millisecondsSinceEpoch,
      'updated_at': now.millisecondsSinceEpoch,
      'deleted_at': null,
    });
    return book;
  }

  @override
  Future<void> rename(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const ValidationFailure('词书名称不能为空。', field: 'name');
    }
    final db = await _database.database;
    final rows = await db.query(
      'word_book',
      columns: ['source_book_id'],
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw const ValidationFailure('词书不存在或已删除。');
    }
    if (rows.first['source_book_id'] != null) {
      throw const ValidationFailure('官方词书是只读的，不能改名。');
    }
    final affected = await db.update(
      'word_book',
      {'name': trimmed, 'updated_at': _clock.now().millisecondsSinceEpoch},
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
    );
    if (affected == 0) {
      throw const ValidationFailure('词书不存在或已删除。');
    }
  }

  @override
  Future<void> softDelete(String id) async {
    final db = await _database.database;
    final rows = await db.query(
      'word_book',
      columns: ['source_book_id', 'state'],
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return;
    if (rows.first['source_book_id'] != null &&
        rows.first['state'] != 'removed') {
      throw const ValidationFailure('官方词书请先移出计划，再删除。');
    }
    final now = _clock.now().millisecondsSinceEpoch;
    await db.update(
      'word_book',
      {'deleted_at': now, 'updated_at': now},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  @override
  Future<void> setPlanState(String id, {required bool inPlan}) async {
    final db = await _database.database;
    final affected = await db.update(
      'word_book',
      {
        'state': inPlan ? BookState.active.dbValue : BookState.removed.dbValue,
        'updated_at': _clock.now().millisecondsSinceEpoch,
      },
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
    );
    if (affected == 0) {
      throw const ValidationFailure('词书不存在或已删除。');
    }
  }

  @override
  Future<BookStats> stats(String bookId) async {
    final db = await _database.database;
    final now = _clock.now().millisecondsSinceEpoch;
    final rows = await db.rawQuery(
      '''SELECT
           COUNT(*) AS total,
           COALESCE(SUM(CASE WHEN status IN ('learning','review','mastered') THEN 1 ELSE 0 END), 0) AS learned,
           COALESCE(SUM(CASE WHEN status = 'mastered' THEN 1 ELSE 0 END), 0) AS mastered,
           COALESCE(SUM(CASE
             WHEN next_review_at IS NOT NULL AND next_review_at <= ? AND status <> 'suspended'
             THEN 1 ELSE 0 END), 0) AS due_today
         FROM word_item
         WHERE word_book_id = ? AND deleted_at IS NULL''',
      [now, bookId],
    );
    final row = rows.first;
    return BookStats(
      total: (row['total'] as num?)?.toInt() ?? 0,
      learned: (row['learned'] as num?)?.toInt() ?? 0,
      mastered: (row['mastered'] as num?)?.toInt() ?? 0,
      dueToday: (row['due_today'] as num?)?.toInt() ?? 0,
    );
  }

  static WordBook _fromRow(Map<String, Object?> row) {
    return WordBook(
      id: row['id'] as String,
      name: row['name'] as String,
      description: row['description'] as String?,
      sourceBookId: row['source_book_id'] as String?,
      edition: row['edition'] as String? ?? 'full',
      dailyNewLimit: (row['daily_new_limit'] as num?)?.toInt() ?? 20,
      dailyReviewLimit: (row['daily_review_limit'] as num?)?.toInt() ?? 60,
      sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
      state: BookState.fromDb(row['state'] as String?),
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as num?)?.toInt() ?? 0,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (row['updated_at'] as num?)?.toInt() ?? 0,
      ),
      deletedAt: row['deleted_at'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (row['deleted_at'] as num).toInt(),
            ),
    );
  }
}
