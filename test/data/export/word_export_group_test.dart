import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/export/file_word_export_service.dart';
import 'package:wordbook/data/import/import_commit_service.dart';
import 'package:wordbook/data/import/import_pipeline.dart';
import 'package:wordbook/data/import/text_table_parser.dart';
import 'package:wordbook/data/repositories/word_book_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_item_repository_sqlite.dart';
import 'package:wordbook/domain/import/import_models.dart';
import 'package:wordbook/domain/import/import_ports.dart';

import '../../helpers/test_database.dart';

class _EmptyDictionary implements LocalDictionaryPort {
  @override
  Future<Map<String, String>> lookup(List<String> wordKeys) async => const {};
}

void main() {
  late TestDatabase fixture;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late SqliteWordBookRepository books;
  late SqliteWordItemRepository items;
  late ImportCommitService commitService;
  late ImportPipeline pipeline;
  late FileWordExportService export;

  setUp(() async {
    fixture = await TestDatabase.create();
    clock = FixedClock(DateTime(2026, 12, 18, 9));
    ids = SequentialIdGenerator('export');
    books = SqliteWordBookRepository(database: fixture.database, ids: ids, clock: clock);
    items = SqliteWordItemRepository(fixture.database, clock: clock, ids: ids);
    commitService = ImportCommitService(database: fixture.database, ids: ids, clock: clock);
    pipeline = ImportPipeline(
      dictionary: _EmptyDictionary(),
      bookIndex: _NoBookIndex(),
    );
    export = FileWordExportService(database: fixture.database, clock: clock);
  });

  tearDown(() async {
    await fixture.dispose();
  });

  Future<ImportPreview> previewOf(String text, String bookId) =>
      pipeline.prepare(
        ImportRequest(mode: ImportMode.paste, pastedText: text),
        wordBookId: bookId,
      );

  test('TXT 导出再导入：单元 / 小节分组一致', () async {
    final book = await books.create(name: '分组导出');
    const text = '# 第一单元\n'
        'abandon|v. 放弃\n'
        'ability|n. 能力\n'
        '## 第一组\n'
        'absorb|v. 吸收\n'
        '# 第二单元\n'
        'zebra|n. 斑马\n'
        'apple|n. 苹果\n';
    final preview = await previewOf(text, book.id);
    await commitService.commit(wordBookId: book.id, preview: preview);

    final exported = await export.plainText(bookId: book.id);
    // 导出必须带 `#` / `##` 标题与分隔线
    expect(exported, contains('# 第一单元'));
    expect(exported, contains('## 第一组'));
    expect(exported, contains('========'));

    final reimported = const TextTableParser().parse(exported);
    expect(reimported.rows, hasLength(5));
    expect(
      reimported.rows.map((row) => row.unitTitle).toList(),
      preview.rows.map((row) => row.unitTitle).toList(),
    );
    expect(
      reimported.rows.map((row) => row.unitIndex).toList(),
      preview.rows.map((row) => row.unitIndex).toList(),
    );
    expect(
      reimported.rows.map((row) => row.sectionTitle).toList(),
      preview.rows.map((row) => row.sectionTitle).toList(),
    );
    expect(
      reimported.rows.map((row) => row.sectionIndex).toList(),
      preview.rows.map((row) => row.sectionIndex).toList(),
    );
  });

  test('导出后学习顺序不变：仍按文件先后，不按单元或字母重排', () async {
    final book = await books.create(name: '顺序');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        '# 第一单元\n'
        'zebra|n. 斑马\n'
        'apple|n. 苹果\n'
        '# 第二单元\n'
        'mango|n. 芒果\n'
        'banana|n. 香蕉\n',
        book.id,
      ),
    );

    final queue = await items.newQueue(book.id, limit: 10);
    expect(queue.map((item) => item.word).toList(), [
      'zebra',
      'apple',
      'mango',
      'banana',
    ]);
    expect(queue.map((item) => item.position).toList(), [0, 1, 2, 3]);
    expect(queue.map((item) => item.unitTitle).toList(), [
      '第一单元',
      '第一单元',
      '第二单元',
      '第二单元',
    ]);

    final exported = await export.plainText(bookId: book.id);
    final reimported = const TextTableParser().parse(exported);
    expect(
      reimported.rows.map((row) => row.cells.first).toList(),
      ['zebra', 'apple', 'mango', 'banana'],
    );
  });

  test('默认单元（无标记）导出不带分组行，旧格式可以原样导回', () async {
    final book = await books.create(name: '无分组');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('zebra|n. 斑马\napple|n. 苹果\n', book.id),
    );

    final exported = await export.plainText(bookId: book.id);
    expect(exported.contains('#'), isFalse);
    expect(exported.contains('='), isFalse);
    expect(exported.trim().split('\n'), ['zebra|n. 斑马', 'apple|n. 苹果']);

    final units = await items.listUnits(book.id);
    expect(units, hasLength(1));
    expect(units.single.unitIndex, 0);
    expect(units.single.title, isNull);
    expect(units.single.wordCount, 2);
  });

  test('追加导入带分组：单元编号接在已有之后，不并进旧单元', () async {
    final book = await books.create(name: '追加分组');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        '# 第一单元\nabandon|v. 放弃\nability|n. 能力\n',
        book.id,
      ),
    );
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        '# 第二单元\naccent|n. 口音\naccess|n. 通道\n',
        book.id,
      ),
    );

    final units = await items.listUnits(book.id);
    expect(units.map((unit) => unit.title).toList(), ['第一单元', '第二单元']);
    expect(units.map((unit) => unit.wordCount).toList(), [2, 2]);

    final queue = await items.newQueue(book.id, limit: 10);
    expect(queue.map((item) => item.word).toList(), [
      'abandon',
      'ability',
      'accent',
      'access',
    ]);
  });

  test('整库备份：#! 书名 只做书籍分隔，不会变成单元标题', () async {
    final bookA = await books.create(name: '词书甲');
    await commitService.commit(
      wordBookId: bookA.id,
      preview: await previewOf(
        '# 第一单元\nabandon|v. 放弃\nability|n. 能力\n',
        bookA.id,
      ),
    );
    final bookB = await books.create(name: '词书乙');
    await commitService.commit(
      wordBookId: bookB.id,
      preview: await previewOf('zebra|n. 斑马\n', bookB.id),
    );

    final exported = await export.plainText();
    expect(exported, contains('#! 词书甲'));
    expect(exported, contains('#! 词书乙'));

    final parsed = const TextTableParser().parse(exported);
    expect(parsed.rows, hasLength(3));
    expect(
      parsed.rows.any(
        (row) => row.unitTitle == '词书甲' || row.unitTitle == '词书乙',
      ),
      isFalse,
    );
    expect(parsed.rows.map((row) => row.unitTitle).toSet(), {'第一单元', null});
  });

  test('仓储分组目录：单元词数与小节词数', () async {
    final book = await books.create(name: '目录');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        '# 第一单元\n'
        'abandon|v. 放弃\n'
        'ability|n. 能力\n'
        '## 第一组\n'
        'absorb|v. 吸收\n'
        '# 第二单元\n'
        'accent|n. 口音\n',
        book.id,
      ),
    );

    final units = await items.listUnits(book.id);
    expect(units.map((unit) => unit.title).toList(), ['第一单元', '第二单元']);
    expect(units[0].wordCount, 3);
    expect(units[0].sections, hasLength(2));
    expect(units[0].sections[0].wordCount, 2);
    expect(units[0].sections[1].title, '第一组');
    expect(units[1].wordCount, 1);

    final unitOne = await items.pageByUnit(book.id, unitIndex: units[0].unitIndex);
    expect(unitOne.map((item) => item.word).toList(), [
      'abandon',
      'ability',
      'absorb',
    ]);
  });
}

class _NoBookIndex implements BookWordIndexPort {
  @override
  Future<Set<String>> existingWordKeys({
    required String wordBookId,
    required Iterable<String> wordKeys,
  }) async =>
      const {};
}
