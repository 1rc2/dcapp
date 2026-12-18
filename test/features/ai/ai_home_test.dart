import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/ai_providers.dart';
import 'package:wordbook/app/di/providers.dart';
import 'package:wordbook/domain/ai/ai_availability.dart';
import 'package:wordbook/domain/ai/ai_chat.dart';
import 'package:wordbook/domain/ai/ai_provider.dart';
import 'package:wordbook/domain/ai/reading_test.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/repositories/repositories.dart';
import 'package:wordbook/features/ai/ai_guide.dart';
import 'package:wordbook/features/ai/ai_home_page.dart';
import 'package:wordbook/features/ai/chat_page.dart';
import 'package:wordbook/features/ai/reading_test_page.dart';

class _FakeProviderRepository implements AiProviderRepository {
  _FakeProviderRepository(this.config);

  final AiProviderConfig config;

  @override
  Future<AiProviderConfig?> active() async => config;

  @override
  Future<String?> readKey(AiProviderConfig config) async => 'sk-test-12345678';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryChatRepository implements ChatRepository {
  final Map<String, ChatMessage> store = {};

  @override
  Future<List<ChatMessage>> messages(String threadId) async => store.values
      .where((message) => message.threadId == threadId)
      .toList(growable: false);

  @override
  Future<void> upsert(ChatMessage message) async => store[message.id] = message;

  @override
  Future<void> delete(String messageId) async => store.remove(messageId);

  @override
  Future<void> clear(String threadId) async =>
      store.removeWhere((_, message) => message.threadId == threadId);
}

class _SilentStreamClient implements AiChatStreamClient {
  @override
  AiChatStream open({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<ChatTurn> history,
    required String systemPrompt,
    required Duration firstByteTimeout,
    required Duration totalTimeout,
  }) => throw UnimplementedError('测试不发送消息');
}

class _FakeWordItemRepository implements WordItemRepository {
  _FakeWordItemRepository(this.item);

  final WordItem item;

  @override
  Future<WordItem?> findById(String id) async => id == item.id ? item : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _EmptyWordSource implements ReadingWordSource {
  @override
  Future<int> learnedWordCount() async => 0;

  @override
  Future<List<ReadingWordCandidate>> pick({
    required int count,
    int offset = 0,
  }) async => const [];
}

AiProviderConfig _config() => AiProviderConfig(
  id: 'cfg-1',
  providerId: 'deepseek',
  displayName: 'DeepSeek（默认）',
  baseUrl: 'https://api.deepseek.com/v1',
  model: 'deepseek-chat',
  keyRef: 'ai.key.cfg-1',
  createdAt: DateTime(2026, 1, 1),
  updatedAt: DateTime(2026, 1, 1),
);

WordItem _wordItem() => WordItem(
  id: 'w1',
  wordBookId: 'b1',
  word: 'apple',
  wordKey: 'apple',
  createdAt: DateTime(2026, 1, 1),
  updatedAt: DateTime(2026, 1, 1),
  definitions: [
    WordDefinition(
      id: 'd1',
      wordItemId: 'w1',
      text: 'n. 苹果',
      source: DefinitionSource.userImport,
      position: 0,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    ),
  ],
);

void main() {
  test('第四个 tab 的下标映射正确', () {
    expect(tabIndexFor('/books'), 0);
    expect(tabIndexFor('/plan'), 1);
    expect(tabIndexFor('/stats'), 2);
    expect(tabIndexFor('/ai'), 3);
    expect(tabIndexFor('/ai/chat'), 3);
  });

  testWidgets('AI 首页：未配置时两个入口都在，且给出状态与配置入口', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiAvailabilityProvider.overrideWith(
            (ref) async => const AiAvailability(),
          ),
        ],
        child: const MaterialApp(home: AiHomePage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('AI 对话'), findsOneWidget);
    expect(find.text('阅读测试'), findsOneWidget);
    expect(find.textContaining('还没有配置'), findsOneWidget);
    expect(find.text('去配置'), findsOneWidget);
    expect(find.textContaining('0.4.0'), findsNothing);
  });

  testWidgets('AI 首页：已配置时显示服务商与模型', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiAvailabilityProvider.overrideWith(
            (ref) async => AiAvailability(
              state: AiConfigState.ready,
              config: _config(),
            ),
          ),
        ],
        child: const MaterialApp(home: AiHomePage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('AI 已配置'), findsOneWidget);
    expect(find.textContaining('deepseek-chat'), findsOneWidget);
  });

  testWidgets('未配置时阅读测试进入引导页', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiAvailabilityProvider.overrideWith(
            (ref) async => const AiAvailability(),
          ),
          readingWordSourceProvider.overrideWithValue(_EmptyWordSource()),
        ],
        child: const MaterialApp(home: ReadingTestPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AiGuideCard), findsOneWidget);
    expect(find.text('还没有配置 AI'), findsOneWidget);
  });

  testWidgets('从词书详情进入对话：带词条引用 chip', (tester) async {
    final config = _config();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiAvailabilityProvider.overrideWith(
            (ref) async => AiAvailability(
              state: AiConfigState.ready,
              config: config,
            ),
          ),
          aiProviderRepositoryProvider.overrideWithValue(
            _FakeProviderRepository(config),
          ),
          chatRepositoryProvider.overrideWithValue(_MemoryChatRepository()),
          aiChatStreamClientProvider.overrideWithValue(_SilentStreamClient()),
          wordItemRepositoryProvider.overrideWithValue(
            _FakeWordItemRepository(_wordItem()),
          ),
        ],
        child: const MaterialApp(home: ChatPage(wordId: 'w1')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(InputChip), findsOneWidget);
    expect(find.textContaining('apple'), findsOneWidget);
    expect(find.textContaining('n. 苹果'), findsOneWidget);
    expect(find.byTooltip('发送'), findsOneWidget);
  });
}
