/// AI 对话的领域模型、上下文裁剪与流式端口。
///
/// 边界（06 文档 A2/A4）：对话只读写 `chat_message`，不产生词条、不改释义、
/// 不写任何调度字段（memory_level / ef / interval / next_review / is_wrong）。
library;

enum ChatRole { user, assistant }

enum ChatMessageState {
  /// 正常结束。
  done,

  /// 用户点了停止，内容保留。
  stopped,

  /// 请求失败或中断，已生成的部分保留。
  error,
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.threadId,
    required this.role,
    required this.content,
    required this.createdAt,
    this.model,
    this.state = ChatMessageState.done,
  });

  final String id;
  final String threadId;
  final ChatRole role;
  final String content;
  final String? model;
  final ChatMessageState state;
  final DateTime createdAt;

  bool get isAssistant => role == ChatRole.assistant;

  ChatMessage copyWith({
    String? content,
    String? model,
    ChatMessageState? state,
    DateTime? createdAt,
  }) {
    return ChatMessage(
      id: id,
      threadId: threadId,
      role: role,
      content: content ?? this.content,
      model: model ?? this.model,
      state: state ?? this.state,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}

/// 对话的硬上限，集中在这里，UI 与测试都不另写数字。
class ChatLimits {
  const ChatLimits._();

  /// 单条输入 4000 字符（约 2000 汉字）。
  static const int maxInputChars = 4000;

  /// 只带最近 20 条（10 轮）作为上下文。
  static const int contextMessages = 20;

  static const Duration firstByteTimeout = Duration(seconds: 15);
  static const Duration totalTimeout = Duration(seconds: 120);

  static const String threadId = 'default';
}

/// 上下文裁剪结果：`omitted` 是更早、不再作为上下文的消息条数。
class ChatContext {
  const ChatContext({required this.turns, required this.omitted});

  final List<ChatMessage> turns;
  final int omitted;

  bool get isEmpty => turns.isEmpty;
}

ChatContext buildChatContext(List<ChatMessage> messages) {
  final usable = messages
      .where((message) => message.content.trim().isNotEmpty)
      .toList(growable: false);
  if (usable.length <= ChatLimits.contextMessages) {
    return ChatContext(turns: usable, omitted: 0);
  }
  final start = usable.length - ChatLimits.contextMessages;
  return ChatContext(turns: usable.sublist(start), omitted: start);
}

/// 对话的系统提示词：只聊学习，且明确不具备改词书/改计划的能力。
const String defaultChatSystemPrompt = '''
你是一位耐心的英语学习助手，用简体中文回答，必要时给出英文例句与用法区别。
只讨论英语学习、词汇、语法与阅读相关内容。
你不具备修改用户词书、释义或复习计划的能力，也不承诺替用户记住任何内容。
''';

/// 粗略 token 估算：中文约 1 字 1 token，英文约 4 字符 1 token。
int estimateTokens(String text) {
  if (text.trim().isEmpty) return 0;
  var cjk = 0;
  for (final rune in text.runes) {
    if (rune >= 0x4E00 && rune <= 0x9FFF) cjk++;
  }
  final others = text.runes.length - cjk;
  return cjk + (others / 4).ceil();
}

class ChatTurn {
  const ChatTurn({required this.role, required this.content});

  final ChatRole role;
  final String content;
}

abstract interface class ChatRepository {
  Future<List<ChatMessage>> messages(String threadId);
  Future<void> upsert(ChatMessage message);
  Future<void> delete(String messageId);
  Future<void> clear(String threadId);
}

/// 流式端口：一次请求 = 一个 [AiChatStream]，取消时只中断这一条。
abstract interface class AiChatStreamClient {
  AiChatStream open({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<ChatTurn> history,
    required String systemPrompt,
    required Duration firstByteTimeout,
    required Duration totalTimeout,
  });
}

abstract interface class AiChatStream {
  /// 增量文本块；错误以 `AiCallException` 形式抛出。
  Stream<String> get deltas;

  /// 中断请求；已经产出的文本由调用方保留。
  void cancel();
}
