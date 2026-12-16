import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

enum AiFailureKind {
  network,
  timeout,
  cancelled,
  auth,
  quota,
  rateLimited,
  modelNotFound,
  badRequest,
  server,
  emptyResponse,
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

class AiMessage {
  const AiMessage.system(this.content) : role = 'system';
  const AiMessage.user(this.content) : role = 'user';
  const AiMessage.assistant(this.content) : role = 'assistant';

  final String role;
  final String content;

  Map<String, Object?> toJson() => {'role': role, 'content': content};
}

class AiChatOptions {
  const AiChatOptions({
    this.maxTokens = 2048,
    this.temperature = 0.7,
    this.jsonMode = true,
    this.timeout = const Duration(seconds: 90),
  });

  final int maxTokens;
  final double temperature;
  final bool jsonMode;
  final Duration timeout;
}

class AiChatResponse {
  const AiChatResponse({
    required this.content,
    this.promptTokens,
    this.completionTokens,
    required this.rawBody,
  });

  final String content;
  final int? promptTokens;
  final int? completionTokens;
  final String rawBody;
}

class AiCancelToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

/// OpenAI 兼容协议适配器。
///
/// 超时/重试策略（详见 04 文档）：
///   * 默认 90s 总超时，连通性测试用 15s；
///   * 网络错误、超时、429、5xx 最多重试 2 次（共 3 次），指数退避 + 抖动；
///   * 401/402/400 不重试，直接给出可读原因；
///   * 429 优先遵循 Retry-After，且不超过 10s；
///   * 取消只在两次尝试之间生效（http 包无法中断单个请求），这一点写进 UI 文案。
class AiGateway {
  AiGateway({
    http.Client Function()? clientFactory,
    this.maxAttempts = 3,
    Random? random,
  })  : _clientFactory = clientFactory ?? http.Client.new,
        _random = random ?? Random();

  final http.Client Function() _clientFactory;
  final int maxAttempts;
  final Random _random;

  Future<AiChatResponse> chat({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    AiChatOptions options = const AiChatOptions(),
    AiCancelToken? cancelToken,
  }) async {
    final url = Uri.parse('${_trimSlash(baseUrl)}/chat/completions');
    var jsonMode = options.jsonMode;
    var attempt = 0;

    while (true) {
      attempt++;
      if (cancelToken?.isCancelled ?? false) {
        throw const AiCallException(
          kind: AiFailureKind.cancelled,
          message: '已取消本次请求。',
          retryable: false,
        );
      }

      final client = _clientFactory();
      try {
        final response = await client
            .post(
              url,
              headers: {
                'Authorization': 'Bearer $apiKey',
                'Content-Type': 'application/json; charset=utf-8',
              },
              body: jsonEncode({
                'model': model,
                'messages': messages.map((m) => m.toJson()).toList(),
                'stream': false,
                'max_tokens': options.maxTokens,
                'temperature': options.temperature,
                if (jsonMode) 'response_format': {'type': 'json_object'},
              }),
            )
            .timeout(options.timeout);

        if (response.statusCode >= 200 && response.statusCode < 300) {
          return _parseSuccess(response.body);
        }

        final error = _mapHttpError(response, apiKey);
        final body = response.body.toLowerCase();

        // 少数模型/网关不认 response_format，降级重试一次纯文本模式
        if (response.statusCode == 400 &&
            jsonMode &&
            (body.contains('response_format') || body.contains('json_object'))) {
          jsonMode = false;
          continue;
        }

        if (!error.retryable || attempt >= maxAttempts) throw error;
        await _sleepBeforeRetry(attempt, response.headers['retry-after']);
      } on TimeoutException {
        final error = AiCallException(
          kind: AiFailureKind.timeout,
          message: '请求超时（${options.timeout.inSeconds}s），请检查网络或换用更快的模型。',
          retryable: true,
          attempts: attempt,
        );
        if (attempt >= maxAttempts) throw error;
        await _sleepBeforeRetry(attempt, null);
      } on http.ClientException catch (e) {
        final error = AiCallException(
          kind: AiFailureKind.network,
          message: '网络请求失败：${_sanitize(e.message, apiKey)}',
          retryable: true,
          attempts: attempt,
        );
        if (attempt >= maxAttempts) throw error;
        await _sleepBeforeRetry(attempt, null);
      } finally {
        client.close();
      }
    }
  }

  AiChatResponse _parseSuccess(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (error) {
      throw AiCallException(
        kind: AiFailureKind.emptyResponse,
        message: '服务端返回的不是合法 JSON：${error.message}',
        retryable: false,
        rawBody: body,
      );
    }
    if (decoded is! Map) {
      throw AiCallException(
        kind: AiFailureKind.emptyResponse,
        message: '服务端返回的结构异常。',
        retryable: false,
        rawBody: body,
      );
    }
    final choices = decoded['choices'];
    final first = choices is List && choices.isNotEmpty ? choices.first : null;
    final message = first is Map ? first['message'] : null;
    final content = message is Map ? message['content'] : null;
    if (content is! String || content.trim().isEmpty) {
      throw AiCallException(
        kind: AiFailureKind.emptyResponse,
        message: '模型返回了空内容，可重试或更换模型。',
        retryable: true,
        rawBody: body,
      );
    }
    final usage = decoded['usage'];
    return AiChatResponse(
      content: content,
      promptTokens: usage is Map ? (usage['prompt_tokens'] as num?)?.toInt() : null,
      completionTokens: usage is Map ? (usage['completion_tokens'] as num?)?.toInt() : null,
      rawBody: body,
    );
  }

  AiCallException _mapHttpError(http.Response response, String apiKey) {
    final raw = response.body;
    final message = _extractErrorMessage(raw) ?? 'HTTP ${response.statusCode}';
    final kind = switch (response.statusCode) {
      401 || 403 => AiFailureKind.auth,
      402 => AiFailureKind.quota,
      404 => AiFailureKind.modelNotFound,
      429 => AiFailureKind.rateLimited,
      >= 500 => AiFailureKind.server,
      _ => AiFailureKind.badRequest,
    };
    final retryable = kind == AiFailureKind.rateLimited || kind == AiFailureKind.server;
    return AiCallException(
      kind: kind,
      message: switch (kind) {
        AiFailureKind.auth => '密钥无效或无权限（401/403）。请到设置页重新填写。',
        AiFailureKind.quota => '额度不足或未开通计费（402）。请检查服务商账户。',
        AiFailureKind.modelNotFound => '模型不存在（404）：$message',
        AiFailureKind.rateLimited => '请求过于频繁（429），已自动重试。',
        AiFailureKind.server => '服务商暂时不可用（${response.statusCode}）。',
        _ => '请求被拒绝（${response.statusCode}）：$message',
      },
      retryable: retryable,
      statusCode: response.statusCode,
      rawBody: _sanitize(raw, apiKey),
    );
  }

  Future<void> _sleepBeforeRetry(int attempt, String? retryAfter) async {
    final fromHeader = int.tryParse(retryAfter ?? '');
    final baseMs = fromHeader != null
        ? min(fromHeader * 1000, 10000)
        : (1 << (attempt - 1)) * 1000;
    final jitter = _random.nextInt(400);
    await Future<void>.delayed(Duration(milliseconds: baseMs + jitter));
  }

  static String _trimSlash(String value) =>
      value.endsWith('/') ? value.substring(0, value.length - 1) : value;

  static String? _extractErrorMessage(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final error = decoded['error'];
        if (error is Map && error['message'] is String) return error['message'] as String;
        if (decoded['message'] is String) return decoded['message'] as String;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  static String _sanitize(String text, String apiKey) {
    if (apiKey.isEmpty) return text;
    return text.replaceAll(apiKey, '***');
  }
}
