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

  test('全新安装：直接执行当前基线，21 张表、无历史遗留列', () async {
    final path = dbPath('fresh.db');
    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await appDb.database;

    expect(await db.getVersion(), 17);
    expect(schemaVersion, 17);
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
      'example_sentence',
      'import_session',
      'quiz_progress',
      'reading_test_record',
      'review_log',
      'session_word_result',
      'test_answer',
      'test_session',
      'vocab_test',
      'study_run',
      'ai_analysis',
      'ai_memory',
      'word_book',
      'word_definition',
      'word_item',
      'word_phrase',
      'word_root',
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
        // v13：斩词
        'cut_at',
      ]),
    );
    expect(itemColumns, isNot(contains('legacy_memory_level')));

    // v10：作答日志补三档/题型/提示/阶梯列（旧记录 rating 为空）。
    final logColumns = (await db.rawQuery(
      'PRAGMA table_info(review_log)',
    )).map((r) => r['name']).toSet();
    expect(
      logColumns,
      containsAll(['rating', 'q_value', 'used_hint', 'ladder_index', 'source']),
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
    // v14：内容展示开关默认全开。
    expect(prefsRow['show_examples'], 1);
    expect(prefsRow['show_phrases'], 1);
    expect(prefsRow['show_roots'], 1);
    // v16：例句填空默认开，两类 AI 判分题默认关。
    expect(prefsRow['q_cloze'], 1);
    expect(prefsRow['q_sentence'], 0);
    expect(prefsRow['q_translate'], 0);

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
      containsAll(['source_book_id', 'state', 'daily_review_limit', 'edition']),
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
    expect(await reopened.getVersion(), 17);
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
    expect(await db.getVersion(), 17);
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
    expect(await restored.getVersion(), 17);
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

  test('v4 库增量升级到 v17：补齐列与结算/偏好/内容/测试表，旧数据保留', () async {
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
    expect(await db.getVersion(), 17);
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
    expect(itemColumns, containsAll(['correct_streak', 'last_correct_day', 'cut_at']));
    // v13：旧库补 edition，默认完整版；旧词条默认未斩。
    expect(row['edition'], 'full');
    // v14：三张内容表升级后为空，等内容幂等铺设。
    for (final table in const ['example_sentence', 'word_phrase', 'word_root']) {
      expect(
        Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM $table')),
        0,
        reason: '$table 升级后应为空，等内容幂等铺设',
      );
    }
    // v15：测试局 / 词汇量测评表升级后为空，且不参与调度。
    for (final table in const ['test_session', 'test_answer', 'vocab_test']) {
      expect(
        Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM $table')),
        0,
        reason: '$table 升级后应为空',
      );
    }
    final vocabColumns = (await db.rawQuery(
      'PRAGMA table_info(vocab_test)',
    )).map((r) => r['name']).toSet();
    expect(
      vocabColumns,
      containsAll([
        'taken_at',
        'estimated_low',
        'estimated_high',
        'known_count',
        'unsure_count',
        'unknown_count',
        'band_json',
      ]),
    );
    expect(
      Sqflite.firstIntValue(
        await db.rawQuery(
          "SELECT COUNT(*) FROM word_item WHERE cut_at IS NOT NULL",
        ),
      ),
      0,
    );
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
    // v14：旧库补内容展示开关，默认全开。
    expect(prefsRows.single['show_examples'], 1);
    expect(prefsRows.single['show_phrases'], 1);
    expect(prefsRows.single['show_roots'], 1);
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
    expect(oldLog['ladder_index'], isNull);
    await appDb.close();
  });

  test('v15 → v17 增量升级：新列带默认值，旧数据不丢，降级仍可写', () async {
    final path = dbPath('upgrade_v15.db');
    final raw = await databaseFactoryFfi.openDatabase(path);
    // 只造 v15 已有的结构（v15 之前没有 q_cloze / q_sentence / q_translate / source）。
    await raw.execute('''CREATE TABLE word_book (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      description TEXT,
      source_book_id TEXT,
      edition TEXT NOT NULL DEFAULT 'full',
      daily_new_limit INTEGER NOT NULL DEFAULT 20,
      daily_review_limit INTEGER NOT NULL DEFAULT 60,
      sort_order INTEGER NOT NULL DEFAULT 0,
      state TEXT NOT NULL DEFAULT 'active',
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL DEFAULT 0,
      deleted_at INTEGER
    )''');
    await raw.execute('''CREATE TABLE word_item (
      id TEXT PRIMARY KEY,
      word_book_id TEXT,
      word TEXT NOT NULL,
      word_key TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      deleted_at INTEGER
    )''');
    await raw.execute('''CREATE TABLE word_definition (
      id TEXT PRIMARY KEY,
      word_item_id TEXT,
      text TEXT,
      source TEXT,
      deleted_at INTEGER
    )''');
    await raw.execute('''CREATE TABLE review_log (
      id            TEXT    PRIMARY KEY,
      word_item_id  TEXT    NOT NULL,
      word_book_id  TEXT    NOT NULL,
      question_type TEXT    NOT NULL,
      quality       INTEGER NOT NULL,
      is_correct    INTEGER NOT NULL,
      is_new        INTEGER NOT NULL DEFAULT 0,
      duration_ms   INTEGER,
      reviewed_day  TEXT    NOT NULL,
      created_at    INTEGER NOT NULL,
      rating        TEXT,
      q_value       INTEGER,
      used_hint     INTEGER NOT NULL DEFAULT 0,
      ladder_index  INTEGER
    )''');
    await raw.execute('''CREATE TABLE app_settings (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      pron_accent TEXT NOT NULL DEFAULT 'us',
      auto_pron TEXT NOT NULL DEFAULT 'new',
      speech_rate REAL NOT NULL DEFAULT 1.0,
      audio_questions INTEGER NOT NULL DEFAULT 1,
      q_en2def INTEGER NOT NULL DEFAULT 1,
      q_def2en INTEGER NOT NULL DEFAULT 1,
      q_listen2def INTEGER NOT NULL DEFAULT 1,
      q_spell INTEGER NOT NULL DEFAULT 1,
      q_listen_spell INTEGER NOT NULL DEFAULT 0,
      q_judge INTEGER NOT NULL DEFAULT 1,
      spell_scope TEXT NOT NULL DEFAULT 'all',
      spell_hint INTEGER NOT NULL DEFAULT 0,
      option_count INTEGER NOT NULL DEFAULT 4,
      word_order TEXT NOT NULL DEFAULT 'book',
      wrong_strategy TEXT NOT NULL DEFAULT 'next_review',
      today_new_override INTEGER,
      override_date TEXT,
      show_examples INTEGER NOT NULL DEFAULT 1,
      show_phrases INTEGER NOT NULL DEFAULT 1,
      show_roots INTEGER NOT NULL DEFAULT 1,
      updated_at TEXT NOT NULL
    )''');
    await raw.insert('word_book', {
      'id': 'book_v15',
      'name': '升级前的词书',
      'created_at': 1,
      'updated_at': 1,
    });
    await raw.insert('word_item', {
      'id': 'w_v15',
      'word_book_id': 'book_v15',
      'word': 'abandon',
      'word_key': 'abandon',
      'created_at': 1,
      'updated_at': 1,
    });
    await raw.insert('word_definition', {
      'id': 'd_v15',
      'word_item_id': 'w_v15',
      'text': 'v. 放弃',
      'source': 'user_import',
    });
    await raw.insert('app_settings', {
      'id': 1,
      'spell_hint': 1,
      'spell_scope': 'new',
      'updated_at': '1',
    });
    await raw.insert('review_log', {
      'id': 'log_v15',
      'word_item_id': 'w_v15',
      'word_book_id': 'book_v15',
      'question_type': 'word_to_definition',
      'quality': 4,
      'is_correct': 1,
      'is_new': 1,
      'reviewed_day': '2026-12-16',
      'created_at': 1,
      'rating': 'known',
    });
    await raw.execute('PRAGMA user_version = 15');
    await raw.close();

    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await appDb.database;
    expect(await db.getVersion(), 17);

    // 旧数据一条不丢。
    expect(
      Sqflite.firstIntValue(
        await db.rawQuery("SELECT COUNT(*) FROM word_item WHERE id = 'w_v15'"),
      ),
      1,
    );
    final log = (await db.query(
      'review_log',
      where: 'id = ?',
      whereArgs: ['log_v15'],
    )).single;
    expect(log['rating'], 'known');
    expect(log['source'], 'study', reason: '旧流水升级后按「正常学习」归档');

    // 偏好：旧值保留，新开关落默认值。
    final prefs = (await db.query('app_settings')).single;
    expect(prefs['spell_hint'], 1);
    expect(prefs['spell_scope'], 'new');
    expect(prefs['q_cloze'], 1);
    expect(prefs['q_sentence'], 0);
    expect(prefs['q_translate'], 0);

    // 断点续做表升级后为空。
    final progressColumns = (await db.rawQuery(
      'PRAGMA table_info(quiz_progress)',
    )).map((r) => r['name']).toSet();
    expect(
      progressColumns,
      containsAll([
        'book_id',
        'mode',
        'session_id',
        'cursor',
        'queue_json',
        'runs_json',
        'meta_json',
      ]),
    );
    expect(
      Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM quiz_progress')),
      0,
    );

    // 「可回滚写」：旧版本不带新列也能继续写（新列有默认值 / 旧代码忽略新表）。
    await db.insert('review_log', {
      'id': 'log_after',
      'word_item_id': 'w_v15',
      'word_book_id': 'book_v15',
      'question_type': 'spelling',
      'quality': 3,
      'is_correct': 1,
      'is_new': 0,
      'reviewed_day': '2026-12-17',
      'created_at': 2,
    });
    final after = (await db.query(
      'review_log',
      where: 'id = ?',
      whereArgs: ['log_after'],
    )).single;
    expect(after['source'], 'study');
    await db.update(
      'app_settings',
      {'spell_hint': 0},
      where: 'id = 1',
    );
    expect((await db.query('app_settings')).single['spell_hint'], 0);
    await appDb.verifyIntegrity();
    await appDb.close();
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

  test('v16 → v17 增量升级：只新增三张表，旧数据不丢且可回滚写', () async {
    final path = dbPath('upgrade_v16.db');
    // 先用当前基线建库并写入数据，再删掉 v17 的三张新表把版本退回 16，
    // 等价于「v16 老库升上来」，且不必手写全部历史 DDL。
    final seed = AppDatabase(path: path, factory: databaseFactoryFfi);
    final seeded = await seed.database;
    await seeded.insert('word_book', {
      'id': 'book_v16',
      'name': '升级前的词书',
      'daily_new_limit': 20,
      'created_at': 1,
      'updated_at': 1,
    });
    await seeded.insert('word_item', {
      'id': 'w_v16',
      'word_book_id': 'book_v16',
      'word': 'abandon',
      'word_key': 'abandon',
      'created_at': 1,
      'updated_at': 1,
    });
    await seeded.insert('review_log', {
      'id': 'log_v16',
      'word_item_id': 'w_v16',
      'word_book_id': 'book_v16',
      'question_type': 'en2def',
      'quality': 4,
      'is_correct': 1,
      'is_new': 1,
      'duration_ms': 4200,
      'reviewed_day': '2026-12-16',
      'created_at': 1,
      'rating': 'known',
    });
    await seed.close();

    final raw = await databaseFactoryFfi.openDatabase(path);
    for (final table in const ['study_run', 'ai_analysis', 'ai_memory']) {
      await raw.execute('DROP TABLE IF EXISTS $table');
    }
    await raw.execute('PRAGMA user_version = 16');
    await raw.close();

    final appDb = AppDatabase(path: path, factory: databaseFactoryFfi);
    final db = await appDb.database;
    expect(await db.getVersion(), 17);

    // 旧数据一条不丢。
    expect(
      Sqflite.firstIntValue(
        await db.rawQuery("SELECT COUNT(*) FROM word_item WHERE id = 'w_v16'"),
      ),
      1,
    );
    final log = (await db.query(
      'review_log',
      where: 'id = ?',
      whereArgs: ['log_v16'],
    )).single;
    expect(log['rating'], 'known');
    expect(log['duration_ms'], 4200);

    // 三张新表建出来且为空。
    for (final table in const ['study_run', 'ai_analysis', 'ai_memory']) {
      expect(
        Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM $table')),
        0,
        reason: '$table 升级后应为空',
      );
    }

    // 可回滚写：旧代码不写新表也能继续写旧表（新列有默认值）。
    await db.insert('review_log', {
      'id': 'log_after_v16',
      'word_item_id': 'w_v16',
      'word_book_id': 'book_v16',
      'question_type': 'spell',
      'quality': 3,
      'is_correct': 1,
      'is_new': 0,
      'reviewed_day': '2026-12-17',
      'created_at': 2,
    });
    expect(
      (await db.query(
        'review_log',
        where: 'id = ?',
        whereArgs: ['log_after_v16'],
      )).single['source'],
      'study',
    );

    // 新表主键幂等：同一局重复写只留一条。
    for (var i = 0; i < 2; i++) {
      await db.rawInsert(
        'INSERT OR IGNORE INTO study_run '
        '(id, book_id, mode, study_day, started_at, finished_at, active_ms, answered, correct, created_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        ['s1', 'book_v16', 'today', '2026-12-17', 1, 2, 3000, 10, 8, 2],
      );
    }
    expect(
      Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM study_run')),
      1,
    );

    // 记忆 key 唯一：同一 kind + key 不能插两条。
    await db.insert('ai_memory', {
      'id': 'm1',
      'kind': 'daily_summary',
      'memory_key': 'daily:2026-12-17',
      'title': '12-17 学习',
      'content': '10 次作答',
      'weight': 70,
      'source': 'local_stats',
      'created_at': 1,
      'updated_at': 1,
    });
    await expectLater(
      db.rawInsert(
        'INSERT INTO ai_memory '
        '(id, kind, memory_key, title, content, weight, source, created_at, updated_at) '
        "VALUES ('m2', 'daily_summary', 'daily:2026-12-17', 'x', 'y', 70, 'local_stats', 1, 1)",
      ),
      throwsA(anything),
    );

    await appDb.verifyIntegrity();
    await appDb.close();
  });
}
