import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/ai_providers.dart';
import 'package:wordbook/app/di/providers.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/domain/ai/ai_analysis.dart';
import 'package:wordbook/domain/ai/ai_availability.dart';
import 'package:wordbook/domain/ai/ai_failure.dart';
import 'package:wordbook/domain/ai/ai_provider.dart';
import 'package:wordbook/domain/repositories/analysis_repositories.dart';
import 'package:wordbook/domain/study/learning_stats.dart';
import 'package:wordbook/features/ai/ai_analysis_page.dart';
import 'package:wordbook/features/common/app_theme.dart';

class _FailingRunner implements AiAnalysisRunner {
  @override
  Future<AiAnalysisRecord> generate({LearningStats? stats}) async {
    throw const AiCallException(
      kind: AiFailureKind.network,
      message: '网络不可达，检查网络或代理设置。',
      retryable: true,
    );
  }
}

LearningStats _stats() => LearningStats.build(
  answers: [
    for (var i = 0; i < 24; i++)
      StudyAnswerSample(
        wordItemId: 'w${i % 6}',
        word: 'word$i',
        questionType: 'en2def',
        day: i < 12 ? '2026-12-25' : '2026-12-26',
        correct: i % 3 != 0,
        durationMs: 4000,
        isNew: i < 4,
      ),
  ],
  runs: const [],
  plans: const [
    BookPlanSample(
      bookId: 'b1',
      name: '四级核心',
      total: 100,
      learned: 40,
      dailyNewLimit: 20,
    ),
  ],
  days: const [
    '2026-12-20',
    '2026-12-21',
    '2026-12-22',
    '2026-12-23',
    '2026-12-24',
    '2026-12-25',
    '2026-12-26',
  ],
  generatedAt: DateTime(2026, 12, 26, 21),
);

AiProviderConfig _config() => AiProviderConfig(
  id: 'c1',
  providerId: 'deepseek',
  displayName: 'DeepSeek',
  baseUrl: 'https://api.deepseek.com/v1',
  model: 'deepseek-chat',
  keyRef: 'k1',
  isActive: true,
  createdAt: DateTime(2026, 12, 1),
  updatedAt: DateTime(2026, 12, 1),
);

Future<void> _pump(
  WidgetTester tester, {
  required AiAvailability availability,
  required AiAnalysisRunner runner,
}) async {
  // 页面较长：放大视口让 ListView 一次建完，避免断言被懒加载挡掉。
  tester.view.physicalSize = const Size(1200, 4200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        clockProvider.overrideWithValue(FixedClock(DateTime(2026, 12, 26, 21))),
        learningStatsProvider.overrideWith((ref) async => _stats()),
        aiAvailabilityProvider.overrideWith((ref) async => availability),
        aiAnalysisHistoryProvider.overrideWith(
          (ref) async => const <AiAnalysisRecord>[],
        ),
        aiAnalysisServiceProvider.overrideWithValue(runner),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: const AiAnalysisPage()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('未配置 Key：本地统计照常显示，AI 区块只给配置入口', (tester) async {
    await _pump(
      tester,
      availability: const AiAvailability(),
      runner: _FailingRunner(),
    );

    expect(find.text('本地统计（不依赖 AI）'), findsOneWidget);
    expect(find.text('每词平均'), findsOneWidget);
    expect(find.text('计划完成进度'), findsOneWidget);
    expect(find.text('四级核心'), findsOneWidget);
    // 没有 Key 时不出现生成按钮，只显示「未配置」与配置入口。
    expect(find.text('生成分析'), findsNothing);
    expect(find.textContaining('还没有配置 AI 服务商'), findsOneWidget);
    expect(find.text('去配置'), findsWidgets);
  });

  testWidgets('AI 失败降级：本地统计保留，建议区显示原因并可重试', (tester) async {
    await _pump(
      tester,
      availability: AiAvailability(
        state: AiConfigState.ready,
        config: _config(),
      ),
      runner: _FailingRunner(),
    );

    expect(find.text('本地统计（不依赖 AI）'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('analysis-generate')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('analysis-ai-error')), findsOneWidget);
    expect(find.textContaining('网络不可达'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    // 失败不影响顶部统计。
    expect(find.text('每词平均'), findsOneWidget);
    expect(find.text('四级核心'), findsOneWidget);
  });
}
