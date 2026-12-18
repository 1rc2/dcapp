import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/ai_providers.dart';
import 'package:wordbook/domain/ai/ai_availability.dart';
import 'package:wordbook/domain/ai/ai_provider.dart';
import 'package:wordbook/features/ai/ai_guide.dart';
import 'package:wordbook/features/ai/ai_tools_section.dart';
import 'package:wordbook/features/ai/chat_page.dart';

void main() {
  testWidgets('未配置：三行入口可见，说明缺什么，不出现过期版本文案', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: AiToolsSection(availability: AiAvailability())),
        ),
      ),
    );

    expect(find.text('AI 对话'), findsOneWidget);
    expect(find.text('AI 阅读测试'), findsOneWidget);
    expect(find.text('AI 检验（出题 / 掌握度 / 诊断）'), findsOneWidget);
    expect(find.textContaining('还没有配置'), findsOneWidget);
    expect(find.textContaining('去配置'), findsOneWidget);
    expect(find.textContaining('0.4.0'), findsNothing);
  });

  testWidgets('Key 读取失败：提示重新填写，不显示成「未配置」', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: AiToolsSection(
              availability: AiAvailability(
                state: AiConfigState.keyUnreadable,
                keyError: '密钥读取失败，可能是系统安全存储被重置。',
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.textContaining('Key 读取失败'), findsOneWidget);
    expect(find.textContaining('重新填写'), findsWidgets);
    expect(find.textContaining('还没有配置'), findsNothing);
  });

  testWidgets('已配置：显示服务商与模型，入口不再引导', (tester) async {
    final config = AiProviderConfig(
      id: 'cfg-1',
      providerId: 'deepseek',
      displayName: 'DeepSeek（默认）',
      baseUrl: 'https://api.deepseek.com/v1',
      model: 'deepseek-chat',
      keyRef: 'ai.key.cfg-1',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: AiToolsSection(
              availability: AiAvailability(
                state: AiConfigState.ready,
                config: config,
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('AI 已配置'), findsOneWidget);
    expect(find.textContaining('deepseek-chat'), findsOneWidget);
    expect(find.textContaining('去配置'), findsNothing);
  });

  testWidgets('聊天页在无 Key 时整页引导，不发请求', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiAvailabilityProvider.overrideWith(
            (ref) async => const AiAvailability(),
          ),
        ],
        child: const MaterialApp(home: ChatPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AiGuideCard), findsOneWidget);
    expect(find.text('还没有配置 AI'), findsOneWidget);
    expect(find.textContaining('不配置也能正常背单词'), findsOneWidget);
    expect(find.textContaining('去配置'), findsOneWidget);
  });
}
