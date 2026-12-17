/// AI 调用失败分类（纯领域，不依赖 http）。
///
/// 与 06 文档 A1.4 的 10 类错误一一对应，另加超时/取消/空响应。
/// UI 不允许出现「未知错误」：任何异常都必须落到某一类，并给出去向明确的
/// [AiFailureKind.actionLabel]。
library;

enum AiFailureKind {
  /// 401：Key 无效或已失效。
  auth,

  /// 403：无权限或服务未开通。
  forbidden,

  /// 402：额度不足。
  quota,

  /// 429：限流。
  rateLimited,

  /// 404 + model：模型不存在。
  modelNotFound,

  /// 400 + 上下文超限。
  contextTooLong,

  /// 400 + 内容策略/审核拒绝。
  contentPolicy,

  /// 其它 4xx：参数或地址不对。
  badRequest,

  /// DNS / Socket：网络不可达。
  network,

  /// TLS / 证书异常。
  tls,

  /// 5xx：服务端故障。
  server,

  /// 请求超时。
  timeout,

  /// 用户主动取消。
  cancelled,

  /// 2xx 但没有可用内容。
  emptyResponse,
}

extension AiFailureKindView on AiFailureKind {
  /// 失败时唯一可做的下一步（按钮文案）。
  String get actionLabel => switch (this) {
    AiFailureKind.auth => '重新填写',
    AiFailureKind.forbidden => '去服务商控制台',
    AiFailureKind.quota => '知道了',
    AiFailureKind.rateLimited => '重试',
    AiFailureKind.modelNotFound => '修改模型',
    AiFailureKind.contextTooLong => '调整',
    AiFailureKind.contentPolicy => '修改输入',
    AiFailureKind.badRequest => '修改配置',
    AiFailureKind.network => '重试',
    AiFailureKind.tls => '知道了',
    AiFailureKind.server => '重试',
    AiFailureKind.timeout => '重试',
    AiFailureKind.cancelled => '重试',
    AiFailureKind.emptyResponse => '重试',
  };

  /// 是否属于「配置/账户」问题（这类问题重试没有意义，要去改配置）。
  bool get isConfigProblem => switch (this) {
    AiFailureKind.auth ||
    AiFailureKind.forbidden ||
    AiFailureKind.quota ||
    AiFailureKind.modelNotFound ||
    AiFailureKind.badRequest ||
    AiFailureKind.tls => true,
    _ => false,
  };
}

/// AI 调用失败。UI 依据 kind 展示具体原因，绝不显示原始密钥。
class AiCallException implements Exception {
  const AiCallException({
    required this.kind,
    required this.message,
    required this.retryable,
    this.statusCode,
    this.rawBody,
    this.attempts = 1,
  });

  final AiFailureKind kind;
  final String message;
  final bool retryable;
  final int? statusCode;
  final String? rawBody;
  final int attempts;

  @override
  String toString() => 'AiCallException(${kind.name}, $statusCode): $message';
}
