/// AI 学习分析的领域模型：结构化建议、生成时快照、用户反馈与改善对比。
///
/// 大模型返回的 JSON 一律先过这里收窄：字段缺失给默认值、长度截断、
/// 列表限条数，坏数据不会把整页 UI 拖崩，也不会把超长文本写进本地库。
library;

import '../study/learning_stats.dart';

enum SuggestionFeedback {
  useful('useful', '有用'),
  useless('useless', '没用'),
  ignored('ignored', '已忽略');

  const SuggestionFeedback(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static SuggestionFeedback? fromDb(String? value) {
    for (final feedback in SuggestionFeedback.values) {
      if (feedback.dbValue == value) return feedback;
    }
    return null;
  }
}

class AiWeakWord {
  const AiWeakWord({required this.word, this.reason});

  final String word;
  final String? reason;

  Map<String, Object?> toJson() => {'word': word, 'reason': reason};
}

class AiWeakType {
  const AiWeakType({required this.type, this.reason, this.accuracy});

  final String type;
  final String? reason;
  final double? accuracy;

  Map<String, Object?> toJson() => {
    'type': type,
    'reason': reason,
    'accuracy': accuracy,
  };
}

class AiPacingAdvice {
  const AiPacingAdvice({
    required this.dailyNewWords,
    this.timeAdvice,
    this.reason,
  });

  final int? dailyNewWords;
  final String? timeAdvice;
  final String? reason;

  Map<String, Object?> toJson() => {
    'dailyNewWords': dailyNewWords,
    'timeAdvice': timeAdvice,
    'reason': reason,
  };
}

/// AI 诊断结果：近期状态、薄弱词/题型、节奏建议、阶段小结、下一步动作。
class AiAnalysisResult {
  const AiAnalysisResult({
    required this.recentStatus,
    required this.weakWords,
    required this.weakTypes,
    required this.pacing,
    required this.stageSummary,
    required this.actions,
  });

  final String recentStatus;
  final List<AiWeakWord> weakWords;
  final List<AiWeakType> weakTypes;
  final AiPacingAdvice pacing;
  final String stageSummary;
  final List<String> actions;

  bool get hasContent =>
      recentStatus.isNotEmpty ||
      weakWords.isNotEmpty ||
      weakTypes.isNotEmpty ||
      stageSummary.isNotEmpty ||
      actions.isNotEmpty;

  Map<String, Object?> toJson() => {
    'recentStatus': recentStatus,
    'weakWords': [for (final word in weakWords) word.toJson()],
    'weakTypes': [for (final type in weakTypes) type.toJson()],
    'pacing': pacing.toJson(),
    'stageSummary': stageSummary,
    'actions': actions,
  };

  /// 容错解析：兼容 snake_case / camelCase，缺字段不抛异常。
  factory AiAnalysisResult.fromJson(Map<Object?, Object?> json) {
    final weakWords = <AiWeakWord>[];
    for (final raw in _list(json['weak_words'] ?? json['weakWords'])) {
      if (raw is Map) {
        final word = _text(raw['word'] ?? raw['term'], 40);
        if (word.isEmpty) continue;
        weakWords.add(
          AiWeakWord(word: word, reason: _optional(raw['reason'], 80)),
        );
      } else {
        final word = _text(raw, 40);
        if (word.isNotEmpty) weakWords.add(AiWeakWord(word: word));
      }
      if (weakWords.length >= 6) break;
    }

    final weakTypes = <AiWeakType>[];
    for (final raw in _list(json['weak_types'] ?? json['weakTypes'])) {
      if (raw is Map) {
        final type = _text(raw['type'] ?? raw['name'], 30);
        if (type.isEmpty) continue;
        weakTypes.add(
          AiWeakType(
            type: type,
            reason: _optional(raw['reason'], 80),
            accuracy: _ratio(raw['accuracy']),
          ),
        );
      } else {
        final type = _text(raw, 30);
        if (type.isNotEmpty) weakTypes.add(AiWeakType(type: type));
      }
      if (weakTypes.length >= 5) break;
    }

    final pacingRaw = json['pacing'];
    final pacing = pacingRaw is Map
        ? AiPacingAdvice(
            dailyNewWords: _positiveInt(
              pacingRaw['daily_new_words'] ?? pacingRaw['dailyNewWords'],
            ),
            timeAdvice: _optional(
              pacingRaw['time_advice'] ?? pacingRaw['timeAdvice'],
              120,
            ),
            reason: _optional(pacingRaw['reason'], 120),
          )
        : const AiPacingAdvice(dailyNewWords: null);

    final actions = <String>[];
    for (final raw in _list(json['next_actions'] ?? json['actions'])) {
      final action = _text(raw, 100);
      if (action.isNotEmpty) actions.add(action);
      if (actions.length >= 5) break;
    }

    return AiAnalysisResult(
      recentStatus: _text(
        json['recent_status'] ?? json['recentStatus'] ?? json['status'],
        300,
      ),
      weakWords: weakWords,
      weakTypes: weakTypes,
      pacing: pacing,
      stageSummary: _text(
        json['stage_summary'] ?? json['stageSummary'] ?? json['summary'],
        300,
      ),
      actions: actions,
    );
  }

  static List<Object?> _list(Object? value) =>
      value is List ? value : const <Object?>[];

  static String _text(Object? value, int maxLength) {
    final text = (value ?? '').toString().trim();
    if (text.isEmpty) return '';
    return text.length > maxLength ? text.substring(0, maxLength) : text;
  }

  static String? _optional(Object? value, int maxLength) {
    final text = _text(value, maxLength);
    return text.isEmpty ? null : text;
  }

  static int? _positiveInt(Object? value) {
    final parsed = value is num ? value.round() : int.tryParse('${value ?? ''}');
    if (parsed == null || parsed <= 0) return null;
    return parsed > 200 ? 200 : parsed;
  }

  static double? _ratio(Object? value) {
    final parsed = value is num ? value.toDouble() : double.tryParse('${value ?? ''}');
    if (parsed == null) return null;
    final normalized = parsed > 1 ? parsed / 100 : parsed;
    if (normalized < 0 || normalized > 1) return null;
    return normalized;
  }
}

/// 生成建议时的本地统计快照：只存判断改善所需的最少字段。
class AiAnalysisSnapshot {
  const AiAnalysisSnapshot({
    required this.day,
    required this.answerCount,
    required this.correctCount,
    required this.totalDurationMs,
    this.recentNewPerDay,
    this.weakType,
  });

  final String day;
  final int answerCount;
  final int correctCount;
  final int totalDurationMs;
  final double? recentNewPerDay;
  final String? weakType;

  double? get accuracy =>
      answerCount == 0 ? null : correctCount / answerCount;

  double? get secondsPerWord {
    if (answerCount == 0 || totalDurationMs <= 0) return null;
    return (totalDurationMs / 1000) / answerCount;
  }

  Map<String, Object?> toJson() => {
    'day': day,
    'answerCount': answerCount,
    'correctCount': correctCount,
    'totalDurationMs': totalDurationMs,
    'recentNewPerDay': recentNewPerDay,
    'weakType': weakType,
  };

  factory AiAnalysisSnapshot.fromJson(Map<Object?, Object?> json) {
    return AiAnalysisSnapshot(
      day: (json['day'] ?? '').toString(),
      answerCount: _int(json['answerCount']),
      correctCount: _int(json['correctCount']),
      totalDurationMs: _int(json['totalDurationMs']),
      recentNewPerDay: (json['recentNewPerDay'] as num?)?.toDouble(),
      weakType: json['weakType']?.toString(),
    );
  }

  static int _int(Object? value) =>
      value is num ? value.round() : int.tryParse('${value ?? ''}') ?? 0;

  /// 从实时统计生成快照；与 [LearningStats.fingerprint] 配合做幂等键。
  factory AiAnalysisSnapshot.fromStats(LearningStats stats, {String? day}) {
    final weakest = stats.types
        .where((type) => type.enoughSample)
        .fold<QuestionTypeStat?>(
          null,
          (worst, type) => worst == null || type.accuracy < worst.accuracy
              ? type
              : worst,
        );
    return AiAnalysisSnapshot(
      day: day ?? (stats.days.isEmpty ? '' : stats.days.last.day),
      answerCount: stats.answerCount,
      correctCount: stats.correctCount,
      totalDurationMs: stats.totalDurationMs,
      recentNewPerDay: stats.pace.recentNewPerDay,
      weakType: weakest?.type,
    );
  }
}

class AiAnalysisRecord {
  const AiAnalysisRecord({
    required this.id,
    required this.createdAt,
    required this.triggerKey,
    required this.promptVersion,
    required this.model,
    required this.snapshot,
    required this.result,
    this.feedback,
    this.feedbackAt,
  });

  final String id;
  final DateTime createdAt;

  /// 幂等键：同一份统计 + 同一提示词版本 + 同一模型只生成一次。
  final String triggerKey;
  final int promptVersion;
  final String model;
  final AiAnalysisSnapshot snapshot;
  final AiAnalysisResult result;
  final SuggestionFeedback? feedback;
  final DateTime? feedbackAt;

  AiAnalysisRecord copyWithFeedback(
    SuggestionFeedback value,
    DateTime at,
  ) => AiAnalysisRecord(
    id: id,
    createdAt: createdAt,
    triggerKey: triggerKey,
    promptVersion: promptVersion,
    model: model,
    snapshot: snapshot,
    result: result,
    feedback: value,
    feedbackAt: at,
  );
}

/// 历史建议与当前统计的改善对比：让用户看到「上次说的有没有改善」。
class AnalysisComparison {
  const AnalysisComparison({
    this.accuracyDelta,
    this.secondsPerWordDelta,
    this.feedback,
  });

  final double? accuracyDelta;

  /// 正数表示现在每题更慢了。
  final double? secondsPerWordDelta;
  final SuggestionFeedback? feedback;

  bool get hasAny => accuracyDelta != null || secondsPerWordDelta != null;

  String? get accuracyLabel {
    final delta = accuracyDelta;
    if (delta == null) return null;
    final points = (delta * 100).round();
    if (points == 0) return '正确率与这次分析时持平';
    return points > 0
        ? '正确率较这次分析时提高 $points%'
        : '正确率较这次分析时下降 ${points.abs()}%';
  }

  String? get paceLabel {
    final delta = secondsPerWordDelta;
    if (delta == null) return null;
    if (delta.abs() < 0.05) return '每词用时与那次持平';
    final seconds = delta.abs().toStringAsFixed(1);
    return delta < 0
        ? '每词用时比那次快 $seconds 秒'
        : '每词用时比那次慢 $seconds 秒';
  }

  static AnalysisComparison between(
    AiAnalysisRecord record,
    LearningStats current,
  ) {
    final before = record.snapshot;
    final accuracyBefore = before.accuracy;
    final accuracyNow = current.accuracy;
    final secondsBefore = before.secondsPerWord;
    final secondsNow = current.pace.secondsPerWord;
    return AnalysisComparison(
      accuracyDelta: accuracyBefore == null || accuracyNow == null
          ? null
          : accuracyNow - accuracyBefore,
      secondsPerWordDelta: secondsBefore == null || secondsNow == null
          ? null
          : secondsNow - secondsBefore,
      feedback: record.feedback,
    );
  }
}
