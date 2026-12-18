import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/ai/ai_chat.dart';
import 'package:wordbook/features/ai/chat_controller.dart';

void main() {
  ChatMessage message(int index) => ChatMessage(
    id: 'm$index',
    threadId: ChatLimits.threadId,
    role: index.isEven ? ChatRole.user : ChatRole.assistant,
    content: '内容 $index',
    createdAt: DateTime(2026, 1, 1).add(Duration(minutes: index)),
  );

  test('上下文只带最近 20 条，更早的计数用于提示', () {
    final messages = [for (var i = 0; i < 25; i++) message(i)];
    final context = buildChatContext(messages);
    expect(context.turns.length, ChatLimits.contextMessages);
    expect(context.omitted, 5);
    expect(context.turns.first.content, '内容 5');
    expect(context.turns.last.content, '内容 24');
  });

  test('不足 20 条时不折叠', () {
    final context = buildChatContext([for (var i = 0; i < 4; i++) message(i)]);
    expect(context.omitted, 0);
    expect(context.turns.length, 4);
  });

  test('空内容不进入上下文', () {
    final messages = [
      message(0),
      ChatMessage(
        id: 'empty',
        threadId: ChatLimits.threadId,
        role: ChatRole.assistant,
        content: '   ',
        createdAt: DateTime(2026, 1, 1),
      ),
    ];
    expect(buildChatContext(messages).turns.length, 1);
  });

  test('单条输入上限 4000 字符', () {
    expect(ChatController.validateInput('   '), isNotNull);
    expect(ChatController.validateInput('a' * 4000), isNull);
    expect(ChatController.validateInput('a' * 4001), contains('4000'));
  });

  test('token 估算：中文按字、英文按 4 字符', () {
    expect(estimateTokens(''), 0);
    expect(estimateTokens('你好'), 2);
    expect(estimateTokens('abcd'), 1);
  });
}
