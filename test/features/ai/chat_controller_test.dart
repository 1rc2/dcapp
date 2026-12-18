import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/ai/ai_chat.dart';
import 'package:wordbook/domain/ai/ai_failure.dart';
import 'package:wordbook/features/ai/chat_controller.dart';

class _MemoryChatRepository implements ChatRepository {
  final Map<String, ChatMessage> store = {};

  @override
  Future<List<ChatMessage>> messages(String threadId) async {
    final list = store.values.where((m) => m.threadId == threadId).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return list;
  }

  @override
  Future<void> upsert(ChatMessage message) async {
    store[message.id] = message;
  }

  @override
  Future<void> delete(String messageId) async {
    store.remove(messageId);
  }

  @override
  Future<void> clear(String threadId) async {
    store.removeWhere((_, message) => message.threadId == threadId);
  }
}

class _ManualStream implements AiChatStream {
  final StreamController<String> controller = StreamController<String>();
  bool cancelled = false;

  @override
  Stream<String> get deltas => controller.stream;

  @override
  void cancel() {
    cancelled = true;
    if (!controller.isClosed) controller.close();
  }

  void add(String chunk) => controller.add(chunk);

  void done() => controller.close();

  void fail(Object error) => controller.addError(error);
}

class _ManualStreamClient implements AiChatStreamClient {
  _ManualStream? last;
  int opened = 0;
  List<ChatTurn> history = const [];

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
    opened++;
    this.history = history;
    last = _ManualStream();
    return last!;
  }
}

void main() {
  late _MemoryChatRepository repository;
  late _ManualStreamClient client;
  late ChatController controller;
  var counter = 0;

  setUp(() {
    repository = _MemoryChatRepository();
    client = _ManualStreamClient();
    counter = 0;
    controller = ChatController(
      repository: repository,
      client: client,
      baseUrl: 'https://api.example.com/v1',
      apiKey: 'sk-test-12345678',
      model: 'test-model',
      newId: () => 'id-${counter++}',
    );
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('流式增量渲染并落库', () async {
    await controller.send('你好');
    expect(controller.messages.length, 2);
    expect(controller.sending, isTrue);

    client.last!.add('你');
    client.last!.add('好');
    await settle();
    expect(controller.messages.last.content, '你好');

    client.last!.done();
    await settle();
    expect(controller.sending, isFalse);
    expect(controller.messages.last.state, ChatMessageState.done);
    expect(repository.store.length, 2);
    // 上下文首条是用户消息，不包含占位空回复。
    expect(client.history.length, 1);
    expect(client.history.first.content, '你好');
  });

  test('停止：保留已生成内容并标记已停止', () async {
    await controller.send('写一段话');
    client.last!.add('这是已经生成的');
    await settle();

    await controller.stop();
    await settle();

    final last = controller.messages.last;
    expect(last.content, '这是已经生成的');
    expect(last.state, ChatMessageState.stopped);
    expect(client.last!.cancelled, isTrue);
    expect(controller.sending, isFalse);
    expect(repository.store[last.id]!.content, '这是已经生成的');
  });

  test('重试替换最后一条 AI 消息，不追加、不重复用户消息', () async {
    await controller.send('你好');
    client.last!.add('半截');
    await settle();
    client.last!.fail(
      const AiCallException(
        kind: AiFailureKind.network,
        message: '网络中断，回答不完整。',
        retryable: true,
      ),
    );
    await settle();

    expect(controller.messages.length, 2);
    expect(controller.messages.last.state, ChatMessageState.error);
    expect(controller.messages.last.content, '半截');

    await controller.retryLast();
    expect(controller.messages.length, 2);
    expect(controller.messages.last.content, isEmpty);
    expect(client.opened, 2);

    client.last!.add('完整回答');
    client.last!.done();
    await settle();

    expect(controller.messages.length, 2);
    expect(controller.messages.last.content, '完整回答');
    expect(
      controller.messages.where((message) => message.role == ChatRole.user).length,
      1,
    );
    expect(repository.store.length, 2);
  });

  test('清空对话只清 chat_message，不动其他数据', () async {
    await controller.send('你好');
    client.last!.done();
    await settle();
    expect(repository.store, isNotEmpty);

    await controller.clear();
    expect(controller.messages, isEmpty);
    expect(repository.store, isEmpty);
  });

  test('超长输入不发送', () async {
    await controller.send('a' * 4001);
    expect(controller.messages, isEmpty);
    expect(client.opened, 0);
  });

  test('离开页面再回来：会话从本地恢复，不丢消息', () async {
    await controller.send('你好');
    client.last!.add('已保存的回答');
    client.last!.done();
    await settle();
    expect(controller.messages, hasLength(2));
    controller.dispose();

    // 模拟从 tab 切走（页面销毁）后重新进入：新控制器从同一仓储加载。
    final reopened = ChatController(
      repository: repository,
      client: _ManualStreamClient(),
      baseUrl: 'https://api.example.com/v1',
      apiKey: 'sk-test-12345678',
      model: 'test-model',
      newId: () => 'id-reopen-$counter++',
    );
    await reopened.load();

    expect(reopened.messages, hasLength(2));
    expect(reopened.messages.first.content, '你好');
    expect(reopened.messages.last.content, '已保存的回答');
    reopened.dispose();
  });
}
