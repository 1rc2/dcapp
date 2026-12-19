import 'package:sqflite/sqflite.dart';

import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../core/text/word_normalizer.dart';
import '../../domain/search/search.dart';
import '../db/app_database.dart';
import '../dict/local_dictionary_repository.dart';

/// 搜索实现：内置词库（官方词条）+ 主库（我的词书）两路召回，领域层合并排序。
///
/// 性能口径（05 文档 §5.6）：
///   * 英文前缀走 word_key / word_norm 索引；
///   * 中文释义包含是 2 万行内的 LIKE 全扫，实测 < 100ms；
///   * 每次查询限制候选数量，结果最多 200 条。
class SqliteSearchRepository implements SearchRepository {
  SqliteSearchRepository({
    required AppDatabase database,
    required LocalDictionaryRepository dictionary,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
  })  : _database = database,
        _dictionary = dictionary,
        _ids = ids,
        _clock = clock;

  final AppDatabase _database;
  final LocalDictionaryRepository _dictionary;
  final IdGenerator _ids;
  final Clock _clock;

  static const int _candidateLimit = 500;

  @override
  Future<List<SearchHit>> search(
    SearchQuery query, {
    String? bookId,
    String? sourceBookId,
    bool userBooksOnly = false,
    int limit = 200,
  }) async {
    if (query.isEmpty) return const [];
    final db = await _database.database;

    String? effectiveSourceId = sourceBookId;
    String? effectiveBookId = bookId;
    if (bookId != null) {
      final rows = await db.query(
        'word_book',
        columns: ['source_book_id'],
        where: 'id = ? AND deleted_at IS NULL',
        whereArgs: [bookId],
        limit: 1,
      );
      if (rows.isEmpty) return const [];
      effectiveSourceId = rows.first['source_book_id'] as String?;
    } else if (sourceBookId != null) {
      final owned = await db.query(
        'word_book',
        columns: ['id'],
        where: 'source_book_id = ? AND deleted_at IS NULL AND state = ?',
        whereArgs: [sourceBookId, 'active'],
        limit: 1,
      );
      if (owned.isNotEmpty) effectiveBookId = owned.first['id'] as String;
    }

    final hits = <String, SearchHit>{};

    // 词书详情内搜索个人词书时不能把整本内置词库带进来。
    final includeDictionary = !userBooksOnly && (bookId == null || effectiveSourceId != null);
    if (includeDictionary) {
      final dictionaryEntries = await _dictionary.searchEntries(
        wordKey: query.key,
        compact: query.compact,
        limit: _candidateLimit,
        bookId: effectiveSourceId,
        searchDefinitions: query.hasChinese,
      );
      for (final entry in dictionaryEntries) {
        final key = entry.wordKey;
        final hit = SearchHit(
          wordKey: key,
          word: entry.word,
          phonetic: entry.phonetic,
          definitions: entry.definitions,
          matchKind: _kindOf(key, entry.wordNorm, entry.definitions, query),
          fromDictionary: true,
          freqRank: entry.freqRank,
        );
        hits[key] = hits.containsKey(key) ? hits[key]!.merge(hit) : hit;
      }
    }

    final mainRows = (effectiveSourceId != null && effectiveBookId == null && !userBooksOnly)
        ? const <Map<String, Object?>>[]
        : await _searchMain(
            db,
            query,
            bookId: userBooksOnly ? null : effectiveBookId,
            excludeOfficial: userBooksOnly,
          );
    final mainHits = _aggregateMainRows(mainRows, query);
    for (final hit in mainHits) {
      hits[hit.wordKey] = hits.containsKey(hit.wordKey) ? hits[hit.wordKey]!.merge(hit) : hit;
    }

    if (hits.isEmpty) return const [];

    final keys = hits.keys.toList(growable: false);
    final memberships = await _dictionary.officialBooksForKeys(keys);
    final planStatus = await _planStatus(db, keys);

    final enriched = hits.values.map((hit) {
      final books = memberships[hit.wordKey] ?? const <OfficialBookRef>[];
      final status = planStatus[hit.wordKey];
      return SearchHit(
        wordKey: hit.wordKey,
        word: hit.word,
        phonetic: hit.phonetic,
        definitions: hit.definitions,
        matchKind: hit.matchKind,
        fromDictionary: hit.fromDictionary,
        freqRank: hit.freqRank,
        officialBooks: books
            .map((book) => SearchBookRef(id: book.id, title: book.title))
            .toList(growable: false),
        planBookNames: status?.plan ?? hit.planBookNames,
        learnedBookNames: status?.learned ?? hit.learnedBookNames,
        cutBookNames: status?.cut ?? hit.cutBookNames,
      );
    }).toList(growable: true)
      ..sort(SearchHit.compare);

    return enriched.length <= limit
        ? enriched
        : enriched.sublist(0, limit);
  }

  /// 主库召回：我的词书；[bookId] 为个人词书时只查该本。
  Future<List<Map<String, Object?>>> _searchMain(
    Database db,
    SearchQuery query, {
    String? bookId,
    bool excludeOfficial = false,
  }) async {
    final keyPrefix = '${_escapeLike(query.key)}%';
    final compactPrefix = '${_escapeLike(query.compact)}%';
    final keyContains = '%${_escapeLike(query.key)}%';
    final compactContains = '%${_escapeLike(query.compact)}%';
    final definitionContains = '%${_escapeLike(query.key)}%';
    final bookFilter = bookId == null ? '' : 'AND b.id = ?';
    final officialFilter = excludeOfficial ? 'AND b.source_book_id IS NULL' : '';
    final definitionClause = query.hasChinese
        ? '''OR EXISTS (
               SELECT 1 FROM word_definition d2
               WHERE d2.word_item_id = i.id AND d2.deleted_at IS NULL
                 AND lower(d2.text) LIKE ? ESCAPE '\\'
             )'''
        : '';
    final args = <Object?>[
      ?bookId,
      query.key,
      query.compact,
      keyPrefix,
      compactPrefix,
      keyContains,
      compactContains,
      if (query.hasChinese) definitionContains,
    ];
    return db.rawQuery(
      '''SELECT i.word_key, i.word, i.phonetic, i.status, i.cut_at, b.name AS book_name, d.text AS def_text
         FROM word_item i
         JOIN word_book b ON b.id = i.word_book_id
         LEFT JOIN word_definition d ON d.word_item_id = i.id AND d.deleted_at IS NULL
         WHERE b.deleted_at IS NULL AND b.state = 'active' AND i.deleted_at IS NULL
           $bookFilter
           $officialFilter
           AND (
             i.word_key = ?
             OR replace(replace(i.word_key, ' ', ''), '-', '') = ?
             OR i.word_key LIKE ? ESCAPE '\\'
             OR replace(replace(i.word_key, ' ', ''), '-', '') LIKE ? ESCAPE '\\'
             OR i.word_key LIKE ? ESCAPE '\\'
             OR replace(replace(i.word_key, ' ', ''), '-', '') LIKE ? ESCAPE '\\'
             $definitionClause
           )
         ORDER BY i.word_key ASC, i.id ASC
         LIMIT 1500''',
      args,
    );
  }

  List<SearchHit> _aggregateMainRows(List<Map<String, Object?>> rows, SearchQuery query) {
    final byKey = <String, ({String word, String? phonetic, Set<String> defs, Set<String> books, Set<String> learned, Set<String> cut})>{};
    for (final row in rows) {
      final key = row['word_key'] as String;
      final entry = byKey.putIfAbsent(
        key,
        () => (
          word: row['word'] as String,
          phonetic: row['phonetic'] as String?,
          defs: <String>{},
          books: <String>{},
          learned: <String>{},
          cut: <String>{},
        ),
      );
      final bookName = row['book_name'] as String;
      entry.books.add(bookName);
      if (row['status'] != 'new') entry.learned.add(bookName);
      if (row['cut_at'] != null) entry.cut.add(bookName);
      final text = row['def_text'] as String?;
      if (text != null && text.trim().isNotEmpty) entry.defs.add(text.trim());
    }

    return byKey.entries.map((item) {
      final value = item.value;
      final defs = value.defs.toList(growable: false);
      return SearchHit(
        wordKey: item.key,
        word: value.word,
        phonetic: value.phonetic,
        definitions: defs,
        matchKind: _kindOf(item.key, null, defs, query),
        planBookNames: value.books.toList(growable: false)..sort(),
        learnedBookNames: value.learned.toList(growable: false)..sort(),
        cutBookNames: value.cut.toList(growable: false)..sort(),
      );
    }).toList(growable: false);
  }

  Future<Map<String, ({List<String> plan, List<String> learned, List<String> cut})>> _planStatus(
    Database db,
    List<String> wordKeys,
  ) async {
    final result = <String, ({List<String> plan, List<String> learned, List<String> cut})>{};
    const chunkSize = 400;
    for (var start = 0; start < wordKeys.length; start += chunkSize) {
      final end = (start + chunkSize < wordKeys.length) ? start + chunkSize : wordKeys.length;
      final chunk = wordKeys.sublist(start, end);
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await db.rawQuery(
        '''SELECT i.word_key, b.name AS book_name, i.status, i.cut_at
           FROM word_item i
           JOIN word_book b ON b.id = i.word_book_id
           WHERE b.deleted_at IS NULL AND b.state = 'active' AND i.deleted_at IS NULL
             AND i.word_key IN ($placeholders)''',
        chunk,
      );
      for (final row in rows) {
        final key = row['word_key'] as String;
        final entry = result.putIfAbsent(
          key,
          () => (plan: <String>[], learned: <String>[], cut: <String>[]),
        );
        final name = row['book_name'] as String;
        if (!entry.plan.contains(name)) entry.plan.add(name);
        if (row['status'] != 'new' && !entry.learned.contains(name)) entry.learned.add(name);
        if (row['cut_at'] != null && !entry.cut.contains(name)) entry.cut.add(name);
      }
    }
    for (final entry in result.values) {
      entry.plan.sort();
      entry.learned.sort();
      entry.cut.sort();
    }
    return result;
  }

  @override
  Future<String?> suggest(String rawQuery) async {
    final query = SearchQuery.parse(rawQuery);
    if (query.isEmpty || query.key.length < 2) return null;
    final prefix = query.key.substring(0, query.key.length >= 3 ? 2 : 1);
    final candidates = await _dictionary.suggestCandidates(prefix);
    String? best;
    var bestDistance = 3;
    for (final candidate in candidates) {
      if ((candidate.wordKey.length - query.key.length).abs() > 2) continue;
      final distance = _editDistance(candidate.wordKey, query.key, bestDistance);
      if (distance < bestDistance) {
        bestDistance = distance;
        best = candidate.word;
      }
    }
    return bestDistance <= 2 ? best : null;
  }

  @override
  Future<String> createBookWithWord(SearchHit hit, {String? name}) async {
    final db = await _database.database;
    final now = _clock.now();
    final millis = now.millisecondsSinceEpoch;
    var title = name?.trim();
    if (title == null || title.isEmpty) {
      final count = Sqflite.firstIntValue(await db.rawQuery(
            'SELECT COUNT(*) FROM word_book WHERE deleted_at IS NULL AND source_book_id IS NULL',
          )) ??
          0;
      title = '我的词书 ${count + 1}';
    }
    final titleText = title;

    final bookId = _ids.next();
    final itemId = _ids.next();
    await db.transaction((txn) async {
      await txn.insert('word_book', {
        'id': bookId,
        'name': titleText,
        'description': null,
        'source_book_id': null,
        'daily_new_limit': 20,
        'daily_review_limit': 60,
        'sort_order': 0,
        'state': 'active',
        'created_at': millis,
        'updated_at': millis,
        'deleted_at': null,
      });
      await txn.insert('word_item', {
        'id': itemId,
        'word_book_id': bookId,
        'word': hit.word,
        'word_key': hit.wordKey,
        'position': 0,
        'phonetic': hit.phonetic,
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
      final seen = <String>{};
      var position = 0;
      for (final text in hit.definitions) {
        final normalized = normalizeDefinitionDisplay(text);
        final textKey = normalizeDefinitionKey(normalized);
        if (normalized.isEmpty || !seen.add(textKey)) continue;
        await txn.insert('word_definition', {
          'id': _ids.next(),
          'word_item_id': itemId,
          'text': normalized,
          'source': hit.fromDictionary ? 'local_dict' : 'user_import',
          'position': position++,
          'text_key': textKey,
          'created_at': millis,
          'updated_at': millis,
          'deleted_at': null,
        });
      }
    });
    return bookId;
  }

  static SearchMatchKind _kindOf(
    String wordKey,
    String? wordNorm,
    List<String> definitions,
    SearchQuery query,
  ) {
    final norm = wordNorm ?? wordKey.replaceAll(' ', '').replaceAll('-', '');
    if (wordKey == query.key || norm == query.compact) return SearchMatchKind.exact;
    if (wordKey.startsWith(query.key) || norm.startsWith(query.compact)) {
      return SearchMatchKind.prefix;
    }
    if (wordKey.contains(query.key) || norm.contains(query.compact)) {
      return SearchMatchKind.contains;
    }
    for (final text in definitions) {
      if (text.toLowerCase().contains(query.key)) return SearchMatchKind.definition;
    }
    return SearchMatchKind.definition;
  }

  static String _escapeLike(String input) =>
      input.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  /// 带上界的编辑距离：超过 [limit] 直接返回 limit+1，避免全表计算。
  static int _editDistance(String a, String b, int limit) {
    if ((a.length - b.length).abs() > limit) return limit + 1;
    var previous = List<int>.generate(b.length + 1, (index) => index);
    for (var i = 0; i < a.length; i++) {
      final current = List<int>.filled(b.length + 1, 0);
      current[0] = i + 1;
      var rowMin = current[0];
      for (var j = 0; j < b.length; j++) {
        final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
        final deletion = previous[j + 1] + 1;
        final insertion = current[j] + 1;
        final substitution = previous[j] + cost;
        current[j + 1] = _min3(deletion, insertion, substitution);
        if (current[j + 1] < rowMin) rowMin = current[j + 1];
      }
      if (rowMin > limit) return limit + 1;
      previous = current;
    }
    return previous[b.length];
  }

  static int _min3(int a, int b, int c) {
    final ab = a < b ? a : b;
    return ab < c ? ab : c;
  }
}

/// 便于测试与 UI 复用：未加入计划、且不属于任何官方词书的行没有可加入目标。
extension SearchHitActions on SearchHit {
  bool get canAddToPlan => officialBooks.isNotEmpty;
  bool get isUserOnly => officialBooks.isEmpty && !fromDictionary;

  String get planMessage =>
      planBookNames.isEmpty ? '未加入计划' : '已在计划：${planBookNames.join('、')}';
}
