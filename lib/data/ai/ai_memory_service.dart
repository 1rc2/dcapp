import '../../core/clock.dart';
import '../../domain/ai/ai_analysis.dart';
import '../../domain/ai/ai_memory.dart';
import '../../domain/repositories/analysis_repositories.dart';
import '../../domain/settings/learning_preferences.dart';
import '../../domain/study/learning_stats.dart';

/// 本地记忆的维护与摘要生成。
///
/// 记忆只保存结构化事实，按 kind + key 幂等更新；每次调用 AI 前只取
/// [MemoryDigestBuilder] 产出的有界摘要，绝不上传完整对话或词书原文。
class AiMemoryService {
  AiMemoryService({
    required AiMemoryRepository repository,
    required LearningStatsRepository statsRepository,
    required LearningPreferencesRepository preferencesRepository,
    Clock clock = const SystemClock(),
  }) : _repository = repository,
       _statsRepository = statsRepository,
       _preferences = preferencesRepository,
       _clock = clock;

  final AiMemoryRepository _repository;
  final LearningStatsRepository _statsRepository;
  final LearningPreferencesRepository _preferences;
  final Clock _clock;

  static const int weightFeedback = 100;
  static const int weightPreference = 90;
  static const int weightSuggestion = 80;
  static const int weightDaily = 70;
  static const int weightWeakType = 60;
  static const int weightWeakWord = 50;

  /// 从当前统计重建「近日学习 / 薄弱项 / 学习偏好」三类派生记忆。
  Future<void> refresh(LearningStats stats) async {
    final prefs = await _preferences.load();
    await _repository.upsert(
      AiMemoryDraft(
        kind: AiMemoryKind.preference,
        memoryKey: 'pref:current',
        title: '学习偏好',
        content: _preferenceSummary(prefs, stats),
        weight: weightPreference,
        source: 'local_stats',
      ),
    );

    for (final day in stats.days.where((day) => day.answers > 0)) {
      await _repository.upsert(
        AiMemoryDraft(
          kind: AiMemoryKind.dailySummary,
          memoryKey: 'daily:${day.day}',
          title: '${day.day.substring(5)} 学习',
          content:
              '${day.answers} 次作答，新词 ${day.newWords} 个，'
              '正确率 ${day.accuracy == null ? '-' : '${(day.accuracy! * 100).round()}%'}，'
              '用时 ${_minutes(day.activeMs)}',
          weight: weightDaily,
          source: 'local_stats',
        ),
      );
    }

    final weakTypes = stats.types
        .where((type) => type.enoughSample && type.accuracy < 0.85)
        .toList(growable: false)
      ..sort((a, b) => a.accuracy.compareTo(b.accuracy));
    for (final type in weakTypes.take(3)) {
      await _repository.upsert(
        AiMemoryDraft(
          kind: AiMemoryKind.weakType,
          memoryKey: 'type:${type.type}',
          title: questionTypeLabel(type.type),
          content:
              '正确率 ${(type.accuracy * 100).round()}%，'
              '平均 ${type.avgSeconds?.toStringAsFixed(1) ?? '-'} 秒（${type.answers} 次作答）',
          weight: weightWeakType,
          source: 'local_stats',
        ),
      );
    }

    final wrongWords = stats.words
        .where((word) => word.wrongAnswers > 0)
        .take(5)
        .toList(growable: false);
    for (final word in wrongWords) {
      await _repository.upsert(
        AiMemoryDraft(
          kind: AiMemoryKind.weakWord,
          memoryKey: 'word:${word.wordItemId}',
          title: word.word,
          content:
              '错误 ${word.wrongAnswers} 次 / 共 ${word.answers} 次，'
              '累计用时 ${word.seconds.toStringAsFixed(0)} 秒',
          weight: weightWeakWord,
          source: 'local_stats',
        ),
      );
    }
  }

  /// AI 生成建议成功后的结构化沉淀（同一条分析只写一次）。
  Future<void> recordSuggestion(AiAnalysisRecord record) async {
    final summary = record.result.stageSummary.isNotEmpty
        ? record.result.stageSummary
        : record.result.recentStatus;
    await _repository.upsert(
      AiMemoryDraft(
        kind: AiMemoryKind.suggestion,
        memoryKey: 'suggestion:${record.id}',
        title: '${_date(record.createdAt)} 建议',
        content: summary.isEmpty ? '已生成学习分析建议。' : summary,
        weight: weightSuggestion,
        source: 'ai_analysis',
      ),
    );
  }

  /// 用户对建议的反馈也进记忆：下次分析能看到「上次说的有没有被采纳」。
  Future<void> recordFeedback(AiAnalysisRecord record) async {
    final feedback = record.feedback;
    if (feedback == null) return;
    await _repository.upsert(
      AiMemoryDraft(
        kind: AiMemoryKind.feedback,
        memoryKey: 'feedback:${record.id}',
        title: '建议反馈',
        content: '对 ${_date(record.createdAt)} 建议的反馈：${feedback.label}',
        weight: weightFeedback,
        source: 'user_feedback',
      ),
    );
  }

  /// 有界摘要：先按当前统计刷新，再截断到 [maxChars]。失败时返回空串，
  /// 让调用方继续原流程（没有记忆也不能阻塞 AI 或本地统计）。
  Future<String> digest({int maxChars = MemoryDigestBuilder.defaultMaxChars}) async {
    try {
      final stats = await _statsRepository.load(now: _clock.now());
      await refresh(stats);
      final items = await _repository.list();
      return MemoryDigestBuilder.build(items, maxChars: maxChars).text;
    } on Object {
      return '';
    }
  }

  String _preferenceSummary(
    LearningPreferences prefs,
    LearningStats stats,
  ) {
    final dailyNewLimit = stats.plans.fold<int>(
      0,
      (sum, plan) => sum + plan.dailyNewLimit,
    );
    final types = <String>[
      if (prefs.en2def) '单词选释义',
      if (prefs.def2en) '释义选单词',
      if (prefs.listen2def && prefs.audioQuestions) '听音选释义',
      if (prefs.spell) '拼写',
      if (prefs.listenSpell) '听音拼写',
      if (prefs.cloze) '例句填空',
      if (prefs.sentenceMaking) '造句',
      if (prefs.translation) '中译英',
      '判断词义',
    ];
    return '每日新词合计 $dailyNewLimit 个；题型：${types.join('、')}；'
        '选项 ${prefs.optionCount} 个；词序：${prefs.wordOrder.label}';
  }

  static String _minutes(int ms) {
    if (ms <= 0) return '0 分钟';
    final value = ms / 60000;
    return value < 1
        ? '${(ms / 1000).round()} 秒'
        : '${value.toStringAsFixed(1)} 分钟';
  }

  static String _date(DateTime value) {
    String two(int number) => number.toString().padLeft(2, '0');
    return '${value.month}-${two(value.day)}';
  }
}
