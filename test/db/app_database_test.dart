import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wordbook/core/failure.dart';
import 'package:wordbook/data/db/app_database.dart';
import 'package:wordbook/data/db/migration_runner.dart';
import 'package:wordbook/data/db/migrations/migrations.g.dart';

void main() {
  sqfliteFfiInit();

  late Directory dir;
  String dbPath(String name) => p.join(dir.path, name);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wordbook_db_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('全新安装：直接执行当前基线，14 张表、无历史遗留列', () async {
    final path = dbPath('fresh.db');
    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await appDb.database;

    expect(await db.getVersion(), 12);
    expect(schemaVersion, 12);
    expect(baselineSchemaVersion, 4);

    final tables = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
    )).map((row) => row['name']).toSet();
    expect(tables, {
      'ai_provider_config',
      'ai_task',
      'ai_test_item',
      'ai_test_record',
      'app_setting',
      'app_settings',
      'chat_message',
      'import_session',
      'reading_test_record',
      'review_log',
      'session_word_result',
      'word_book',
      'word_definition',
      'word_item',
    });
    expect(tables, isNot(contains('ai_config')));

    final itemColumns = (await db.rawQuery(
      'PRAGMA table_info(word_item)',
    )).map((r) => r['name']).toSet();
    expect(
      itemColumns,
      containsAll([
        'ease_factor',
        'last_review_correct',
        'wrong_at',
        'word_key',
        // v12：导入分组列
        'unit_index',
        'unit_title',
        'section_index',
        'section_title',
      ]),
    );
    expect(itemColumns, isNot(contains('legacy_memory_level')));

    // v10：作答日志补三档/题型/提示/阶梯列（旧记录 rating 为空）。
    final logColumns = (await db.rawQuery(
      'PRAGMA table_info(review_log)',
    )).map((r) => r['name']).toSet();
    expect(
      logColumns,
      containsAll(['rating', 'q_value', 'used_hint', 'ladder_index']),
    );
    // v10：学习偏好单行表，默认行必须存在。
    final prefsRows = await db.query('app_settings');
    expect(prefsRows, hasLength(1));
    final prefsRow = prefsRows.single;
    expect(prefsRow['id'], 1);
    expect(prefsRow['pron_accent'], 'us');
    expect(prefsRow['auto_pron'], 'new');
    expect(prefsRow['audio_questions'], 1);
    expect(prefsRow['q_judge'], 1);
    expect(prefsRow['q_listen_spell'], 0);
    expect(prefsRow['spell_scope'], 'all');
    expect(prefsRow['option_count'], 4);
    expect(prefsRow['word_order'], 'book');
    expect(prefsRow['today_new_override'], isNull);

    expect(itemColumns, isNot(contains('definition')));

    final providerColumns = (await db.rawQuery(
      'PRAGMA table_info(ai_provider_config)',
    )).map((r) => r['name']).toSet();
    expect(providerColumns, contains('key_ref'));
    expect(providerColumns, isNot(contains('api_key')));

    final bookColumns = (await db.rawQuery(
      'PRAGMA table_info(word_book)',
    )).map((r) => r['name']).toSet();
    expect(
      bookColumns,
      containsAll(['source_book_id', 'state', 'daily_review_limit']),
    );

    // v11：AI 对话与阅读测试记录，都不含调度字段。
    final chatColumns = (await db.rawQuery(
      'PRAGMA table_info(chat_message)',
    )).map((r) => r['name']).toSet();
    expect(chatColumns, containsAll(['id', 'thread_id', 'role', 'content', 'state']));
    final readingColumns = (await db.rawQuery(
      'PRAGMA table_info(reading_test_record)',
    )).map((r) => r['name']).toSet();
    expect(
      readingColumns,
      containsAll([
        'word_ids',
        'passage',
        'questions_json',
        'answers_json',
        'score',
        'prompt_version',
        'duration_ms',
      ]),
    );
    expect(readingColumns, isNot(contains('is_wrong')));

    // 不再使用版本戳文件，版本以 PRAGMA user_version 为准
    expect(await File('$path.schema').exists(), isFalse);
    expect(await Directory(p.join(dir.path, 'backups')).exists(), isFalse);

    await appDb.verifyIntegrity();
    await appDb.close();
  });

  test('同一版本重复打开：数据保留、不产生备份', () async {
    final path = dbPath('reopen.db');
    final first = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await first.database;
    await db.insert('word_book', {
      'id': 'book_a',
      'name': '四级核心',
      'daily_new_limit': 20,
      'created_at': 1,
      'updated_at': 1,
    });
    await first.close();

    final second = AppDatabase(path: path, factory: databaseFactoryFfi);
    final reopened = await second.database;
    expect(await reopened.getVersion(), 12);
    expect(
      Sqflite.firstIntValue(
        await reopened.rawQuery(
          "SELECT COUNT(*) FROM word_book WHERE id = 'book_a'",
        ),
      ),
      1,
    );
    expect(await Directory(p.join(dir.path, 'backups')).exists(), isFalse);
    await second.close();
  });

  test('空文件按新装处理：建出当前基线', () async {
    final path = dbPath('empty.db');
    await File(path).writeAsBytes(const []);
    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await appDb.database;
    expect(await db.getVersion(), 12);
    expect(
      Sqflite.firstIntValue(
        await db.rawQuery(
          "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='word_item'",
        ),
      ),
      1,
    );
    await appDb.close();
  });

  test('备份与恢复：覆盖当前库，回到备份时刻', () async {
    final path = dbPath('restore.db');
    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await appDb.database;
    await db.insert('word_book', {
      'id': 'keep_me',
      'name': '要保留的词书',
      'daily_new_limit': 20,
      'created_at': 1,
      'updated_at': 1,
    });
    await appDb.close();

    final backup = await appDb.backupDatabase();
    expect(backup, isNotNull);
    expect(await backup!.exists(), isTrue);
    expect(await appDb.listBackups(), isNotEmpty);

    // 备份之后又写入的数据，恢复后应消失
    final changed = await databaseFactoryFfi.openDatabase(path);
    await changed.insert('word_book', {
      'id': 'lost',
      'name': '备份之后新增',
      'daily_new_limit': 20,
      'created_at': 2,
      'updated_at': 2,
    });
    await changed.close();

    await appDb.restoreBackup(backup);
    final restored = await appDb.database;
    expect(await restored.getVersion(), 12);
    expect(
      Sqflite.firstIntValue(
        await restored.rawQuery(
          "SELECT COUNT(*) FROM word_book WHERE id = 'keep_me'",
        ),
      ),
      1,
    );
    expect(
      Sqflite.firstIntValue(
        await restored.rawQuery(
          "SELECT COUNT(*) FROM word_book WHERE id = 'lost'",
        ),
      ),
      0,
    );
    await appDb.verifyIntegrity();
    await appDb.close();
  });

  test('备份只保留最近两组', () async {
    final path = dbPath('prune.db');
    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    await appDb.database;
    await appDb.close();

    for (var i = 0; i < 3; i++) {
      await appDb.backupDatabase();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect((await appDb.listBackups()).length, 2);
  });

  test('开发期旧库（v3）：提示卸载重装，不迁移、不备份、不改原库', () async {
    final path = dbPath('legacy.db');
    final raw = await databaseFactoryFfi.openDatabase(path);
    await raw.execute('PRAGMA user_version = 3');
    await raw.execute('CREATE TABLE marker (id INTEGER NOT NULL)');
    await raw.insert('marker', {'id': 7});
    await raw.close();

    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    await expectLater(
      appDb.database,
      throwsA(
        isA<DatabaseFailure>()
            .having((e) => e.message, 'message', contains('卸载重装'))
            .having((e) => e.message, 'message', contains('v3')),
      ),
    );

    final after = await databaseFactoryFfi.openDatabase(path);
    expect(await after.getVersion(), 3);
    expect(
      Sqflite.firstIntValue(
        await after.rawQuery('SELECT COUNT(*) FROM marker'),
      ),
      1,
    );
    expect(
      Sqflite.firstIntValue(
        await after.rawQuery(
          "SELECT COUNT(*) FROM sqlite_master WHERE name='word_item'",
        ),
      ),
      0,
    );
    await after.close();

    expect(await Directory(p.join(dir.path, 'backups')).exists(), isFalse);
  });

  test('未打版本戳的非空库（user_version=0）同样按旧库拒绝', () async {
    final path = dbPath('v0.db');
    final raw = await databaseFactoryFfi.openDatabase(path);
    await raw.execute('CREATE TABLE marker (id INTEGER NOT NULL)');
    await raw.close();

    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    await expectLater(
      appDb.database,
      throwsA(
        isA<DatabaseFailure>()
            .having((e) => e.message, 'message', contains('v0'))
            .having((e) => e.message, 'message', contains('卸载重装')),
      ),
    );
  });

  test('更高版本库：提示升级 App，不做降级处理', () async {
    final path = dbPath('newer.db');
    final raw = await databaseFactoryFfi.openDatabase(path);
    await raw.execute('PRAGMA user_version = ${schemaVersion + 1}');
    await raw.execute('CREATE TABLE marker (id INTEGER NOT NULL)');
    await raw.close();

    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    await expectLater(
      appDb.database,
      throwsA(
        isA<DatabaseFailure>()
            .having((e) => e.message, 'message', contains('升级 App'))
            .having((e) => e.message, 'message', contains('v${schemaVersion + 1}')),
      ),
    );
  });

  test('v4 库增量升级到 v12：补齐列与结算/偏好表，旧数据保留', () async {
    final path = dbPath('upgrade_v4.db');
    final raw = await databaseFactoryFfi.openDatabase(path);
    // 只造升级所需的最小 v4 结构（word_book 无 source_book_id / state）。
    await raw.execute('''CREATE TABLE word_book (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      description TEXT,
      daily_new_limit INTEGER NOT NULL DEFAULT 20,
      sort_order INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL DEFAULT 0,
      deleted_at INTEGER
    )''');
    await raw.execute(
      'CREATE TABLE word_item (id TEXT PRIMARY KEY, word_key TEXT NOT NULL, '
      'word_book_id TEXT, deleted_at INTEGER)',
    );
    await raw.execute('CREATE TABLE word_definition (word_item_id TEXT)');
    await raw.insert('word_item', {
      'id': 'old_w1',
      'word_key': 'zebra',
      'word_book_id': 'old_book',
    });
    await raw.insert('word_item', {
      'id': 'old_w2',
      'word_key': 'apple',
      'word_book_id': 'old_book',
    });
    await raw.insert('word_book', {
      'id': 'old_book',
      'name': '升级前词书',
      'daily_new_limit': 20,
      'created_at': 1,
      'updated_at': 1,
    });
    await raw.execute('PRAGMA user_version = 4');
    await raw.close();

    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await appDb.database;
    expect(await db.getVersion(), 12);
    final row = (await db.query(
      'word_book',
      where: 'id = ?',
      whereArgs: ['old_book'],
    )).first;
    expect(row['name'], '升级前词书');
    expect(row['source_book_id'], isNull);
    expect(row['state'], 'active');
    expect(row['daily_review_limit'], 60);
    final itemColumns = (await db.rawQuery(
      'PRAGMA table_info(word_item)',
    )).map((r) => r['name']).toSet();
    expect(itemColumns, containsAll(['correct_streak', 'last_correct_day']));
    // v12：旧库补分组列，所有旧词条落到默认单元 0（单单元）。
    expect(
      itemColumns,
      containsAll(['unit_index', 'unit_title', 'section_index', 'section_title']),
    );
    final oldItems = await db.query('word_item', orderBy: 'id');
    expect(oldItems, hasLength(2));
    for (final old in oldItems) {
      expect(old['unit_index'], 0);
      expect(old['unit_title'], isNull);
      expect(old['section_index'], 0);
      expect(old['section_title'], isNull);
    }

    // v9：每词每局只结算一次的唯一键表。
    final resultColumns = (await db.rawQuery(
      'PRAGMA table_info(session_word_result)',
    )).map((r) => r['name']).toSet();
    expect(
      resultColumns,
      containsAll(['session_id', 'word_item_id', 'settled_at', 'correct', 'quality']),
    );
    await db.insert('session_word_result', {
      'session_id': 's1',
      'word_item_id': 'old_w1',
      'settled_at': 1,
      'correct': 1,
      'quality': 4,
    });
    // 同一局同一个词重复结算会被主键挡住（幂等）。
    await db.rawInsert(
      'INSERT OR IGNORE INTO session_word_result '
      '(session_id, word_item_id, settled_at, correct, quality) VALUES (?, ?, ?, ?, ?)',
      ['s1', 'old_w1', 2, 0, 2],
    );
    expect(
      Sqflite.firstIntValue(
        await db.rawQuery(
          "SELECT COUNT(*) FROM session_word_result WHERE session_id = 's1'",
        ),
      ),
      1,
    );

    // v10：升级后学习偏好有默认行，旧作答日志的新列为空值。
    final prefsRows = await db.query('app_settings');
    expect(prefsRows, hasLength(1));
    expect(prefsRows.single['option_count'], 4);
    expect(prefsRows.single['spell_scope'], 'all');
    expect(prefsRows.single['today_new_override'], isNull);
    // 升级后按旧格式插入（不带 rating/q_value 等新列），模拟历史记录。
    await db.insert('review_log', {
      'id': 'old_log',
      'word_item_id': 'old_w1',
      'word_book_id': 'old_book',
      'question_type': 'word_to_definition',
      'quality': 3,
      'is_correct': 1,
      'is_new': 0,
      'reviewed_day': '2026-12-01',
      'created_at': 1,
    });
    final oldLogs = await db.query(
      'review_log',
      where: 'id = ?',
      whereArgs: ['old_log'],
    );
    expect(oldLogs, hasLength(1));
    final oldLog = oldLogs.single;
    expect(oldLog['rating'], isNull, reason: '旧记录的 rating 必须保持为空');
    expect(oldLog['q_value'], isNull);
    expect(oldLog['used_hint'], 0);
    expect(oldLog['ladder_index'], isNull);    await appDb.close();
  });

  test('完整性检查可主动调用', () async {
    final appDb = AppDatabase(
      path: dbPath('check.db'),
      factory: databaseFactoryFfi,
    );
    await appDb.database;
    await expectLater(appDb.verifyIntegrity(), completes);
    await appDb.close();
  });

  test('恢复：更高版本的备份直接拒绝，当前库不受影响', () async {
    final path = dbPath('restore_newer.db');
    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await appDb.database;
    await db.insert('word_book', {
      'id': 'current',
      'name': '当前数据',
      'daily_new_limit': 20,
      'created_at': 1,
      'updated_at': 1,
    });
    await appDb.close();

    final newerPath = dbPath('newer_backup.db');
    final newer = await databaseFactoryFfi.openDatabase(newerPath);
    await newer.execute('PRAGMA user_version = ${schemaVersion + 1}');
    await newer.execute('CREATE TABLE marker (id INTEGER NOT NULL)');
    await newer.close();

    await expectLater(
      appDb.restoreBackup(File(newerPath)),
      throwsA(isA<DatabaseFailure>()),
    );

    final reopened = await appDb.database;
    expect(
      Sqflite.firstIntValue(
        await reopened.rawQuery("SELECT COUNT(*) FROM word_book WHERE id = 'current'"),
      ),
      1,
    );
    await appDb.close();
  });

  test('恢复：自检失败会把恢复前的库还回去', () async {
    final path = dbPath('restore_rollback.db');
    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await appDb.database;
    await db.insert('word_book', {
      'id': 'keep_me',
      'name': '恢复前数据',
      'daily_new_limit': 20,
      'created_at': 1,
      'updated_at': 1,
    });
    await appDb.close();

    // 版本戳合法但结构残缺（缺 word_definition 表），自检必然失败。
    final brokenPath = dbPath('broken_backup.db');
    final broken = await databaseFactoryFfi.openDatabase(brokenPath);
    await broken.execute('PRAGMA user_version = $schemaVersion');
    await broken.execute('CREATE TABLE marker (id INTEGER NOT NULL)');
    await broken.close();

    await expectLater(appDb.restoreBackup(File(brokenPath)), throwsA(anything));

    final reopened = await appDb.database;
    expect(await reopened.getVersion(), schemaVersion);
    expect(
      Sqflite.firstIntValue(
        await reopened.rawQuery("SELECT COUNT(*) FROM word_book WHERE id = 'keep_me'"),
      ),
      1,
    );
    await appDb.close();
  });
}
