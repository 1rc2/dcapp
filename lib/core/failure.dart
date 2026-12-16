/// 失败分类：UI 只依赖这个封闭类型，不依赖 sqflite / http 的异常类型。
sealed class AppFailure {
  const AppFailure(this.message, {this.cause, this.stackTrace});

  /// 可直接展示给用户的中文说明（不包含密钥、URL 中的敏感参数）。
  final String message;
  final Object? cause;
  final StackTrace? stackTrace;
}

/// 兜底：未预期异常。正式环境应上报到本地日志，不上报用户内容。
final class UnexpectedFailure extends AppFailure {
  const UnexpectedFailure(super.message, {super.cause, super.stackTrace});
}

/// 用户输入或数据校验失败，可原地修改重试。
final class ValidationFailure extends AppFailure {
  const ValidationFailure(super.message, {this.field});
  final String? field;
}

/// 数据库不可用 / 迁移失败等，属于阻断性问题。
final class DatabaseFailure extends AppFailure {
  const DatabaseFailure(super.message, {this.isRecoverable = false, super.cause, super.stackTrace});
  final bool isRecoverable;
}

/// 能力不可用（无 TTS 语音包、无 AI 密钥等）。调用方必须走降级而不是崩溃。
final class CapabilityUnavailable extends AppFailure {
  const CapabilityUnavailable(super.message, {this.code});
  final String? code;
}
