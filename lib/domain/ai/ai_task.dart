import 'dart:convert';

class AiTaskStatus {
  const AiTaskStatus._();

  static const pending = 'pending';
  static const running = 'running';
  static const paused = 'paused';
  static const failed = 'failed';
  static const done = 'done';
  static const cancelled = 'cancelled';
}

/// 一次 AI 动作（可能跨多个请求块）。cursor 是断点续答的核心：
/// 每成功一块就把 offset 落库，崩溃/断网后从 offset 继续，已花的 token 不重复花。
class AiTask {
  const AiTask({
    required this.id,
    required this.kind,
    required this.providerConfigId,
    required this.bookId,
    required this.recordId,
    required this.requestKey,
    required this.promptVersion,
    required this.payloadJson,
    required this.cursorOffset,
    required this.total,
    required this.status,
    required this.attempts,
    this.lastError,
  });

  final String id;
  final String kind;
  final String? providerConfigId;
  final String? bookId;
  final String? recordId;
  final String requestKey;
  final int promptVersion;
  final String payloadJson;
  final int cursorOffset;
  final int total;
  final String status;
  final int attempts;
  final String? lastError;

  bool get isFinished => status == AiTaskStatus.done;

  Map<String, Object?> toRow() => {
        'id': id,
        'kind': kind,
        'provider_config_id': providerConfigId,
        'word_book_id': bookId,
        'record_id': recordId,
        'request_key': requestKey,
        'prompt_version': promptVersion,
        'payload_json': payloadJson,
        'cursor_json': jsonEncode({'offset': cursorOffset, 'total': total}),
        'status': status,
        'attempts': attempts,
        'last_error': lastError,
      };

  static AiTask fromRow(Map<String, Object?> row) {
    final cursor = _decodeCursor(row['cursor_json']);
    return AiTask(
      id: row['id'] as String,
      kind: row['kind'] as String,
      providerConfigId: row['provider_config_id'] as String?,
      bookId: row['word_book_id'] as String?,
      recordId: row['record_id'] as String?,
      requestKey: row['request_key'] as String,
      promptVersion: (row['prompt_version'] as num).toInt(),
      payloadJson: row['payload_json'] as String,
      cursorOffset: (cursor['offset'] as num?)?.toInt() ?? 0,
      total: (cursor['total'] as num?)?.toInt() ?? 0,
      status: row['status'] as String,
      attempts: (row['attempts'] as num?)?.toInt() ?? 0,
      lastError: row['last_error'] as String?,
    );
  }

  static Map<String, Object?> _decodeCursor(Object? value) {
    if (value is! String || value.isEmpty) return const {};
    try {
      final decoded = jsonDecode(value);
      return decoded is Map ? decoded.cast<String, Object?>() : const {};
    } on FormatException {
      return const {};
    }
  }
}
