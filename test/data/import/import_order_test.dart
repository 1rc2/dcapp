import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/db/app_database.dart';
import 'package:wordbook/data/import/import_commit_service.dart';
import 'package:wordbook/data/import/import_pipeline.dart';
import 'package:wordbook/data/repositories/word_book_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_item_repository_sqlite.dart';
import 'package:wordbook/domain/import/import_models.dart';
import 'package:wordbook/domain/import/import_ports.dart';

import '../../helpers/test_database.dart';

class _EmptyDictionary implements LocalDictionaryPort {
  @override
  Future<Map<String, String>> lookup(List<String> wordKeys) async => const {};
}

/// 用真实库里的 word_key 做「书内重复」判断，验证去重不会插重。
class _RepoBookIndex implements BookWordIndexPort {
  _RepoBookIndex(this.database);

  final AppDatabase database;

  @override
  Future<Set<String>> existingWordKeys({
    required String wordBookId,
    required Iterable<String> wordKeys,
  }) async {
    final keys = wordKeys.toList(growable: false);
    if (keys.isEmpty) return const {};
    final db = await database.database;
    final placeholders = List.filled(keys.length, '?').join(',');
    final rows = await db.query(
      'word_item',
      columns: ['word_key'],
      where: 'word_book_id = ? AND deleted_at IS NULL AND word_key IN ($placeholders)',
      whereArgs: [wordBookId, ...keys],
    );
    return rows.map((row) => row['word_key'] as String).toSet();
  }
}

void main() {
  late TestDatabase fixture;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late SqliteWordBookRepository books;
  late SqliteWordItemRepository items;
  late ImportCommitService commitService;
  late ImportPipeline pipeline;

  setUp(() async {
    fixture = await TestDatabase.create();
    clock = FixedClock(DateTime(2026, 12, 18, 9));
    ids = SequentialIdGenerator('order');
    books = SqliteWordBookRepository(database: fixture.database, ids: ids, clock: clock);
    items = SqliteWordItemRepository(fixture.database, clock: clock, ids: ids);
    commitService = ImportCommitService(database: fixture.database, ids: ids, clock: clock);
    pipeline = ImportPipeline(
      dictionary: _EmptyDictionary(),
      bookIndex: _RepoBookIndex(fixture.database),
    );
  });

  tearDown(() async {
    await fixture.dispose();
  });

  Future<ImportPreview> previewOf(String text, String bookId) {
    return pipeline.prepare(
      ImportRequest(mode: ImportMode.paste, pastedText: text),
      wordBookId: bookId,
    );
  }

  test('乱序导入 5 个词：新词按导入先后出词，不按字母序', () async {
    final book = await books.create(name: '乱序导入');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        'zebra|n. 斑马\n'
        'apple|n. 苹果\n'
        'mango|n. 芒果\n'
        'banana|n. 香蕉\n'
        'cherry|n. 樱桃\n',
        book.id,
      ),
    );

    final queue = await items.newQueue(book.id, limit: 10);
    expect(queue.map((item) => item.word).toList(), [
      'zebra',
      'apple',
      'mango',
      'banana',
      'cherry',
    ]);
    expect(queue.map((item) => item.position).toList(), [0, 1, 2, 3, 4]);
  });

  test('追加导入接在已有最大值之后，不和旧词交错', () async {
    final book = await books.create(name: '追加导入');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('zebra|n. 斑马\napple|n. 苹果\n', book.id),
    );
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        'kiwi|n. 猕猴桃\navocado|n. 牛油果\nlemon|n. 柠檬\n',
        book.id,
      ),
    );

    final queue = await items.newQueue(book.id, limit: 10);
    expect(queue.map((item) => item.word).toList(), [
      'zebra',
      'apple',
      'kiwi',
      'avocado',
      'lemon',
    ]);
    expect(queue.map((item) => item.position).toList(), [0, 1, 2, 3, 4]);
  });

  test('重复导入去重只补新词，已有词顺序不变；补释义也不改顺序', () async {
    final book = await books.create(name: '去重保持顺序');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('zebra|n. 斑马\napple|n. 苹果\nmango|n. 芒果\n', book.id),
    );

    final second = await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        'apple|n. 苹果\nkiwi|n. 猕猴桃\nlemon|n. 柠檬\n',
        book.id,
      ),
    );
    expect(second.insertedItems, 2);

    final before = await items.newQueue(book.id, limit: 10);
    expect(before.map((item) => item.word).toList(), [
      'zebra',
      'apple',
      'mango',
      'kiwi',
      'lemon',
    ]);

    // 补一条用户释义（编辑）后，position 与出词顺序都不应变化。
    await items.addDefinition(wordItemId: before.first.id, text: 'n. 手动补充');
    final after = await items.newQueue(book.id, limit: 10);
    expect(after.map((item) => item.word).toList(), [
      'zebra',
      'apple',
      'mango',
      'kiwi',
      'lemon',
    ]);
    expect(after.map((item) => item.position).toList(), [0, 1, 2, 3, 4]);
  });

}
