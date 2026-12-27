/// 学习用时统计、AI 分析记录与本地记忆的仓储契约。
///
/// 与分析相关的表全部只写自己的数据：不碰 word_item 的 SM-2 字段、
/// 不改 review_log、不影响错词本与计划。
library;

import '../ai/ai_analysis.dart';
import '../ai/ai_memory.dart';
import '../export/analysis_export.dart';
import '../study/learning_stats.dart';

/// 一局结束时要落库的耗时摘要。
class StudyRunDraft {
  const StudyRunDraft({
    required this.id,
    required this.bookId,
    required this.mode,
    required this.day,
    required this.startedAt,
    required this.finishedAt,
    required this.activeMs,
    required this.answered,
    required this.correct,
  });

  /// 与 review_log.session_id 同一个 id：同一局重复提交只落一条（幂等）。
  final String id;
  final String bookId;
  final String mode;
  final String day;
  final DateTime startedAt;
  final DateTime finishedAt;

  /// 各题用时之和，不含中途退出/挂起时间。
  final int activeMs;
  final int answered;
  final int correct;
}

abstract interface class StudyRunRepository {
  /// 幂等写入：同一个 [StudyRunDraft.id] 重复调用不会多出一条。
  Future<void> record(StudyRunDraft draft);

  /// 最近的整局记录（倒序），供分析页展示「每局实际耗时」。
  Future<List<StudyRunSample>> recent({int limit = 20});
}

abstract interface class LearningStatsRepository {
  /// 一次查齐近 [windowDays] 天的作答、整局与计划进度。
  Future<LearningStats> load({required DateTime now, int windowDays = 14});
}

abstract interface class AiAnalysisRepository {
  /// 幂等命中：同一份统计与同一提示词版本已生成过就直接复用。
  Future<AiAnalysisRecord?> findByTrigger(String triggerKey);

  /// 写入并返回库里的记录；trigger_key 冲突时返回已存在的那条。
  Future<AiAnalysisRecord> insertIfAbsent(AiAnalysisRecord record);

  Future<List<AiAnalysisRecord>> history({int limit = 20});

  Future<void> setFeedback({
    required String id,
    required SuggestionFeedback feedback,
    required DateTime at,
  });
}

abstract interface class AiMemoryRepository {
  /// 未清除的记忆，按重要度/更新时间倒序。
  Future<List<AiMemoryItem>> list({int limit = 100});

  /// 幂等 upsert：同一 kind + memoryKey 只保留一条。
  /// 用户已清除过的 key 不会被重建（避免「清完又回来」）。
  Future<void> upsert(AiMemoryDraft draft);

  Future<void> delete(String id);

  Future<void> clearAll();
}

/// 分析导出结果：文件写到应用文档目录，交给系统「保存到…」。
class AnalysisExportOutcome {
  const AnalysisExportOutcome({
    required this.path,
    required this.fileName,
    required this.format,
  });

  final String path;
  final String fileName;
  final AnalysisExportFormat format;
}

abstract interface class AnalysisExportPort {
  Future<AnalysisExportOutcome> export({
    required AnalysisExportFormat format,
    required LearningStats stats,
    required List<AiAnalysisRecord> records,
    required DateTime exportedAt,
  });
}

/// 生成分析的端口：页面只依赖这个接口，测试可注入必然失败/成功的假实现。
abstract interface class AiAnalysisRunner {
  Future<AiAnalysisRecord> generate({LearningStats? stats});
}
