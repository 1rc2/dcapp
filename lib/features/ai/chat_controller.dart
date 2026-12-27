import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/ids.dart';
import '../../domain/ai/ai_chat.dart';
import '../../domain/ai/ai_failure.dart';

/// AI 对话的会话控制器：流式渲染、停止保留、重试替换、清空。
///
/// 只依赖领域端口（[ChatRepository] / [AiChatStreamClient]），不碰数据库实现，
/// 也不 import 任何 data 文件——单测可以直接注入假实现。
class ChatController extends ChangeNotifier {
  ChatController({
    required ChatRepository repository,
    required AiChatStreamClient client,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.threadId = ChatLimits.threadId,
    this.memoryDigest = '',
    String Function()? newId,
  }) : _repository = repository,
       _client = client,
       _newId = newId ?? (() => UuidIdGenerator().next());

  final ChatRepository _repository;
  final AiChatStreamClient _client;
  final String Function() _newId;

  final String baseUrl;
  final String apiKey;
  final String model;
  final String threadId;

  /// 本地记忆的有界摘要；为空时行为与旧版本完全一致。
  final String memoryDigest;

  /// 注入记忆后的系统提示词：记忆只是背景，不允许模型据此编造学习经历。
  String get systemPrompt => memoryDigest.trim().isEmpty
      ? defaultChatSystemPrompt
      : '$defaultChatSystemPrompt\n\n${memoryDigest.trim()}';

  final List<ChatMessage> _messages = [];
  AiChatStream? _stream;
  StreamSubscription<String>? _subscription;
  String _buffer = '';
  String? _activeAssistantId;
  int _generation = 0;
  bool _sending = false;
  AiCallException? _lastError;

  List<ChatMessage> get messages => List.unmodifiable(_messages);

  bool get sending => _sending;

  AiCallException? get lastError => _lastError;

  /// 更早、不再作为上下文的消息条数。
  int get omittedCount => buildChatContext(_messages).omitted;

  ChatMessage? get lastMessage =>
      _messages.isEmpty ? null : _messages.last;

  bool get canRetry {
    final last = lastMessage;
    return !_sending && last != null && last.isAssistant;
  }

  Future<void> load() async {
    final loaded = await _repository.messages(threadId);
    _messages
      ..clear()
      ..addAll(loaded);
    notifyListeners();
  }

  /// 输入超限时给出可读提示；返回 null 表示可以发送。
  static String? validateInput(String text) {
    if (text.trim().isEmpty) return '先输入内容再发送。';
    if (text.runes.length > ChatLimits.maxInputChars) {
      return '单条最多 ${ChatLimits.maxInputChars} 字符（约 2000 汉字），请删减后再发。';
    }
    return null;
  }

  Future<void> send(String text) async {
    if (_sending) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty || validateInput(trimmed) != null) return;

    final userMessage = ChatMessage(
      id: _newId(),
      threadId: threadId,
      role: ChatRole.user,
      content: trimmed,
      createdAt: DateTime.now(),
    );
    _messages.add(userMessage);
    notifyListeners();
    await _repository.upsert(userMessage);
    await _run();
  }

  /// 重试最后一条 AI 回复：先删除该条再重新生成，位置不变、不追加。
  Future<void> retryLast() async {
    if (!canRetry) return;
    final last = _messages.removeLast();
    await _repository.delete(last.id);
    notifyListeners();
    await _run();
  }

  Future<void> _run() async {
    final generation = ++_generation;
    final assistant = ChatMessage(
      id: _newId(),
      threadId: threadId,
      role: ChatRole.assistant,
      content: '',
      model: model,
      state: ChatMessageState.done,
      createdAt: DateTime.now(),
    );
    _messages.add(assistant);
    _activeAssistantId = assistant.id;
    _buffer = '';
    _lastError = null;
    _sending = true;
    notifyListeners();

    final context = buildChatContext(_messages.sublist(0, _messages.length - 1));
    final stream = _client.open(
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      history: [
        for (final message in context.turns)
          ChatTurn(role: message.role, content: message.content),
      ],
      systemPrompt: systemPrompt,
      firstByteTimeout: ChatLimits.firstByteTimeout,
      totalTimeout: ChatLimits.totalTimeout,
    );
    _stream = stream;

    _subscription = stream.deltas.listen(
      (chunk) {
        if (generation != _generation) return;
        _buffer += chunk;
        _replaceAssistant(state: ChatMessageState.done);
      },
      onError: (Object error) {
        if (generation != _generation) return;
        final failure = error is AiCallException
            ? error
            : const AiCallException(
                kind: AiFailureKind.network,
                message: '网络中断，回答不完整。',
                retryable: true,
              );
        _finalize(
          generation: generation,
          state: ChatMessageState.error,
          failure: failure,
        );
      },
      onDone: () {
        if (generation != _generation) return;
        _finalize(
          generation: generation,
          state: ChatMessageState.done,
          failure: null,
        );
      },
      cancelOnError: true,
    );
  }

  /// 停止：立即中断请求，已生成内容保留并标记「已停止」。
  Future<void> stop() async {
    if (_stream == null) return;
    // 先让后续 onDone / onError 失效，避免「停止」被记成正常结束。
    _generation++;
    _stream?.cancel();
    await _subscription?.cancel();
    _subscription = null;
    _stream = null;
    await _persistFinal(state: ChatMessageState.stopped, failure: null);
  }

  Future<void> clear() async {
    _generation++;
    _stream?.cancel();
    await _subscription?.cancel();
    _subscription = null;
    _stream = null;
    _sending = false;
    _lastError = null;
    _messages.clear();
    notifyListeners();
    await _repository.clear(threadId);
  }

  void _replaceAssistant({required ChatMessageState state}) {
    final id = _activeAssistantId;
    if (id == null) return;
    final index = _messages.indexWhere((message) => message.id == id);
    if (index < 0) return;
    _messages[index] = _messages[index].copyWith(content: _buffer, state: state);
    notifyListeners();
  }

  Future<void> _finalize({
    required int generation,
    required ChatMessageState state,
    required AiCallException? failure,
  }) async {
    if (generation != _generation) return;
    _generation++;
    _stream = null;
    _subscription = null;
    await _persistFinal(state: state, failure: failure);
  }

  /// 把当前缓冲写入最后一条 AI 消息并落库（停止与结束共用）。
  Future<void> _persistFinal({
    required ChatMessageState state,
    required AiCallException? failure,
  }) async {
    _sending = false;
    _lastError = failure;
    final id = _activeAssistantId;
    _activeAssistantId = null;
    if (id == null) {
      notifyListeners();
      return;
    }
    final index = _messages.indexWhere((message) => message.id == id);
    if (index < 0) {
      notifyListeners();
      return;
    }
    final updated = _messages[index].copyWith(content: _buffer, state: state);
    _messages[index] = updated;
    notifyListeners();
    await _repository.upsert(updated);
  }

  @override
  void dispose() {
    _generation++;
    _stream?.cancel();
    _subscription?.cancel();
    super.dispose();
  }
}
