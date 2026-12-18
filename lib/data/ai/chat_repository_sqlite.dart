import 'package:sqflite/sqflite.dart';

import '../../core/clock.dart';
import '../../domain/ai/ai_chat.dart';
import '../db/app_database.dart';

/// 对话落库：只写 `chat_message`，不碰词书、释义与调度字段。
class SqliteChatRepository implements ChatRepository {
  SqliteChatRepository({
    required AppDatabase database,
    Clock clock = const SystemClock(),
  }) : _database = database,
       _clock = clock;

  final AppDatabase _database;
  final Clock _clock;

  @override
  Future<List<ChatMessage>> messages(String threadId) async {
    final db = await _database.database;
    final rows = await db.query(
      'chat_message',
      where: 'thread_id = ?',
      whereArgs: [threadId],
      orderBy: 'created_at ASC, rowid ASC',
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  @override
  Future<void> upsert(ChatMessage message) async {
    final db = await _database.database;
    await db.insert('chat_message', {
      'id': message.id,
      'thread_id': message.threadId,
      'role': message.role.name,
      'content': message.content,
      'model': message.model,
      'state': message.state.name,
      'created_at': message.createdAt.millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Future<void> delete(String messageId) async {
    final db = await _database.database;
    await db.delete('chat_message', where: 'id = ?', whereArgs: [messageId]);
  }

  @override
  Future<void> clear(String threadId) async {
    final db = await _database.database;
    await db.delete('chat_message', where: 'thread_id = ?', whereArgs: [threadId]);
  }

  ChatMessage _fromRow(Map<String, Object?> row) {
    final createdAt = DateTime.fromMillisecondsSinceEpoch(
      (row['created_at'] as num?)?.toInt() ??
          _clock.now().millisecondsSinceEpoch,
    );
    return ChatMessage(
      id: row['id'] as String,
      threadId: row['thread_id'] as String,
      role: row['role'] == 'assistant' ? ChatRole.assistant : ChatRole.user,
      content: (row['content'] as String?) ?? '',
      model: row['model'] as String?,
      state: switch (row['state']) {
        'stopped' => ChatMessageState.stopped,
        'error' => ChatMessageState.error,
        _ => ChatMessageState.done,
      },
      createdAt: createdAt,
    );
  }
}
