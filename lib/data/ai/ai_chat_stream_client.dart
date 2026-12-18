import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../domain/ai/ai_chat.dart';
import 'ai_gateway.dart';

/// OpenAI 兼容协议的 SSE 流式对话客户端。
///
/// 与 [AiGateway.chat] 的分工：普通请求走一次性 JSON；对话要逐块渲染，
/// 因此单独用 `stream: true` + `data:` 行解析。
///
/// 超时口径（06 文档 A2）：
///   * 首字节 15s 未到 → 判失败；
///   * 整体 120s 强制结束，已生成内容保留（由页面自行保留）；
///   * 用户点停止＝直接中断连接，不把取消当错误。
class HttpAiChatStreamClient implements AiChatStreamClient {
  HttpAiChatStreamClient({http.Client Function()? clientFactory})
    : _clientFactory = clientFactory ?? http.Client.new;

  final http.Client Function() _clientFactory;

  @override
  AiChatStream open({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<ChatTurn> history,
    required String systemPrompt,
    required Duration firstByteTimeout,
    required Duration totalTimeout,
  }) {
    return _HttpAiChatStream(
      clientFactory: _clientFactory,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      history: history,
      systemPrompt: systemPrompt,
      firstByteTimeout: firstByteTimeout,
      totalTimeout: totalTimeout,
    );
  }
}

class _HttpAiChatStream implements AiChatStream {
  _HttpAiChatStream({
    required http.Client Function() clientFactory,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    required this.history,
    required this.systemPrompt,
    required this.firstByteTimeout,
    required this.totalTimeout,
  }) : _clientFactory = clientFactory {
    _start();
  }

  final http.Client Function() _clientFactory;
  final String baseUrl;
  final String apiKey;
  final String model;
  final List<ChatTurn> history;
  final String systemPrompt;
  final Duration firstByteTimeout;
  final Duration totalTimeout;

  final StreamController<String> _controller = StreamController<String>();
  http.Client? _client;
  StreamSubscription<String>? _subscription;
  Timer? _firstByteTimer;
  Timer? _totalTimer;
  bool _finished = false;
  bool _receivedAny = false;

  @override
  Stream<String> get deltas => _controller.stream;

  @override
  void cancel() {
    if (_finished) return;
    _shutdown();
    if (!_controller.isClosed) _controller.close();
  }

  Future<void> _start() async {
    _firstByteTimer = Timer(firstByteTimeout, () {
      _fail(
        const AiCallException(
          kind: AiFailureKind.timeout,
          message: '等待首个响应超时（15 秒），可能是网络或代理问题。',
          retryable: true,
        ),
      );
    });
    _totalTimer = Timer(totalTimeout, () {
      _fail(
        const AiCallException(
          kind: AiFailureKind.timeout,
          message: '回答超过 120 秒已停止，已保留生成内容。',
          retryable: true,
        ),
      );
    });

    try {
      final client = _clientFactory();
      _client = client;
      final uri = Uri.parse('${_trimSlash(baseUrl)}/chat/completions');
      final request = http.Request('POST', uri)
        ..headers.addAll({
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json; charset=utf-8',
          'Accept': 'text/event-stream',
        })
        ..body = jsonEncode({
          'model': model,
          'stream': true,
          'temperature': 0.7,
          'messages': [
            if (systemPrompt.trim().isNotEmpty) ...[
              {'role': 'system', 'content': systemPrompt},
            ],
            for (final turn in history)
              {
                'role': turn.role == ChatRole.assistant ? 'assistant' : 'user',
                'content': turn.content,
              },
          ],
        });

      final response = await client.send(request);
      if (_finished) return;

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await response.stream.bytesToString();
        if (_finished) return;
        _fail(
          AiGateway.mapHttpError(
            response: http.Response(body, response.statusCode),
            apiKey: apiKey,
            model: model,
          ),
        );
        return;
      }

      final lines = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      _subscription = lines.listen(
        _onLine,
        onError: _onStreamError,
        onDone: _onStreamDone,
        cancelOnError: true,
      );
    } on Object catch (error) {
      if (_finished) return;
      _fail(_mapError(error));
    }
  }

  void _onLine(String line) {
    if (_finished) return;
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith(':')) return;
    if (!trimmed.startsWith('data:')) return;
    final payload = trimmed.substring(5).trim();
    if (payload.isEmpty) return;
    if (payload == '[DONE]') {
      _complete();
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException {
      // 单块坏数据不致命，继续读后面的块。
      return;
    }
    if (decoded is! Map) return;
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) return;
    final first = choices.first;
    if (first is! Map) return;
    final delta = first['delta'];
    final content = delta is Map
        ? delta['content']
        : (first['message'] is Map
              ? (first['message'] as Map)['content']
              : null);
    if (content is String && content.isNotEmpty) {
      _emit(content);
    }
  }

  void _emit(String chunk) {
    if (_finished || _controller.isClosed) return;
    _receivedAny = true;
    _firstByteTimer?.cancel();
    _controller.add(chunk);
  }

  void _onStreamDone() {
    if (_finished) return;
    if (!_receivedAny) {
      _fail(
        const AiCallException(
          kind: AiFailureKind.emptyResponse,
          message: '模型返回了空内容，可重试或更换模型。',
          retryable: true,
        ),
      );
      return;
    }
    _complete();
  }

  void _onStreamError(Object error) {
    if (_finished) return;
    _fail(_mapError(error));
  }

  AiCallException _mapError(Object error) {
    if (error is AiCallException) return error;
    if (error is http.ClientException) {
      return AiGateway.clientFailure(raw: error.message, apiKey: apiKey);
    }
    if (error is TimeoutException) {
      return const AiCallException(
        kind: AiFailureKind.timeout,
        message: '连接超时，可能是网络或代理问题。',
        retryable: true,
      );
    }
    return AiCallException(
      kind: AiFailureKind.network,
      message: '网络中断，回答不完整。',
      retryable: true,
      rawBody: AiGateway.sanitize('$error', apiKey),
    );
  }

  void _complete() {
    if (_finished) return;
    _finished = true;
    _shutdown();
    if (!_controller.isClosed) _controller.close();
  }

  void _fail(AiCallException error) {
    if (_finished) return;
    _finished = true;
    _shutdown();
    if (!_controller.isClosed) {
      _controller.addError(error);
      _controller.close();
    }
  }

  void _shutdown() {
    _firstByteTimer?.cancel();
    _totalTimer?.cancel();
    _firstByteTimer = null;
    _totalTimer = null;
    _subscription?.cancel();
    _subscription = null;
    _client?.close();
    _client = null;
  }

  static String _trimSlash(String value) =>
      value.endsWith('/') ? value.substring(0, value.length - 1) : value;
}
