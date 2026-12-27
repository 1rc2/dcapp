import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/ai/ai_analysis.dart';
import 'package:wordbook/domain/export/analysis_export.dart';
import 'package:wordbook/domain/study/learning_stats.dart';

LearningStats _stats() {
  return LearningStats.build(
    answers: [
      for (var i = 0; i < 24; i++)
        StudyAnswerSample(
          wordItemId: 'w${i % 6}',
          word: 'word$i',
          questionType: i.isEven ? 'en2def' : 'spell',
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
}

AiAnalysisRecord _record() {
  return AiAnalysisRecord(
    id: 'a1',
    createdAt: DateTime(2026, 12, 26, 20, 30),
    triggerKey: 'trigger',
    promptVersion: 1,
    model: 'deepseek-chat',
    snapshot: const AiAnalysisSnapshot(
      day: '2026-12-26',
      answerCount: 24,
      correctCount: 16,
      totalDurationMs: 96000,
      recentNewPerDay: 2,
      weakType: 'spell',
    ),
    result: const AiAnalysisResult(
      recentStatus: '近两天稳定在 24 次作答，正确率约 67%。',
      weakWords: [AiWeakWord(word: 'abandon', reason: '拼写错 2 次')],
      weakTypes: [AiWeakType(type: '拼写', reason: '正确率偏低', accuracy: 0.5)],
      pacing: AiPacingAdvice(
        dailyNewWords: 15,
        timeAdvice: '早上 20 分钟，睡前复习 10 分钟。',
        reason: '每词约 4 秒。',
      ),
      stageSummary: '基础词形已熟，输出型题型需要加练。',
      actions: ['每天补 10 个拼写题'],
    ),
    feedback: SuggestionFeedback.useful,
    feedbackAt: DateTime(2026, 12, 26, 20, 35),
  );
}

void main() {
  test('Markdown 导出：统计、建议、反馈都在，且不含密钥字段', () {
    final content = buildAnalysisExport(
      bundle: AnalysisExportBundle(
        stats: _stats(),
        records: [_record()],
        exportedAt: DateTime(2026, 12, 26, 21, 5),
      ),
      format: AnalysisExportFormat.markdown,
    );

    expect(content.fileName, endsWith('.md'));
    expect(content.content, contains('# 学习分析报告'));
    expect(content.content, contains('四级核心'));
    expect(content.content, contains('拼写'));
    expect(content.content, contains('abandon'));
    expect(content.content, contains('用户反馈：有用'));
    expect(content.content, contains('每天 15 个新词'));
    // 安全底线：导出内容不能出现任何密钥/安全存储痕迹。
    expect(content.content, isNot(contains('apiKey')));
    expect(content.content, isNot(contains('api_key')));
    expect(content.content, isNot(contains('sk-secret-sentinel')));
    expect(content.content, isNot(contains('key_ref')));
    expect(content.content, isNot(contains('Authorization')));
  });

  test('JSON 导出：结构可解析，含统计与历史，且不含密钥字段', () {
    final content = buildAnalysisExport(
      bundle: AnalysisExportBundle(
        stats: _stats(),
        records: [_record()],
        exportedAt: DateTime(2026, 12, 26, 21, 5),
      ),
      format: AnalysisExportFormat.json,
    );

    expect(content.fileName, endsWith('.json'));
    final decoded = jsonDecode(content.content) as Map<String, Object?>;
    expect(decoded['exportedAt'], isNotNull);
    final stats = decoded['stats'] as Map<String, Object?>;
    expect(stats['answerCount'], 24);
    final history = decoded['history'] as List<Object?>;
    expect(history, hasLength(1));
    final record = history.single as Map<String, Object?>;
    final result = record['result'] as Map<String, Object?>;
    expect(result['stageSummary'], contains('输出型题型'));
    expect(record['feedback'], 'useful');
    expect(content.content, isNot(contains('apiKey')));
    expect(content.content, isNot(contains('sk-secret-sentinel')));
    expect(content.content, isNot(contains('key_ref')));
  });

  test('没有学习记录 / 没有建议也能导出（空态不报错）', () {
    final stats = LearningStats.build(
      answers: const [],
      runs: const [],
      plans: const [],
      days: const ['2026-12-26'],
      generatedAt: DateTime(2026, 12, 26),
    );
    final content = buildAnalysisExport(
      bundle: AnalysisExportBundle(
        stats: stats,
        records: const [],
        exportedAt: DateTime(2026, 12, 26),
      ),
      format: AnalysisExportFormat.markdown,
    );
    expect(content.content, contains('还没有学习记录'));
    expect(content.content, contains('还没有生成过 AI 分析'));
  });
}
