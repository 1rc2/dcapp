import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/ai/chat_repository_sqlite.dart';
import 'package:wordbook/data/ai/reading_test_repository_sqlite.dart';
import 'package:wordbook/domain/ai/ai_chat.dart';
import 'package:wordbook/domain/ai/reading_test.dart';

import '../../helpers/reading_fixtures.dart';
import '../../helpers/test_database.dart';

/// 06 文档 A4：AI 只读学习数据，不写任何调度字段。
void main() {
  late TestDatabase testDatabase;

  setUp(() async {
    testDatabase = await TestDatabase.create();
    final db = await testDatabase.database.database;
    await db.insert('word_book', {
      'id': 'book-1',
      'name': '测试词书',
      'daily_new_limit': 20,
      'daily_review_limit': 60,
      'sort_order': 0,
      'state': 'active',
      'created_at': 1,
      'updated_at': 1,
    });
    for (final word in ['apple', 'brave', 'candle', 'dolphin', 'engine']) {
      await db.insert('word_item', {
        'id': 'item-$word',
        'word_book_id': 'book-1',
        'word': word,
        'word_key': word,
        'position': 0,
        'status': 'review',
        'ease_factor': 2.5,
        'interval_days': 6,
        'repetitions': 3,
        'lapses': 1,
        'next_review_at': 123456,
        'last_review_at': 120000,
        'last_review_correct': 1,
        'created_at': 1,
        'updated_at': 1,
      });
    }
  });

  tearDown(() async {
    await testDatabase.dispose();
  });

  Future<Map<String, Object?>> wordSnapshot() async {
    final db = await testDatabase.database.database;
    final rows = await db.query(
      'word_item',
      where: 'id = ?',
      whereArgs: ['item-apple'],
    );
    return rows.first;
  }

  test('保存阅读测试记录不改 word_item 调度字段，也不写 review_log', () async {
    final before = await wordSnapshot();
    final repository = SqliteReadingTestRepository(
      database: testDatabase.database,
      ids: UuidIdGenerator(),
    );
    final set = validReadingSet(
      wordCount: 5,
      words: ['apple', 'brave', 'candle', 'dolphin', 'engine'],
    );

    await repository.save(
      ReadingRecordDraft(
        wordIds: const [
          'item-apple',
          'item-brave',
          'item-candle',
          'item-dolphin',
          'item-engine',
        ],
        set: set,
        answers: const {0: 0, 1: 1, 2: 2},
        score: 1,
        model: 'test-model',
        promptVersion: 1,
        durationMs: 1234,
      ),
    );

    expect(await wordSnapshot(), before);
    final db = await testDatabase.database.database;
    final reviews = await db.query('review_log');
    expect(reviews, isEmpty);
    final records = await db.query('reading_test_record');
    expect(records, hasLength(1));
    expect(records.first['score'], 1.0);
    expect(records.first['word_ids'], contains('item-apple'));
  });

  test('对话只写 chat_message，不碰词书与调度', () async {
    final before = await wordSnapshot();
    final repository = SqliteChatRepository(database: testDatabase.database);
    final message = ChatMessage(
      id: 'msg-1',
      threadId: ChatLimits.threadId,
      role: ChatRole.user,
      content: 'apple 和 brave 有什么区别？',
      createdAt: DateTime(2026, 1, 1),
    );
    await repository.upsert(message);

    expect(await repository.messages(ChatLimits.threadId), hasLength(1));
    expect(await wordSnapshot(), before);

    final db = await testDatabase.database.database;
    expect(await db.query('review_log'), isEmpty);
    await repository.clear(ChatLimits.threadId);
    expect(await repository.messages(ChatLimits.threadId), isEmpty);
  });
}
