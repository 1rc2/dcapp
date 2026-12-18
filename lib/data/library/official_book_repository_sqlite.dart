import 'package:sqflite/sqflite.dart';

import '../../core/clock.dart';
import '../../core/failure.dart';
import '../../core/ids.dart';
import '../../core/text/word_normalizer.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/library/official_library.dart';
import '../db/app_database.dart';
import '../dict/local_dictionary_repository.dart';

/// 官方词书：模板与词条来自只读 dict 资产，加入计划时落成本地 user_book。
///
/// 口径（05 文档 §3.2 / §4）：
///   * 词条与释义只在内置词库存一份；加入计划时按需把词条落到 word_item，
///     每本书的 SM-2 / 错词 / 统计因此完全独立；
///   * 移出计划只把 state 改成 removed，不删除任何进度；
///   * 同一本官方词书不能重复加入，移出后再加入恢复同一本。
class SqliteOfficialBookRepository implements OfficialBookRepository {
  SqliteOfficialBookRepository({
    required AppDatabase database,
    required LocalDictionaryRepository dictionary,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
  }) : _database = database,
       _dictionary = dictionary,
       _ids = ids,
       _clock = clock;

  final AppDatabase _database;
  final LocalDictionaryRepository _dictionary;
  final IdGenerator _ids;
  final Clock _clock;

  @override
  Future<List<OfficialBookSummary>> list() async {
    final templates = await _dictionary.officialBooks();
    if (templates.isEmpty) return const [];

    final db = await _database.database;
    final ownedRows = await db.rawQuery(
      '''SELECT id, source_book_id, state, name FROM word_book
         WHERE deleted_at IS NULL AND source_book_id IS NOT NULL''',
    );
    final owned = {
      for (final row in ownedRows) row['source_book_id'] as String: row,
    };

    final ownedBookIds = ownedRows
        .map((row) => row['id'] as String)
        .toList(growable: false);
    final progress = await _progressByBook(db, ownedBookIds);

    final summaries = <OfficialBookSummary>[];
    for (final template in templates) {
      final row = owned[template.id];
      final status = row == null
          ? OfficialBookStatus.notAdded
          : (row['state'] == 'removed'
                ? OfficialBookStatus.removed
                : OfficialBookStatus.active);
      final userBookId = row?['id'] as String?;
      final stat = progress[userBookId];
      summaries.add(
        OfficialBookSummary(
          id: template.id,
          title: template.title,
          tagRule: template.tagRule,
          sortOrder: template.sortOrder,
          wordCount: template.wordCount,
          license: template.license,
          source: _displaySource(template.source),
          status: status,
          userBookId: userBookId,
          learned: (stat?['learned'] as num?)?.toInt() ?? 0,
          dueCount: (stat?['due'] as num?)?.toInt() ?? 0,
          overlaps: status == OfficialBookStatus.active && userBookId != null
              ? await _overlapsOf(db, userBookId)
              : const [],
        ),
      );
    }
    return summaries;
  }

  /// 卡片上的来源：ECDICT 只显示缩写，用户导入词表保留完整来源（含书名）。
  static String _displaySource(String source) =>
      source.startsWith('ECDICT') ? 'ECDICT' : source;

  Future<Map<String, Map<String, Object?>>> _progressByBook(
    Database db,
    List<String> bookIds,
  ) async {
    if (bookIds.isEmpty) return const {};
    final now = _clock.now().millisecondsSinceEpoch;
    final placeholders = List.filled(bookIds.length, '?').join(',');
    final rows = await db.rawQuery(
      '''SELECT word_book_id AS book_id,
                COALESCE(SUM(CASE WHEN status IN ('learning','review','mastered') THEN 1 ELSE 0 END), 0) AS learned,
                COALESCE(SUM(CASE WHEN next_review_at IS NOT NULL AND next_review_at <= ?
                                   AND status <> 'suspended' THEN 1 ELSE 0 END), 0) AS due
         FROM word_item
         WHERE deleted_at IS NULL AND word_book_id IN ($placeholders)
         GROUP BY word_book_id''',
      [now, ...bookIds],
    );
    return {for (final row in rows) row['book_id'] as String: row};
  }

  /// 与其他「计划中」词书的重叠词数（官方书 + 我的词书）。
  Future<List<BookOverlap>> _overlapsOf(Database db, String bookId) async {
    final rows = await db.rawQuery(
      '''SELECT b2.name AS name, COUNT(*) AS c
         FROM word_item i
         JOIN word_item j ON j.word_key = i.word_key
                         AND j.deleted_at IS NULL
                         AND j.word_book_id <> i.word_book_id
         JOIN word_book b2 ON b2.id = j.word_book_id
                          AND b2.deleted_at IS NULL
                          AND b2.state = 'active'
         WHERE i.word_book_id = ? AND i.deleted_at IS NULL
         GROUP BY b2.id
         ORDER BY c DESC, b2.name ASC''',
      [bookId],
    );
    return rows
        .map(
          (row) => BookOverlap(
            bookName: row['name'] as String,
            count: (row['c'] as num?)?.toInt() ?? 0,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<WordBook?> findOwned(String sourceBookId) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      '''SELECT id, name, description, source_book_id, daily_new_limit, daily_review_limit,
                sort_order, state, created_at, updated_at, deleted_at
         FROM word_book
         WHERE deleted_at IS NULL AND source_book_id = ?
         ORDER BY created_at ASC LIMIT 1''',
      [sourceBookId],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    return WordBook(
      id: row['id'] as String,
      name: row['name'] as String,
      description: row['description'] as String?,
      sourceBookId: row['source_book_id'] as String?,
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
    );
  }

  @override
  Future<OfficialBookAddResult> addToPlan(String sourceBookId) async {
    final templates = await _dictionary.officialBooks();
    OfficialBookInfo? template;
    for (final item in templates) {
      if (item.id == sourceBookId) {
        template = item;
        break;
      }
    }
    if (template == null) {
      throw const ValidationFailure('这本官方词书不存在，内置词库可能没有正确安装。');
    }

    final db = await _database.database;
    final now = _clock.now();
    final millis = now.millisecondsSinceEpoch;

    final existing = await db.query(
      'word_book',
      columns: ['id', 'state'],
      where: 'source_book_id = ? AND deleted_at IS NULL',
      whereArgs: [sourceBookId],
      limit: 1,
    );

    if (existing.isNotEmpty) {
      final id = existing.first['id'] as String;
      if (existing.first['state'] == 'active') {
        throw ValidationFailure('《${template.title}》已经在计划中了。');
      }
      final learned =
          Sqflite.firstIntValue(
            await db.rawQuery(
              "SELECT COUNT(*) FROM word_item WHERE word_book_id = ? AND deleted_at IS NULL "
              "AND status IN ('learning','review','mastered')",
              [id],
            ),
          ) ??
          0;
      await db.update(
        'word_book',
        {'state': BookState.active.dbValue, 'updated_at': millis},
        where: 'id = ?',
        whereArgs: [id],
      );
      return OfficialBookAddResult(
        userBookId: id,
        title: template.title,
        wordCount: template.wordCount,
        resumed: true,
        learnedBefore: learned,
        overlaps: await _overlapsOf(db, id),
      );
    }

    final entries = await _dictionary.officialBookEntries(sourceBookId);
    if (entries.isEmpty) {
      throw const ValidationFailure('这本官方词书没有词条，内置词库可能没有正确安装。');
    }

    final bookId = _ids.next();
    await db.transaction((txn) async {
      await txn.insert('word_book', {
        'id': bookId,
        'name': template!.title,
        'description': _displaySource(template.source),
        'source_book_id': sourceBookId,
        'daily_new_limit': 20,
        'daily_review_limit': 60,
        'sort_order': template.sortOrder,
        'state': BookState.active.dbValue,
        'created_at': millis,
        'updated_at': millis,
        'deleted_at': null,
      });

      final batch = txn.batch();
      // 官方词书按内置词库给的词频顺序落 position，出词顺序与以前一致。
      var itemPosition = 0;
      for (final entry in entries) {
        final itemId = _ids.next();
        batch.insert('word_item', {
          'id': itemId,
          'word_book_id': bookId,
          'word': entry.word,
          'word_key': entry.wordKey,
          'position': itemPosition++,
          'unit_index': entry.unitIndex,
          'unit_title': entry.unitTitle,
          'section_index': entry.sectionIndex,
          'section_title': entry.sectionTitle,
          'phonetic': entry.phonetic,
          'extend': null,
          'note': null,
          'status': 'new',
          'ease_factor': 2.5,
          'interval_days': 0,
          'repetitions': 0,
          'lapses': 0,
          'next_review_at': null,
          'last_review_at': null,
          'ai_mastery_score': null,
          'ai_mastery_level': null,
          'ai_mastery_at': null,
          'user_marked_level': null,
          'import_session_id': null,
          'created_at': millis,
          'updated_at': millis,
          'deleted_at': null,
        });
        final texts = <String>{};
        var position = 0;
        for (final text in entry.definitions) {
          final normalized = normalizeDefinitionDisplay(text);
          final key = normalizeDefinitionKey(normalized);
          if (normalized.isEmpty || !texts.add(key)) continue;
          batch.insert('word_definition', {
            'id': _ids.next(),
            'word_item_id': itemId,
            'text': normalized,
            'source': 'local_dict',
            'position': position++,
            'text_key': key,
            'created_at': millis,
            'updated_at': millis,
            'deleted_at': null,
          });
        }
      }
      await batch.commit(noResult: true);
    });

    return OfficialBookAddResult(
      userBookId: bookId,
      title: template.title,
      wordCount: entries.length,
      resumed: false,
      learnedBefore: 0,
      overlaps: await _overlapsOf(db, bookId),
    );
  }

  @override
  Future<void> removeFromPlan(String userBookId) async {
    final db = await _database.database;
    final rows = await db.query(
      'word_book',
      columns: ['id', 'source_book_id', 'state'],
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [userBookId],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw const ValidationFailure('词书不存在或已删除。');
    }
    // 官方书与自制书同一套语义：只改计划状态，进度 / 错词 / 统计全部保留。
    if (rows.first['state'] == 'removed') return;
    await db.update(
      'word_book',
      {
        'state': BookState.removed.dbValue,
        'updated_at': _clock.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [userBookId],
    );
  }
}
