import 'dart:convert';

import '../../domain/ai/ai_analysis.dart';
import '../../domain/repositories/analysis_repositories.dart';
import '../db/app_database.dart';

/// AI 分析历史：一次生成一条，trigger_key 唯一，重复提交不会多写。
class SqliteAiAnalysisRepository implements AiAnalysisRepository {
  SqliteAiAnalysisRepository({required AppDatabase database})
    : _database = database;

  final AppDatabase _database;

  @override
  Future<AiAnalysisRecord?> findByTrigger(String triggerKey) async {
    final db = await _database.database;
    final rows = await db.query(
      'ai_analysis',
      where: 'trigger_key = ?',
      whereArgs: [triggerKey],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _fromRow(rows.first);
  }

  @override
  Future<AiAnalysisRecord> insertIfAbsent(AiAnalysisRecord record) async {
    final db = await _database.database;
    final existing = await findByTrigger(record.triggerKey);
    if (existing != null) return existing;
    try {
      await db.insert('ai_analysis', {
        'id': record.id,
        'trigger_key': record.triggerKey,
        'prompt_version': record.promptVersion,
        'model': record.model,
        'local_stats_json': jsonEncode(record.snapshot.toJson()),
        'result_json': jsonEncode(record.result.toJson()),
        'feedback': record.feedback?.dbValue,
        'feedback_at': record.feedbackAt?.millisecondsSinceEpoch,
        'created_day': record.snapshot.day,
        'created_at': record.createdAt.millisecondsSinceEpoch,
      });
      return record;
    } on Object {
      // 并发/重入时唯一键会挡住第二次写入：直接回到库里那一条。
      final stored = await findByTrigger(record.triggerKey);
      if (stored != null) return stored;
      rethrow;
    }
  }

  @override
  Future<List<AiAnalysisRecord>> history({int limit = 20}) async {
    final db = await _database.database;
    final rows = await db.query(
      'ai_analysis',
      orderBy: 'created_at DESC',
      limit: limit.clamp(1, 100),
    );
    final records = <AiAnalysisRecord>[];
    for (final row in rows) {
      final record = _fromRow(row);
      if (record != null) records.add(record);
    }
    return records;
  }

  @override
  Future<void> setFeedback({
    required String id,
    required SuggestionFeedback feedback,
    required DateTime at,
  }) async {
    final db = await _database.database;
    await db.update(
      'ai_analysis',
      {
        'feedback': feedback.dbValue,
        'feedback_at': at.millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  static AiAnalysisRecord? _fromRow(Map<String, Object?> row) {
    try {
      final snapshotRaw = jsonDecode(row['local_stats_json'] as String? ?? '');
      final resultRaw = jsonDecode(row['result_json'] as String? ?? '');
      if (snapshotRaw is! Map || resultRaw is! Map) return null;
      return AiAnalysisRecord(
        id: (row['id'] as String?) ?? '',
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          (row['created_at'] as num?)?.toInt() ?? 0,
        ),
        triggerKey: (row['trigger_key'] as String?) ?? '',
        promptVersion: (row['prompt_version'] as num?)?.toInt() ?? 1,
        model: (row['model'] as String?) ?? '',
        snapshot: AiAnalysisSnapshot.fromJson(
          snapshotRaw.cast<Object?, Object?>(),
        ),
        result: AiAnalysisResult.fromJson(resultRaw.cast<Object?, Object?>()),
        feedback: SuggestionFeedback.fromDb(row['feedback'] as String?),
        feedbackAt: row['feedback_at'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(
                (row['feedback_at'] as num).toInt(),
              ),
      );
    } on Object {
      // 历史里万一有坏 JSON，跳过这一条，不让整页崩掉。
      return null;
    }
  }
}
