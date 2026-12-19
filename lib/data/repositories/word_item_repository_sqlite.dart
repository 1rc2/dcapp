import 'package:sqflite/sqflite.dart';

import '../../core/clock.dart';
import '../../core/failure.dart';
import '../../core/ids.dart';
import '../../core/text/word_normalizer.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/entities/word_item.dart';
import '../../domain/repositories/repositories.dart';
import '../db/app_database.dart';
import 'word_row_mapper.dart';

/// word_item / word_definition 的 SQLite 实现。
///
/// 约定（08 文档第 7 节）：禁止在仓储之外拼 SQL；所有查询必须带 word_book_id，
/// 时间统一 epoch 毫秒，软删除行一律过滤。
class SqliteWordItemRepository implements WordItemRepository {
  SqliteWordItemRepository(
    this._database, {
    Clock clock = const SystemClock(),
    IdGenerator? ids,
  })  : _clock = clock,
        _ids = ids ?? UuidIdGenerator();

  final AppDatabase _database;
  final Clock _clock;
  final IdGenerator _ids;

  @override
  Future<List<WordItem>> pageByBook(
    String bookId, {
    int limit = 50,
    int offset = 0,
    String? keyword,
    DefinitionFilter filter = DefinitionFilter.all,
  }) async {
    final db = await _database.database;
    final where = StringBuffer('i.word_book_id = ? AND i.deleted_at IS NULL');
    final args = <Object?>[bookId];

    final trimmed = keyword == null ? '' : normalizeWordKey(keyword);
    if (trimmed.isNotEmpty) {
      where.write(r" AND i.word_key LIKE ? ESCAPE '\'");
      args.add('${_escapeLike(trimmed)}%');
    }
    switch (filter) {
      case DefinitionFilter.all:
        break;
      case DefinitionFilter.userImport:
        where.write(_exists('user_import'));
      case DefinitionFilter.localDict:
        where.write('${_exists('local_dict')} AND NOT ${_exists('user_import')}');
      case DefinitionFilter.ai:
        where.write('${_exists('ai')} AND NOT ${_exists('user_import')} AND NOT ${_exists('local_dict')}');
      case DefinitionFilter.missing:
        where.write('NOT EXISTS (SELECT 1 FROM word_definition d '
            'WHERE d.word_item_id = i.id AND d.deleted_at IS NULL)');
    }
    args..add(limit)..add(offset);

    final rows = await db.rawQuery(
      '''SELECT ${WordRowMapper.itemColumns} FROM word_item i
         WHERE $where
         ORDER BY i.word_key, i.created_at
         LIMIT ? OFFSET ?''',
      args,
    );
    return _attachDefinitions(db, rows);
  }

  static String _exists(String source) =>
      "EXISTS (SELECT 1 FROM word_definition d WHERE d.word_item_id = i.id "
      "AND d.deleted_at IS NULL AND d.source = '$source')";

  /// 释义来源筛选的公共口径，列表与分组查询共用。
  static String _filterSql(DefinitionFilter filter) => switch (filter) {
        DefinitionFilter.all => '',
        DefinitionFilter.userImport => _exists('user_import'),
        DefinitionFilter.localDict =>
          '${_exists('local_dict')} AND NOT ${_exists('user_import')}',
        DefinitionFilter.ai =>
          '${_exists('ai')} AND NOT ${_exists('user_import')} AND NOT ${_exists('local_dict')}',
        DefinitionFilter.missing => 'NOT EXISTS (SELECT 1 FROM word_definition d '
            'WHERE d.word_item_id = i.id AND d.deleted_at IS NULL)',
      };

  @override
  Future<List<WordUnitSummary>> listUnits(String bookId) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      '''SELECT unit_index, unit_title, section_index, section_title, COUNT(*) AS c
         FROM word_item
         WHERE word_book_id = ? AND deleted_at IS NULL
         GROUP BY unit_index, section_index
         ORDER BY unit_index ASC, section_index ASC''',
      [bookId],
    );
    final units = <int, List<WordSectionSummary>>{};
    final unitTitles = <int, String?>{};
    for (final row in rows) {
      final unitIndex = (row['unit_index'] as num?)?.toInt() ?? 0;
      final count = (row['c'] as num?)?.toInt() ?? 0;
      unitTitles.putIfAbsent(unitIndex, () => row['unit_title'] as String?);
      units.putIfAbsent(unitIndex, () => []).add(
            WordSectionSummary(
              sectionIndex: (row['section_index'] as num?)?.toInt() ?? 0,
              title: row['section_title'] as String?,
              wordCount: count,
            ),
          );
    }
    return [
      for (final entry in units.entries)
        WordUnitSummary(
          unitIndex: entry.key,
          title: unitTitles[entry.key],
          wordCount: entry.value.fold<int>(0, (sum, s) => sum + s.wordCount),
          sections: entry.value,
        ),
    ];
  }

  @override
  Future<List<WordItem>> pageByUnit(
    String bookId, {
    required int unitIndex,
    int limit = 100,
    int offset = 0,
    DefinitionFilter filter = DefinitionFilter.all,
  }) async {
    final db = await _database.database;
    final where = StringBuffer(
      'i.word_book_id = ? AND i.deleted_at IS NULL AND i.unit_index = ?',
    );
    final args = <Object?>[bookId, unitIndex];
    final filterSql = _filterSql(filter);
    if (filterSql.isNotEmpty) where.write(' AND $filterSql');
    args..add(limit)..add(offset);

    final rows = await db.rawQuery(
      '''SELECT ${WordRowMapper.itemColumns} FROM word_item i
         WHERE $where
         ORDER BY i.section_index, i.position, i.created_at
         LIMIT ? OFFSET ?''',
      args,
    );
    return _attachDefinitions(db, rows);
  }

  @override
  Future<WordItem?> findById(String id) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      'SELECT ${WordRowMapper.itemColumns} FROM word_item WHERE id = ? AND deleted_at IS NULL',
      [id],
    );
    if (rows.isEmpty) return null;
    final items = await _attachDefinitions(db, rows);
    return items.first;
  }

  @override
  Future<List<WordItem>> dueQueue(
    String bookId, {
    required DateTime now,
    int limit = 100,
  }) async {
    final db = await _database.database;
    // 错词优先，其余按到期时间；命中 ix_word_item_due。
    final rows = await db.rawQuery(
      '''SELECT ${WordRowMapper.itemColumns} FROM word_item
         WHERE word_book_id = ? AND deleted_at IS NULL
           AND cut_at IS NULL
           AND status <> 'suspended'
           AND next_review_at IS NOT NULL AND next_review_at <= ?
         ORDER BY CASE WHEN last_review_correct = 0 THEN 0 ELSE 1 END,
                  next_review_at ASC
         LIMIT ?''',
      [bookId, now.millisecondsSinceEpoch, limit],
    );
    return _attachDefinitions(db, rows);
  }

  @override
  Future<List<WordItem>> newQueue(String bookId, {int limit = 20}) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      '''SELECT ${WordRowMapper.itemColumns} FROM word_item
         WHERE word_book_id = ? AND deleted_at IS NULL AND status = 'new'
           AND cut_at IS NULL
         ORDER BY position ASC, created_at ASC, word_key ASC
         LIMIT ?''',
      [bookId, limit],
    );
    return _attachDefinitions(db, rows);
  }

  @override
  Future<List<WordItem>> wrongWords(String bookId, {int limit = 100}) async {
    final db = await _database.database;
    // 命中 ix_word_item_wrong(last_review_correct, word_book_id, wrong_at)。
    final rows = await db.rawQuery(
      '''SELECT ${WordRowMapper.itemColumns} FROM word_item
         WHERE last_review_correct = 0 AND word_book_id = ? AND deleted_at IS NULL
           AND cut_at IS NULL
         ORDER BY wrong_at DESC
         LIMIT ?''',
      [bookId, limit],
    );
    return _attachDefinitions(db, rows);
  }

  @override
  Future<void> setCut(String wordItemId, {required bool cut}) async {
    final db = await _database.database;
    final now = _clock.now().millisecondsSinceEpoch;
    final affected = await db.update(
      'word_item',
      {
        'cut_at': cut ? now : null,
        'updated_at': now,
      },
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [wordItemId],
    );
    if (affected == 0) {
      throw const ValidationFailure('单词不存在或已删除。');
    }
  }

  @override
  Future<List<WordItem>> cutWords(
    String bookId, {
    int limit = 200,
    int offset = 0,
  }) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      '''SELECT ${WordRowMapper.itemColumns} FROM word_item
         WHERE word_book_id = ? AND deleted_at IS NULL AND cut_at IS NOT NULL
         ORDER BY cut_at DESC
         LIMIT ? OFFSET ?''',
      [bookId, limit, offset],
    );
    return _attachDefinitions(db, rows);
  }

  @override
  Future<List<WordItem>> sampleForTest(
    String bookId, {
    required int limit,
  }) async {
    final db = await _database.database;
    // 整本书随机抽（含已学词），只排除斩词与没有释义的词：
    // 测试局不关心学习进度，但无释义词出不了选择题。
    final rows = await db.rawQuery(
      '''SELECT ${WordRowMapper.itemColumns} FROM word_item i
         WHERE i.word_book_id = ? AND i.deleted_at IS NULL AND i.cut_at IS NULL
           AND EXISTS (SELECT 1 FROM word_definition d
                       WHERE d.word_item_id = i.id AND d.deleted_at IS NULL)
         ORDER BY RANDOM()
         LIMIT ?''',
      [bookId, limit],
    );
    return _attachDefinitions(db, rows);
  }

  @override
  Future<void> markWrongForRetry(String wordItemId) async {
    final db = await _database.database;
    final now = _clock.now().millisecondsSinceEpoch;
    // 测试局「加入错词重练」：只写错词本口径（last_review_correct / wrong_at）。
    // 故意不碰 ease_factor / interval_days / repetitions / next_review_at。
    final affected = await db.update(
      'word_item',
      {
        'last_review_correct': 0,
        'wrong_at': now,
        'updated_at': now,
      },
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [wordItemId],
    );
    if (affected == 0) {
      throw const ValidationFailure('单词不存在或已删除。');
    }
  }

  @override
  Future<int> cutCount(String bookId) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      '''SELECT COUNT(*) AS c FROM word_item
         WHERE word_book_id = ? AND deleted_at IS NULL AND cut_at IS NOT NULL''',
      [bookId],
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<void> dismissWrongWord(String wordItemId) async {
    final db = await _database.database;
    final now = _clock.now().millisecondsSinceEpoch;
    // 只清「最近答错」标记：调度、间隔、历史流水都不动。
    // 之后再次答错时 commit 会重新写 0 + wrong_at，自动回流错词本。
    final affected = await db.update(
      'word_item',
      {
        'last_review_correct': 1,
        'wrong_at': null,
        'updated_at': now,
      },
      where: '''
        id = ? AND deleted_at IS NULL
        AND last_review_correct = 0
      ''',
      whereArgs: [wordItemId],
    );
    if (affected == 0) {
      // 已经不在错词本里也算成功（幂等），只有词条不存在才报错。
      final rows = await db.query(
        'word_item',
        columns: ['id'],
        where: 'id = ? AND deleted_at IS NULL',
        whereArgs: [wordItemId],
        limit: 1,
      );
      if (rows.isEmpty) throw const ValidationFailure('单词不存在或已删除。');
    }
  }

  @override
  Future<void> updateDefinition({
    required String wordItemId,
    required String definitionId,
    required String text,
  }) async {
    final normalized = normalizeDefinitionDisplay(text);
    if (normalized.isEmpty) {
      throw const ValidationFailure('释义不能为空。', field: 'definition');
    }
    final db = await _database.database;
    await _ensureEditable(db, wordItemId);
    final now = _clock.now().millisecondsSinceEpoch;
    try {
      await db.transaction((txn) async {
        final affected = await txn.rawUpdate(
          '''UPDATE word_definition
             SET text = ?, text_key = ?, source = 'user_import', updated_at = ?
             WHERE id = ? AND word_item_id = ? AND deleted_at IS NULL''',
          [normalized, normalizeDefinitionKey(normalized), now, definitionId, wordItemId],
        );
        if (affected == 0) {
          throw const ValidationFailure('释义不存在或已被删除。');
        }
        await txn.update(
          'word_item',
          {'updated_at': now},
          where: 'id = ?',
          whereArgs: [wordItemId],
        );
      });
    } on DatabaseException catch (error) {
      if (error.isUniqueConstraintError()) {
        throw const ValidationFailure('该释义已存在，无需重复添加。');
      }
      rethrow;
    }
  }

  @override
  Future<void> addDefinition({required String wordItemId, required String text}) async {
    final normalized = normalizeDefinitionDisplay(text);
    if (normalized.isEmpty) {
      throw const ValidationFailure('释义不能为空。', field: 'definition');
    }
    final db = await _database.database;
    await _ensureEditable(db, wordItemId);
    final now = _clock.now().millisecondsSinceEpoch;
    try {
      await db.transaction((txn) async {
        final exists = await txn.query(
          'word_item',
          columns: ['id'],
          where: 'id = ? AND deleted_at IS NULL',
          whereArgs: [wordItemId],
          limit: 1,
        );
        if (exists.isEmpty) {
          throw const ValidationFailure('单词不存在或已删除。');
        }
        await txn.insert('word_definition', {
          'id': _ids.next(),
          'word_item_id': wordItemId,
          'text': normalized,
          'source': 'user_import',
          'position': 0,
          'text_key': normalizeDefinitionKey(normalized),
          'created_at': now,
          'updated_at': now,
          'deleted_at': null,
        });
        await txn.update(
          'word_item',
          {'updated_at': now},
          where: 'id = ?',
          whereArgs: [wordItemId],
        );
      });
    } on DatabaseException catch (error) {
      if (error.isUniqueConstraintError()) {
        throw const ValidationFailure('该释义已存在，无需重复添加。');
      }
      rethrow;
    }
  }

  @override
  Future<void> deleteDefinition(String definitionId) async {
    final db = await _database.database;
    final now = _clock.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'word_definition',
        columns: ['word_item_id'],
        where: 'id = ? AND deleted_at IS NULL',
        whereArgs: [definitionId],
        limit: 1,
      );
      if (rows.isEmpty) return;
      await _ensureEditable(txn, rows.first['word_item_id'] as String);
      await txn.update(
        'word_definition',
        {'deleted_at': now, 'updated_at': now},
        where: 'id = ?',
        whereArgs: [definitionId],
      );
      await txn.update(
        'word_item',
        {'updated_at': now},
        where: 'id = ?',
        whereArgs: [rows.first['word_item_id']],
      );
    });
  }

  @override
  Future<void> updateAfterReview(
    String wordItemId,
    SchedulingState state, {
    required bool correct,
    required DateTime reviewedAt,
  }) async {
    final db = await _database.database;
    await db.update(
      'word_item',
      SqliteWordItemRepository.reviewUpdateValues(
        state,
        correct: correct,
        reviewedAt: reviewedAt,
      ),
      where: 'id = ?',
      whereArgs: [wordItemId],
    );
  }

  /// 与 [ReviewRepository.logReview] 共用，保证「一次答题一个事务」时字段一致。
  static Map<String, Object?> reviewUpdateValues(
    SchedulingState state, {
    required bool correct,
    required DateTime reviewedAt,
  }) {
    return {
      'status': state.status.dbValue,
      'ease_factor': state.easeFactor,
      'interval_days': state.intervalDays,
      'repetitions': state.repetitions,
      'lapses': state.lapses,
      'next_review_at': WordRowMapper.millis(state.nextReviewAt),
      'last_review_at': WordRowMapper.millis(state.lastReviewAt ?? reviewedAt),
      'last_review_correct': correct ? 1 : 0,
      'wrong_at': correct ? null : reviewedAt.millisecondsSinceEpoch,
      'updated_at': reviewedAt.millisecondsSinceEpoch,
    };
  }

  @override
  Future<void> softDelete(String wordItemId) async {
    final db = await _database.database;
    final now = _clock.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await txn.update(
        'word_definition',
        {'deleted_at': now, 'updated_at': now},
        where: 'word_item_id = ? AND deleted_at IS NULL',
        whereArgs: [wordItemId],
      );
      await txn.update(
        'word_item',
        {'deleted_at': now, 'updated_at': now},
        where: 'id = ?',
        whereArgs: [wordItemId],
      );
    });
  }

  /// 官方词书只读：禁止改释义/补释义/删释义（05 文档 §2.3）。
  static Future<void> _ensureEditable(DatabaseExecutor db, String wordItemId) async {
    final rows = await db.rawQuery(
      '''SELECT b.source_book_id
         FROM word_item i
         JOIN word_book b ON b.id = i.word_book_id
         WHERE i.id = ? LIMIT 1''',
      [wordItemId],
    );
    if (rows.isNotEmpty && rows.first['source_book_id'] != null) {
      throw const ValidationFailure('官方词书不能修改。想改释义可以导出后导入成自己的词书。');
    }
  }

  /// 一次性带出整页释义，避免 N+1（08 文档 findById 约定）。
  Future<List<WordItem>> _attachDefinitions(
    DatabaseExecutor db,
    List<Map<String, Object?>> rows,
  ) async {
    if (rows.isEmpty) return const [];
    final ids = rows.map((row) => row['id'] as String).toList(growable: false);
    final byItem = <String, List<WordDefinition>>{};

    const chunkSize = 400;
    for (var start = 0; start < ids.length; start += chunkSize) {
      final end = (start + chunkSize < ids.length) ? start + chunkSize : ids.length;
      final chunk = ids.sublist(start, end);
      final placeholders = List.filled(chunk.length, '?').join(',');
      final definitions = await db.rawQuery(
        '''SELECT ${WordRowMapper.definitionColumns} FROM word_definition
           WHERE word_item_id IN ($placeholders) AND deleted_at IS NULL''',
        chunk,
      );
      for (final row in definitions) {
        byItem
            .putIfAbsent(row['word_item_id'] as String, () => [])
            .add(WordRowMapper.definitionFromRow(row));
      }
    }

    return rows
        .map((row) => WordRowMapper.itemFromRow(
              row,
              definitions: byItem[row['id']] ?? const [],
            ))
        .toList(growable: false);
  }

  static String _escapeLike(String input) =>
      input.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');
}
