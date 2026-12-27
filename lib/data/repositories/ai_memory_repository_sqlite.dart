import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../domain/ai/ai_memory.dart';
import '../../domain/repositories/analysis_repositories.dart';
import '../db/app_database.dart';

/// 本地记忆存储：按「kind + memoryKey」幂等 upsert，清除过的 key 不再重建。
class SqliteAiMemoryRepository implements AiMemoryRepository {
  SqliteAiMemoryRepository({
    required AppDatabase database,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
  }) : _database = database,
       _ids = ids,
       _clock = clock;

  final AppDatabase _database;
  final IdGenerator _ids;
  final Clock _clock;

  @override
  Future<List<AiMemoryItem>> list({int limit = 100}) async {
    final db = await _database.database;
    final rows = await db.query(
      'ai_memory',
      where: 'deleted_at IS NULL',
      orderBy: 'weight DESC, updated_at DESC',
      limit: limit.clamp(1, 500),
    );
    final items = <AiMemoryItem>[];
    for (final row in rows) {
      final kind = AiMemoryKind.fromDb((row['kind'] as String?) ?? '');
      if (kind == null) continue;
      items.add(
        AiMemoryItem(
          id: (row['id'] as String?) ?? '',
          kind: kind,
          memoryKey: (row['memory_key'] as String?) ?? '',
          title: (row['title'] as String?) ?? '',
          content: (row['content'] as String?) ?? '',
          weight: (row['weight'] as num?)?.toInt() ?? 0,
          source: (row['source'] as String?) ?? '',
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            (row['created_at'] as num?)?.toInt() ?? 0,
          ),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(
            (row['updated_at'] as num?)?.toInt() ?? 0,
          ),
        ),
      );
    }
    return items;
  }

  @override
  Future<void> upsert(AiMemoryDraft draft) async {
    final db = await _database.database;
    final now = _clock.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      final existing = await txn.query(
        'ai_memory',
        where: 'kind = ? AND memory_key = ?',
        whereArgs: [draft.kind.dbValue, draft.memoryKey],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        // 用户清除过的记忆不再自动重建，否则「清除」就没有意义。
        if (existing.first['deleted_at'] != null) return;
        await txn.update(
          'ai_memory',
          {
            'title': draft.title,
            'content': draft.content,
            'weight': draft.weight,
            'source': draft.source,
            'updated_at': now,
          },
          where: 'id = ?',
          whereArgs: [existing.first['id']],
        );
        return;
      }
      await txn.insert('ai_memory', {
        'id': _ids.next(),
        'kind': draft.kind.dbValue,
        'memory_key': draft.memoryKey,
        'title': draft.title,
        'content': draft.content,
        'weight': draft.weight,
        'source': draft.source,
        'created_at': now,
        'updated_at': now,
      });
    });
  }

  @override
  Future<void> delete(String id) async {
    final db = await _database.database;
    await db.update(
      'ai_memory',
      {'deleted_at': _clock.now().millisecondsSinceEpoch},
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
    );
  }

  @override
  Future<void> clearAll() async {
    final db = await _database.database;
    await db.update(
      'ai_memory',
      {'deleted_at': _clock.now().millisecondsSinceEpoch},
      where: 'deleted_at IS NULL',
    );
  }
}
