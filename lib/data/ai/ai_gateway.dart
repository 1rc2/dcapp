import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../../domain/ai/ai_failure.dart';

export '../../domain/ai/ai_failure.dart';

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
///   * 默认 90s 总超时，连通性测试用 10s（06 文档 A1.3）；
///   * 网络错误、超时、429、5xx 最多重试 2 次（共 3 次），指数退避 + 抖动；
///   * 401/402/400 不重试，直接给出可读原因；
///   * 429 优先遵循 Retry-After，且不超过 10s；
///   * 取消只在两次尝试之间生效（http 包无法中断单个请求），这一点写进 UI 文案。
class AiGateway {
  AiGateway({
    http.Client Function()? clientFactory,
    this.maxAttempts = 3,
    Random? random,
  }) : _clientFactory = clientFactory ?? http.Client.new,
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

        final error = AiGateway.mapHttpError(
          response: response,
          apiKey: apiKey,
          model: model,
        );
        final body = response.body.toLowerCase();

        // 少数模型/网关不认 response_format，降级重试一次纯文本模式
        if (response.statusCode == 400 &&
            jsonMode &&
            (body.contains('response_format') ||
                body.contains('json_object'))) {
          jsonMode = false;
          continue;
        }

        if (!error.retryable || attempt >= maxAttempts) throw error;
        await _sleepBeforeRetry(attempt, response.headers['retry-after']);
      } on TimeoutException {
        final error = AiCallException(
          kind: AiFailureKind.timeout,
          message: '连接超时，可能是网络或代理问题。',
          retryable: true,
          attempts: attempt,
        );
        if (attempt >= maxAttempts) throw error;
        await _sleepBeforeRetry(attempt, null);
      } on http.ClientException catch (e) {
        final error = AiGateway.clientFailure(
          raw: e.message,
          apiKey: apiKey,
          attempt: attempt,
        );
        if (!error.retryable || attempt >= maxAttempts) throw error;
        await _sleepBeforeRetry(attempt, null);
      } on HandshakeException catch (e) {
        throw AiCallException(
          kind: AiFailureKind.tls,
          message: '安全连接失败，检查系统时间或代理证书。',
          retryable: false,
          attempts: attempt,
          rawBody: AiGateway.sanitize(e.message, apiKey),
        );
      } on SocketException catch (e) {
        final error = AiCallException(
          kind: AiFailureKind.network,
          message: '网络不可达，检查网络或代理设置。',
          retryable: true,
          attempts: attempt,
          rawBody: AiGateway.sanitize(e.message, apiKey),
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
      promptTokens: usage is Map
          ? (usage['prompt_tokens'] as num?)?.toInt()
          : null,
      completionTokens: usage is Map
          ? (usage['completion_tokens'] as num?)?.toInt()
          : null,
      rawBody: body,
    );
  }

  /// HTTP 状态码 → 失败分类（严格对齐 06 文档 A1.4 的文案）。
  ///
  /// 公开给流式客户端复用，保证「测试连接 / 对话 / 阅读测试」三处文案一致。
  static AiCallException mapHttpError({
    required http.Response response,
    required String apiKey,
    required String model,
  }) {
    final status = response.statusCode;
    final body = response.body;
    final detail = _shorten(extractErrorMessage(body) ?? '');
    final lower = '$detail ${body.toLowerCase()}';

    bool has(List<String> keys) => keys.any(lower.contains);

    final AiFailureKind kind;
    final String message;
    final bool retryable;
    switch (status) {
      case 401:
        kind = AiFailureKind.auth;
        message = 'Key 无效或已失效，请检查是否复制完整。';
        retryable = false;
      case 403:
        kind = AiFailureKind.forbidden;
        message = '这个 Key 没有调用该模型的权限，或服务未开通。';
        retryable = false;
      case 402:
        kind = AiFailureKind.quota;
        message = '账户额度不足，请到服务商控制台充值。';
        retryable = false;
      case 429:
        kind = AiFailureKind.rateLimited;
        message = '请求太频繁或已达速率上限，等几十秒再试。';
        retryable = true;
      case 404:
        kind = AiFailureKind.modelNotFound;
        message = '模型名「$model」不存在，检查拼写或换成服务商列出的模型。';
        retryable = false;
      case 400:
        if (has([
          'context',
          'maximum',
          'too long',
          'too many tokens',
          'token 上限',
          '上下文',
        ])) {
          kind = AiFailureKind.contextTooLong;
          message = '内容太长超出了模型上限，减少词量或清空对话再试。';
          retryable = false;
        } else if (has([
          'content_filter',
          'content filter',
          'safety',
          'policy',
          '审核',
          '敏感',
        ])) {
          kind = AiFailureKind.contentPolicy;
          message = '内容被服务商拒绝，换个说法再试。';
          retryable = false;
        } else {
          kind = AiFailureKind.badRequest;
          message = '请求被服务端拒绝（400），检查 Base URL、模型名与参数。';
          retryable = false;
        }
      default:
        if (status >= 500) {
          kind = AiFailureKind.server;
          message = '服务商暂时故障，稍后再试。';
          retryable = true;
        } else {
          kind = AiFailureKind.badRequest;
          message = '请求被拒绝（$status），检查 Base URL 与模型名。';
          retryable = false;
        }
    }

    return AiCallException(
      kind: kind,
      message: detail.isEmpty ? message : '$message（$detail）',
      retryable: retryable,
      statusCode: status,
      rawBody: sanitize(body, apiKey),
    );
  }

  /// 连接层异常：TLS/证书 与 DNS/Socket 必须区分，否则用户不知道该改系统时间
  /// 还是改网络。
  static AiCallException clientFailure({
    required String raw,
    required String apiKey,
    int attempt = 1,
  }) {
    final lower = raw.toLowerCase();
    final tls =
        lower.contains('handshake') ||
        lower.contains('certificate') ||
        lower.contains('tls') ||
        lower.contains('ssl');
    return AiCallException(
      kind: tls ? AiFailureKind.tls : AiFailureKind.network,
      message: tls ? '安全连接失败，检查系统时间或代理证书。' : '网络不可达，检查网络或代理设置。',
      retryable: !tls,
      attempts: attempt,
      rawBody: sanitize(raw, apiKey),
    );
  }

  static String _shorten(String text) {
    final trimmed = text.trim();
    return trimmed.length > 160 ? trimmed.substring(0, 160) : trimmed;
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

  static String? extractErrorMessage(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final error = decoded['error'];
        if (error is Map && error['message'] is String) {
          return error['message'] as String;
        }
        if (decoded['message'] is String) return decoded['message'] as String;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  /// 日志/异常文本脱敏：Key 与 Authorization 头都不能原样出现。
  static String sanitize(String text, String apiKey) {
    var result = text;
    if (apiKey.isNotEmpty) {
      result = result.replaceAll(apiKey, '***');
    }
    return result.replaceAll(RegExp(r'Bearer\s+\S+'), 'Bearer sk-****');
  }
}
