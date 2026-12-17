import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../domain/ai/ai_task.dart';
import '../db/app_database.dart';
import 'ai_gateway.dart';

class AiRuntimeConfig {
  const AiRuntimeConfig({
    required this.providerConfigId,
    required this.baseUrl,
    required this.model,
    required this.apiKey,
    this.maxTokens = 2048,
    this.temperature = 0.7,
  });

  final String providerConfigId;
  final String baseUrl;
  final String model;

  /// 只驻留内存，绝不写库、绝不进日志。
  final String apiKey;
  final int maxTokens;
  final double temperature;
}

/// AI 任务的创建、分块执行、断点落库与状态机。
///
/// 分工：本类不拼 Prompt、不管 HTTP；调用方传入 `requestChunk`（一次请求一块）
/// 和 `persistChunk`（在事务内写题目/掌握分）。这样：
///   * 不同 AI 场景复用同一套重试与续答逻辑；
///   * 单测可以用假 requestChunk 模拟超时/坏 JSON，不触发真实计费。
class AiTaskService {
  AiTaskService({
    required AppDatabase database,
    required IdGenerator ids,
    required Clock clock,
  }) : _database = database,
       _ids = ids,
       _clock = clock;

  final AppDatabase _database;
  final IdGenerator _ids;
  final Clock _clock;

  Future<AiTask> createOrResume({
    required String kind,
    required AiRuntimeConfig config,
    required List<String> wordKeys,
    String? wordBookId,
    String? recordId,
    int promptVersion = 1,
    int chunkSize = 20,
  }) async {
    final db = await _database.database;
    final requestKey = sha256
        .convert(
          utf8.encode(
            '$kind|${wordBookId ?? '-'}|${wordKeys.join(',')}|v$promptVersion',
          ),
        )
        .toString();

    final existing = await db.query(
      'ai_task',
      where: 'request_key = ? AND status != ?',
      whereArgs: [requestKey, AiTaskStatus.cancelled],
      orderBy: 'created_at DESC',
      limit: 1,
    );
    if (existing.isNotEmpty) return AiTask.fromRow(existing.first);

    final now = _clock.now().millisecondsSinceEpoch;
    final task = AiTask(
      id: _ids.next(),
      kind: kind,
      providerConfigId: config.providerConfigId,
      bookId: wordBookId,
      recordId: recordId,
      requestKey: requestKey,
      promptVersion: promptVersion,
      payloadJson: jsonEncode({'words': wordKeys, 'chunkSize': chunkSize}),
      cursorOffset: 0,
      total: wordKeys.length,
      status: AiTaskStatus.pending,
      attempts: 0,
    );
    await db.insert('ai_task', {
      ...task.toRow(),
      'created_at': now,
      'updated_at': now,
    });
    return task;
  }

  /// 从 `task.cursorOffset` 开始逐块执行。
  /// 每块成功即写入 cursor；中途失败保留已完成的块，UI 显示「继续」。
  Future<void> run({
    required AiTask task,
    required List<String> wordKeys,
    required int chunkSize,
    required Future<AiChatResponse> Function(List<String> chunk) requestChunk,
    required Future<void> Function(
      DatabaseExecutor txn,
      List<String> chunk,
      AiChatResponse response,
    )
    persistChunk,
  }) async {
    final db = await _database.database;
    var offset = task.cursorOffset.clamp(0, wordKeys.length).toInt();
    var attempts = task.attempts;

    while (offset < wordKeys.length) {
      final end = min(offset + chunkSize, wordKeys.length);
      final chunk = wordKeys.sublist(offset, end);
      attempts++;

      try {
        final response = await requestChunk(chunk);
        await db.transaction((txn) async {
          await persistChunk(txn, chunk, response);
          offset = end;
          await txn.update(
            'ai_task',
            {
              'cursor_json': jsonEncode({
                'offset': offset,
                'total': wordKeys.length,
              }),
              'status': AiTaskStatus.running,
              'attempts': attempts,
              'updated_at': _clock.now().millisecondsSinceEpoch,
            },
            where: 'id = ?',
            whereArgs: [task.id],
          );
        });
      } on AiCallException catch (error) {
        await _markFailed(task.id, attempts, error);
        rethrow;
      } on Object catch (error) {
        // 解析失败/本地写库失败等：保留 cursor，允许用户重试该块
        await _markFailed(
          task.id,
          attempts,
          AiCallException(
            kind: AiFailureKind.badRequest,
            message: '处理本批数据失败：$error',
            retryable: false,
          ),
        );
        rethrow;
      }
    }

    await db.update(
      'ai_task',
      {
        'status': AiTaskStatus.done,
        'updated_at': _clock.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [task.id],
    );
  }

  Future<void> cancel(String taskId) async {
    final db = await _database.database;
    await db.update(
      'ai_task',
      {
        'status': AiTaskStatus.cancelled,
        'updated_at': _clock.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [taskId],
    );
  }

  Future<void> _markFailed(
    String taskId,
    int attempts,
    AiCallException error,
  ) async {
    final db = await _database.database;
    final paused =
        error.kind == AiFailureKind.network ||
        error.kind == AiFailureKind.timeout ||
        error.kind == AiFailureKind.rateLimited ||
        error.kind == AiFailureKind.server;
    await db.update(
      'ai_task',
      {
        'status': paused ? AiTaskStatus.paused : AiTaskStatus.failed,
        'attempts': attempts,
        'last_error': '${error.kind.code}: ${error.message}',
        'updated_at': _clock.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [taskId],
    );
  }
}

extension on AiFailureKind {
  String get code => name;
}
