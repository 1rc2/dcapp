import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 测试用小型内置词库（结构与 assets/dict/dict_v3.db 一致）。
///
/// 两本官方词书：
///   * 四级核心：abandon / ability / apple / banana
///   * 六级核心：abandon / ability / band / apply
/// 词频按列表顺序递增，便于断言「词频升序」与「跨书重叠」。
const List<Map<String, Object?>> testBookAlpha = [
  {'word': 'abandon', 'defs': ['v. 放弃，抛弃', 'n. 放任'], 'freq': 1},
  {'word': 'ability', 'defs': ['n. 能力'], 'freq': 2},
  {'word': 'apple', 'defs': ['n. 苹果'], 'freq': 3},
  {'word': 'banana', 'defs': ['n. 香蕉'], 'freq': 4},
];

const List<Map<String, Object?>> testBookBeta = [
  {'word': 'abandon', 'defs': ['v. 放弃，抛弃', 'n. 放任'], 'freq': 1},
  {'word': 'ability', 'defs': ['n. 能力'], 'freq': 2},
  {'word': 'band', 'defs': ['n. 乐队'], 'freq': 5},
  {'word': 'apply', 'defs': ['v. 申请'], 'freq': 6},
];

/// 额外词条：不进入官方词书，只用于词库搜索归一化。
const List<Map<String, Object?>> testExtraEntries = [
  {'word': 'ice cream', 'defs': ['n. 冰淇淋'], 'freq': 10},
];

const String _schema = '''
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE entry (
  word_key TEXT PRIMARY KEY,
  word TEXT NOT NULL,
  word_norm TEXT NOT NULL,
  phonetic TEXT,
  defs_json TEXT NOT NULL,
  freq_rank INTEGER,
  license TEXT
);
CREATE INDEX ix_entry_norm ON entry(word_norm);
CREATE INDEX ix_entry_freq ON entry(freq_rank);
CREATE TABLE official_book (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  tag_rule TEXT NOT NULL,
  sort_order INTEGER NOT NULL,
  word_count INTEGER NOT NULL,
  dict_version TEXT NOT NULL,
  license TEXT NOT NULL,
  source TEXT NOT NULL,
  notice TEXT
);
CREATE TABLE official_book_entry (
  book_id TEXT NOT NULL REFERENCES official_book(id),
  word_key TEXT NOT NULL,
  seq INTEGER NOT NULL,
  word TEXT,
  unit_index INTEGER NOT NULL DEFAULT 0,
  unit_title TEXT,
  section_index INTEGER NOT NULL DEFAULT 0,
  section_title TEXT,
  defs_json TEXT,
  PRIMARY KEY (book_id, word_key)
);
CREATE INDEX ix_obe_book_seq ON official_book_entry(book_id, seq);
''';

class TestDictionary {
  const TestDictionary(this.bytes);

  final Uint8List bytes;

  static Future<TestDictionary> build(Directory directory) async {
    sqfliteFfiInit();
    final path = p.join(directory.path, 'test_dict_source.db');
    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          for (final statement in _schema.split(';')) {
            final sql = statement.trim();
            if (sql.isNotEmpty) await db.execute(sql);
          }
        },
      ),
    );

    for (final entry in [...testExtraEntries, ...testBookAlpha, ...testBookBeta]) {
      final word = entry['word'] as String;
      final key = word.toLowerCase();
      await db.insert('entry', {
        'word_key': key,
        'word': word,
        'word_norm': key.replaceAll(' ', '').replaceAll('-', ''),
        'phonetic': null,
        'defs_json': '["${(entry['defs'] as List<String>).join('","')}"]',
        'freq_rank': entry['freq'],
        'license': 'MIT',
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }

    const books = [
      ('official_cet4', '四级核心', 'cet4', 1, testBookAlpha),
      ('official_cet6', '六级核心', 'cet6', 2, testBookBeta),
    ];
    for (final book in books) {
      await db.insert('official_book', {
        'id': book.$1,
        'title': book.$2,
        'tag_rule': book.$3,
        'sort_order': book.$4,
        'word_count': book.$5.length,
        'dict_version': '3',
        'license': 'MIT',
        'source': 'ECDICT',
        'notice': 'MIT',
      });
      for (var index = 0; index < book.$5.length; index++) {
        await db.insert('official_book_entry', {
          'book_id': book.$1,
          'word_key': (book.$5[index]['word'] as String).toLowerCase(),
          'seq': index,
        });
      }
    }

    await db.insert('meta', {'key': 'dict_version', 'value': '3'});
    await db.insert('meta', {'key': 'license', 'value': 'MIT'});
    await db.insert('meta', {'key': 'source', 'value': 'ECDICT'});
    await db.insert('meta', {'key': 'word_count', 'value': '7'});
    await db.close();

    return TestDictionary(Uint8List.fromList(await File(path).readAsBytes()));
  }
}
