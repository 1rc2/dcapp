/// 分析导出：把本地统计与历史 AI 建议拼成 Markdown / JSON。
///
/// 纯函数，不碰文件系统；只输出统计与建议，永远不包含 API Key、
/// 安全存储引用或任何请求头（结构里根本没有这些字段）。
library;

import 'dart:convert';

import '../ai/ai_analysis.dart';
import '../study/learning_stats.dart';

enum AnalysisExportFormat {
  markdown('md', 'Markdown'),
  json('json', 'JSON');

  const AnalysisExportFormat(this.extension, this.label);

  final String extension;
  final String label;
}

class AnalysisExportBundle {
  const AnalysisExportBundle({
    required this.stats,
    required this.records,
    required this.exportedAt,
  });

  final LearningStats stats;
  final List<AiAnalysisRecord> records;
  final DateTime exportedAt;
}

class AnalysisExportContent {
  const AnalysisExportContent({
    required this.fileName,
    required this.content,
    required this.format,
  });

  final String fileName;
  final String content;
  final AnalysisExportFormat format;
}

String analysisExportFileName(
  AnalysisExportFormat format,
  DateTime exportedAt,
) {
  final stamp = exportedAt
      .toIso8601String()
      .split('.')
      .first
      .replaceAll(RegExp(r'[:T]'), '-');
  return '学习分析-$stamp.${format.extension}';
}

/// 统一入口：UI 只调这一个函数。
AnalysisExportContent buildAnalysisExport({
  required AnalysisExportBundle bundle,
  required AnalysisExportFormat format,
}) {
  final fileName = analysisExportFileName(format, bundle.exportedAt);
  return AnalysisExportContent(
    fileName: fileName,
    content: format == AnalysisExportFormat.json
        ? buildAnalysisJson(bundle)
        : buildAnalysisMarkdown(bundle),
    format: format,
  );
}

String buildAnalysisJson(AnalysisExportBundle bundle) {
  final stats = bundle.stats;
  final payload = <String, Object?>{
    'exportedAt': bundle.exportedAt.toIso8601String(),
    'windowDays': stats.windowDays,
    'generatedAt': stats.generatedAt.toIso8601String(),
    'stats': stats.toJson(),
    'history': [
      for (final record in bundle.records)
        {
          'createdAt': record.createdAt.toIso8601String(),
          'model': record.model,
          'promptVersion': record.promptVersion,
          'snapshot': record.snapshot.toJson(),
          'feedback': record.feedback?.dbValue,
          'result': record.result.toJson(),
        },
    ],
  };
  return const JsonEncoder.withIndent('  ').convert(payload);
}

String buildAnalysisMarkdown(AnalysisExportBundle bundle) {
  final stats = bundle.stats;
  final buffer = StringBuffer()
    ..writeln('# 学习分析报告')
    ..writeln()
    ..writeln('- 导出时间：${_dateTime(bundle.exportedAt)}')
    ..writeln('- 数据范围：近 ${stats.windowDays} 天，共 ${stats.answerCount} 次作答')
    ..writeln('- 说明：统计来自本机数据库；AI 建议仅发送聚合摘要，不含 API Key。')
    ..writeln()
    ..writeln('## 本地统计')
    ..writeln();

  if (!stats.hasData) {
    buffer.writeln('还没有学习记录。');
  } else {
    buffer
      ..writeln('| 指标 | 数值 |')
      ..writeln('| --- | --- |')
      ..writeln('| 正确率 | ${_percent(stats.accuracy)} |')
      ..writeln('| 平均每词用时 | ${_seconds(stats.pace.secondsPerWord)} |')
      ..writeln('| 每小时可过词数 | ${_number(stats.pace.wordsPerHour)} |')
      ..writeln('| 近 7 天学习时长 | ${_minutes(stats.recentActiveMs)} |')
      ..writeln('| 剩余词数 | ${stats.totalRemainingWords} |')
      ..writeln(
        '| 预计剩余天数 | ${stats.remainingDays == null ? '数据还不够' : '${stats.remainingDays} 天'} |',
      )
      ..writeln();

    if (stats.pace.insufficientReason != null) {
      buffer
        ..writeln('> ${stats.pace.insufficientReason}')
        ..writeln();
    }

    buffer
      ..writeln('### 题型表现')
      ..writeln()
      ..writeln('| 题型 | 作答 | 正确率 | 平均用时 |')
      ..writeln('| --- | --- | --- | --- |');
    for (final type in stats.types) {
      buffer.writeln(
        '| ${questionTypeLabel(type.type)} | ${type.answers} | '
        '${type.enoughSample ? _percent(type.accuracy) : '数据还不够'} | '
        '${type.enoughSample ? _seconds(type.avgSeconds) : '-'} |',
      );
    }
    buffer.writeln();

    buffer
      ..writeln('### 计划进度')
      ..writeln()
      ..writeln('| 词书 | 已学 / 总数 | 进度 | 剩余 | 按配额还需 |')
      ..writeln('| --- | --- | --- | --- | --- |');
    for (final plan in stats.plans) {
      buffer.writeln(
        '| ${plan.name} | ${plan.learned} / ${plan.total} | '
        '${(plan.progress * 100).round()}% | ${plan.remaining} | '
        '${plan.plannedDays == null ? '-' : '${plan.plannedDays} 天'} |',
      );
    }
    buffer.writeln();

    buffer
      ..writeln('### 近 7 天')
      ..writeln()
      ..writeln('| 学习日 | 作答 | 新词 | 正确率 | 用时 |')
      ..writeln('| --- | --- | --- | --- | --- |');
    for (final day in stats.days) {
      buffer.writeln(
        '| ${day.day} | ${day.answers} | ${day.newWords} | '
        '${day.accuracy == null ? '-' : _percent(day.accuracy)} | '
        '${_minutes(day.activeMs)}${day.durationEstimated ? '（按逐题用时估算）' : ''} |',
      );
    }
    buffer.writeln();
  }

  if (bundle.records.isEmpty) {
    buffer
      ..writeln('## AI 建议')
      ..writeln()
      ..writeln('还没有生成过 AI 分析。');
  } else {
    buffer
      ..writeln('## AI 建议（共 ${bundle.records.length} 条，按时间倒序）')
      ..writeln();
    for (final record in bundle.records) {
      buffer
        ..writeln('### ${_dateTime(record.createdAt)} · ${record.model}')
        ..writeln()
        ..writeln('- 用户反馈：${record.feedback?.label ?? '未反馈'}')
        ..writeln('- 近期状态：${record.result.recentStatus.isEmpty ? '-' : record.result.recentStatus}')
        ..writeln('- 阶段小结：${record.result.stageSummary.isEmpty ? '-' : record.result.stageSummary}');
      if (record.result.weakWords.isNotEmpty) {
        buffer.writeln(
          '- 薄弱单词：${record.result.weakWords.map((word) => word.reason == null ? word.word : '${word.word}（${word.reason}）').join('、')}',
        );
      }
      if (record.result.weakTypes.isNotEmpty) {
        buffer.writeln(
          '- 薄弱题型：${record.result.weakTypes.map((type) => type.reason == null ? type.type : '${type.type}（${type.reason}）').join('、')}',
        );
      }
      if (record.result.pacing.dailyNewWords != null ||
          record.result.pacing.timeAdvice != null) {
        buffer.writeln(
          '- 节奏建议：${[
            if (record.result.pacing.dailyNewWords != null)
              '每天 ${record.result.pacing.dailyNewWords} 个新词',
            if (record.result.pacing.timeAdvice != null)
              record.result.pacing.timeAdvice!,
            if (record.result.pacing.reason != null)
              record.result.pacing.reason!,
          ].join('；')}',
        );
      }
      if (record.result.actions.isNotEmpty) {
        buffer.writeln('- 下一步：${record.result.actions.join('；')}');
      }
      buffer.writeln();
    }
  }

  return buffer.toString();
}

String _dateTime(DateTime value) {
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.year}-${two(value.month)}-${two(value.day)} '
      '${two(value.hour)}:${two(value.minute)}';
}

String _percent(double? value) =>
    value == null ? '-' : '${(value * 100).round()}%';

String _seconds(double? value) =>
    value == null ? '数据还不够' : '${value.toStringAsFixed(1)} 秒';

String _number(double? value) =>
    value == null ? '数据还不够' : value.toStringAsFixed(0);

String _minutes(int ms) {
  if (ms <= 0) return '0 分钟';
  final minutes = ms / 60000;
  if (minutes < 1) return '${(ms / 1000).round()} 秒';
  return '${minutes.toStringAsFixed(1)} 分钟';
}
