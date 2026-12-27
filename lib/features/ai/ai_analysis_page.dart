import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/ai_providers.dart';
import '../../app/di/providers.dart';
import '../../domain/ai/ai_analysis.dart';
import '../../domain/ai/ai_availability.dart';
import '../../domain/ai/ai_failure.dart';
import '../../domain/export/analysis_export.dart';
import '../../domain/study/learning_stats.dart';
import '../../platform/files/export_saver.dart';
import '../common/status_views.dart';

/// AI 分析页：上半屏是本地统计（不依赖 AI），下半屏是 AI 诊断与建议。
///
/// 没有 API Key 时页面照常可用，AI 区块只显示「未配置」和配置入口；
/// AI 失败不影响本地统计，建议区给出原因与重试。
class AiAnalysisPage extends ConsumerStatefulWidget {
  const AiAnalysisPage({super.key});

  @override
  ConsumerState<AiAnalysisPage> createState() => _AiAnalysisPageState();
}

class _AiAnalysisPageState extends ConsumerState<AiAnalysisPage> {
  bool _generating = false;
  bool _exporting = false;
  String? _aiError;
  Object? _aiErrorDetails;

  Future<void> _generate() async {
    if (_generating) return;
    setState(() {
      _generating = true;
      _aiError = null;
      _aiErrorDetails = null;
    });
    try {
      await ref.read(aiAnalysisServiceProvider).generate();
      ref.invalidate(aiAnalysisHistoryProvider);
      ref.invalidate(aiMemoryItemsProvider);
      ref.invalidate(aiMemoryDigestProvider);
      if (mounted) showToast(context, '已生成分析，可在下方查看历史。');
    } on AiCallException catch (error) {
      if (!mounted) return;
      setState(() {
        _aiError = '生成失败：${error.message}';
        _aiErrorDetails = error.rawBody;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _aiError = '生成失败：$error';
        _aiErrorDetails = error;
      });
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  Future<void> _setFeedback(AiAnalysisRecord record, SuggestionFeedback value) async {
    final at = ref.read(clockProvider).now();
    await ref.read(aiAnalysisRepositoryProvider).setFeedback(
      id: record.id,
      feedback: value,
      at: at,
    );
    await ref.read(aiMemoryServiceProvider).recordFeedback(
      record.copyWithFeedback(value, at),
    );
    ref.invalidate(aiAnalysisHistoryProvider);
    ref.invalidate(aiMemoryItemsProvider);
    ref.invalidate(aiMemoryDigestProvider);
    if (mounted) showToast(context, '已记录反馈：${value.label}');
  }

  Future<void> _export() async {
    if (_exporting) return;
    final format = await showModalBottomSheet<AnalysisExportFormat>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('导出分析', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                '导出内容包括本地统计与历史 AI 建议；不含 API Key，也不含完整对话。',
                style: TextStyle(fontSize: 12),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('Markdown（.md）'),
              subtitle: const Text('适合直接看，或发给团队做优化参考。'),
              onTap: () => Navigator.pop(sheetContext, AnalysisExportFormat.markdown),
            ),
            ListTile(
              leading: const Icon(Icons.data_object),
              title: const Text('JSON（.json）'),
              subtitle: const Text('结构完整，适合再做数据处理。'),
              onTap: () => Navigator.pop(sheetContext, AnalysisExportFormat.json),
            ),
          ],
        ),
      ),
    );
    if (format == null || !mounted) return;
    setState(() => _exporting = true);
    try {
      final stats = ref.read(learningStatsProvider).value ??
          await ref.read(learningStatsRepositoryProvider).load(
            now: ref.read(clockProvider).now(),
          );
      final records = ref.read(aiAnalysisHistoryProvider).value ??
          await ref.read(aiAnalysisRepositoryProvider).history();
      final outcome = await ref.read(analysisExportPortProvider).export(
        format: format,
        stats: stats,
        records: records,
        exportedAt: ref.read(clockProvider).now(),
      );
      final saved = await saveExportFile(
        sourcePath: outcome.path,
        fileName: outcome.fileName,
      );
      if (!mounted) return;
      showToast(
        context,
        saved ? '已保存「${outcome.fileName}」' : '已取消保存，可以再导出一次。',
      );
    } on Object catch (error) {
      if (mounted) showToast(context, '导出失败：$error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stats = ref.watch(learningStatsProvider);
    final availability = ref.watch(aiAvailabilityProvider);
    final history = ref.watch(aiAnalysisHistoryProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 分析'),
        actions: [
          IconButton(
            key: const ValueKey('analysis-memory-entry'),
            tooltip: '本地记忆',
            onPressed: () => context.push('/ai/memory'),
            icon: const Icon(Icons.psychology_outlined),
          ),
          IconButton(
            key: const ValueKey('analysis-export'),
            tooltip: '导出分析',
            onPressed: _exporting ? null : _export,
            icon: _exporting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.ios_share),
          ),
        ],
      ),
      body: stats.when(
        loading: () => const ListSkeleton(count: 3),
        error: (error, stack) => ErrorBlock(
          message: '学习统计读取失败。',
          details: error,
          onRetry: () => ref.invalidate(learningStatsProvider),
        ),
        data: (data) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            _LocalStatsSection(stats: data),
            const SizedBox(height: 8),
            const Divider(),
            _AiSection(
              stats: data,
              availability: availability,
              history: history,
              generating: _generating,
              error: _aiError,
              errorDetails: _aiErrorDetails,
              onGenerate: _generate,
              onFeedback: _setFeedback,
              onOpenConfig: () async {
                await context.push('/settings/ai');
                ref.invalidate(aiAvailabilityProvider);
              },
            ),
            const SizedBox(height: 16),
            Text(
              '统计与记忆只保存在本机；调用 AI 时只发送压缩后的摘要，'
              '不发送 API Key、完整对话或词书原文。',
              style: TextStyle(
                fontSize: 11,
                height: 1.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LocalStatsSection extends StatelessWidget {
  const _LocalStatsSection({required this.stats});

  final LearningStats stats;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!stats.hasData) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('还没有学习记录', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text(
                '背完第一局，这里就会有真实用时、题型表现和计划进度。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => context.go('/plan'),
                child: const Text('开始学习'),
              ),
            ],
          ),
        ),
      );
    }

    final pace = stats.pace;
    final taskMinutes = pace.minutesFor(stats.dailyTaskWords);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('本地统计（不依赖 AI）'),
        Text(
          '近 ${stats.windowDays} 天 ${stats.answerCount} 次作答 · '
          '累计 ${_duration(stats.recentActiveMs)}（近 7 天）',
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 2.05,
          children: [
            _MetricCard(
              label: '每词平均',
              value: pace.enoughForPace
                  ? '${pace.secondsPerWord!.toStringAsFixed(1)} 秒'
                  : '数据还不够',
            ),
            _MetricCard(
              label: '每小时可过',
              value: pace.enoughForPace
                  ? '${pace.wordsPerHour!.toStringAsFixed(0)} 词'
                  : '数据还不够',
            ),
            _MetricCard(
              label: '每日任务预计',
              value: taskMinutes == null ? '数据还不够' : '$taskMinutes 分钟',
            ),
            _MetricCard(
              label: '计划还需',
              value: stats.remainingDays == null
                  ? '数据还不够'
                  : '${stats.remainingDays} 天',
            ),
          ],
        ),
        if (pace.insufficientReason != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: NoticeBar(
              message: pace.insufficientReason!,
              severity: NoticeSeverity.info,
            ),
          ),
        const SizedBox(height: 8),
        _PlansCard(plans: stats.plans),
        const SizedBox(height: 8),
        _TypesCard(types: stats.types),
        const SizedBox(height: 8),
        _DaysCard(days: stats.days),
        if (stats.runs.isNotEmpty) ...[
          const SizedBox(height: 8),
          _RunsCard(runs: stats.runs),
        ],
        if (stats.words.isNotEmpty) ...[
          const SizedBox(height: 8),
          _WordsCard(words: stats.words),
        ],
      ],
    );
  }
}

class _AiSection extends StatelessWidget {
  const _AiSection({
    required this.stats,
    required this.availability,
    required this.history,
    required this.generating,
    required this.error,
    required this.errorDetails,
    required this.onGenerate,
    required this.onFeedback,
    required this.onOpenConfig,
  });

  final LearningStats stats;
  final AsyncValue<AiAvailability> availability;
  final AsyncValue<List<AiAnalysisRecord>> history;
  final bool generating;
  final String? error;
  final Object? errorDetails;
  final Future<void> Function() onGenerate;
  final Future<void> Function(AiAnalysisRecord, SuggestionFeedback) onFeedback;
  final Future<void> Function() onOpenConfig;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle('AI 诊断与建议'),
        availability.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(16),
            child: LinearProgressIndicator(),
          ),
          error: (failure, stack) => ErrorBlock(
            message: 'AI 配置读取失败：$failure',
            details: failure,
          ),
          data: (value) {
            if (!value.ready) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  NoticeBar(
                    key: const ValueKey('analysis-ai-not-configured'),
                    message: '${value.headline}：${value.missingReason}'
                        '本地统计不受影响，配置后即可生成诊断与建议。',
                    severity: value.needsReentry
                        ? NoticeSeverity.warning
                        : NoticeSeverity.info,
                    actionLabel: value.actionLabel,
                    onAction: onOpenConfig,
                  ),
                  // 没 Key 也可以回看历史建议：它只存在本地，不依赖当前配置。
                  _historyWidget(context),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (generating) ...[
                  const LinearProgressIndicator(),
                  const SizedBox(height: 6),
                  Text(
                    '正在分析本地统计…',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 10),
                ],
                if (error != null)
                  ErrorBlock(
                    key: const ValueKey('analysis-ai-error'),
                    message: error!,
                    details: errorDetails,
                    onRetry: () {
                      onGenerate();
                    },
                  ),
                FilledButton.icon(
                  key: const ValueKey('analysis-generate'),
                  onPressed: generating || !stats.hasData ? null : onGenerate,
                  icon: const Icon(Icons.auto_awesome),
                  label: Text(stats.hasData ? '生成分析' : '先学几个词再来'),
                ),
                const SizedBox(height: 6),
                Text(
                  '同一份统计只生成一次建议；数据变化后可以再生成一条。',
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                _historyWidget(context),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _historyWidget(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return history.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: LinearProgressIndicator(),
      ),
      error: (failure, stack) => ErrorBlock(
        message: '历史建议读取失败。',
        details: failure,
      ),
      data: (records) {
        if (records.isEmpty) {
          return Text(
            '还没有 AI 建议。生成后会按时间留在这里，方便回看。',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          );
        }
        final latest = records.first;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _AnalysisCard(
              record: latest,
              comparison: AnalysisComparison.between(latest, stats),
              onFeedback: (value) => onFeedback(latest, value),
            ),
            if (records.length > 1) ...[
              const SizedBox(height: 8),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  '历史建议（${records.length - 1}）',
                  style: const TextStyle(fontSize: 13),
                ),
                children: [
                  for (final record in records.skip(1))
                    _HistoryTile(record: record, stats: stats),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

class _AnalysisCard extends StatelessWidget {
  const _AnalysisCard({
    required this.record,
    required this.comparison,
    required this.onFeedback,
  });

  final AiAnalysisRecord record;
  final AnalysisComparison comparison;
  final Future<void> Function(SuggestionFeedback) onFeedback;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final result = record.result;
    return Card(
      key: const ValueKey('analysis-latest'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${_dateTime(record.createdAt)} · ${record.model}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (record.feedback != null)
                  Chip(
                    label: Text('已反馈：${record.feedback!.label}'),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            if (comparison.hasAny) ...[
              const SizedBox(height: 6),
              Text(
                [
                  if (comparison.accuracyLabel != null) comparison.accuracyLabel!,
                  if (comparison.paceLabel != null) comparison.paceLabel!,
                ].join('；'),
                style: TextStyle(fontSize: 12, color: scheme.primary),
              ),
            ],
            if (result.recentStatus.isNotEmpty) ...[
              const SizedBox(height: 10),
              _LabeledText(label: '近期状态', text: result.recentStatus),
            ],
            if (result.weakWords.isNotEmpty) ...[
              const SizedBox(height: 8),
              _LabeledText(
                label: '薄弱单词',
                text: result.weakWords
                    .map((word) => word.reason == null
                        ? word.word
                        : '${word.word}（${word.reason}）')
                    .join('、'),
              ),
            ],
            if (result.weakTypes.isNotEmpty) ...[
              const SizedBox(height: 8),
              _LabeledText(
                label: '薄弱题型',
                text: result.weakTypes
                    .map((type) => type.reason == null
                        ? type.type
                        : '${type.type}（${type.reason}）')
                    .join('、'),
              ),
            ],
            if (result.pacing.dailyNewWords != null ||
                result.pacing.timeAdvice != null) ...[
              const SizedBox(height: 8),
              _LabeledText(
                label: '节奏建议',
                text: [
                  if (result.pacing.dailyNewWords != null)
                    '每天 ${result.pacing.dailyNewWords} 个新词',
                  if (result.pacing.timeAdvice != null) result.pacing.timeAdvice!,
                  if (result.pacing.reason != null) result.pacing.reason!,
                ].join('；'),
              ),
            ],
            if (result.stageSummary.isNotEmpty) ...[
              const SizedBox(height: 8),
              _LabeledText(label: '阶段小结', text: result.stageSummary),
            ],
            if (result.actions.isNotEmpty) ...[
              const SizedBox(height: 8),
              _LabeledText(label: '下一步', text: result.actions.join('；')),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              children: [
                for (final value in SuggestionFeedback.values)
                  OutlinedButton(
                    key: ValueKey('analysis-feedback-${value.dbValue}'),
                    onPressed: () => onFeedback(value),
                    child: Text(value.label),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.record, required this.stats});

  final AiAnalysisRecord record;
  final LearningStats stats;

  @override
  Widget build(BuildContext context) {
    final summary = record.result.stageSummary.isNotEmpty
        ? record.result.stageSummary
        : record.result.recentStatus;
    final comparison = AnalysisComparison.between(record, stats);
    final trend = [
      if (comparison.accuracyLabel != null) comparison.accuracyLabel!,
      if (comparison.paceLabel != null) comparison.paceLabel!,
    ].join('；');
    return ListTile(
      dense: true,
      title: Text(_dateTime(record.createdAt)),
      subtitle: Text(
        [
          if (summary.isNotEmpty) summary,
          if (trend.isNotEmpty) trend,
        ].join('\n'),
        maxLines: 4,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Text(record.feedback?.label ?? ''),
    );
  }
}

class _PlansCard extends StatelessWidget {
  const _PlansCard({required this.plans});

  final List<BookPlanProgress> plans;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('计划完成进度', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            if (plans.isEmpty)
              Text(
                '还没有加入计划的词书。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            for (final plan in plans) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      plan.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  Text(
                    '${plan.learned}/${plan.total} · ${(plan.progress * 100).round()}%',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              LinearProgressIndicator(value: plan.progress, minHeight: 5),
              const SizedBox(height: 2),
              Text(
                '剩余 ${plan.remaining} 词 · '
                '${plan.plannedDays == null ? '每日新词为 0，只复习' : '按配额还需 ${plan.plannedDays} 天'}',
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TypesCard extends StatelessWidget {
  const _TypesCard({required this.types});

  final List<QuestionTypeStat> types;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('题型平均用时与正确率', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            if (types.isEmpty)
              Text(
                '还没有作答记录。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            for (final type in types)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        questionTypeLabel(type.type),
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    Text(
                      type.enoughSample
                          ? '${type.answers} 次 · ${(type.accuracy * 100).round()}% · ${type.avgSeconds!.toStringAsFixed(1)} 秒'
                          : '${type.answers} 次 · ${type.sampleLabel}',
                      style: TextStyle(
                        fontSize: 12,
                        color: type.enoughSample
                            ? scheme.onSurface
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _DaysCard extends StatelessWidget {
  const _DaysCard({required this.days});

  final List<DailyStudyStat> days;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxAnswers = days.fold<int>(
      1,
      (max, day) => day.answers > max ? day.answers : max,
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('每日学习时长', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(
              '整局用时优先；没有整局记录的旧数据按逐题用时估算（偏小）。',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 110,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final day in days)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Text(
                              '${day.newWords}',
                              style: const TextStyle(fontSize: 9),
                            ),
                            const SizedBox(height: 2),
                            Expanded(
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                child: Container(
                                  height: (64 * day.answers / maxAnswers)
                                      .clamp(2, 64)
                                      .toDouble(),
                                  width: 18,
                                  decoration: BoxDecoration(
                                    color: scheme.primary.withValues(
                                      alpha: day.answers == 0 ? 0.15 : 0.45,
                                    ),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              day.day.substring(5),
                              style: const TextStyle(fontSize: 9),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            for (final day in days.where((day) => day.answers > 0))
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '${day.day} · ${day.answers} 次 · 新词 ${day.newWords} · '
                  '${_duration(day.activeMs)}${day.durationEstimated ? '（估算）' : ''}',
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RunsCard extends StatelessWidget {
  const _RunsCard({required this.runs});

  final List<StudyRunSample> runs;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('每局实际耗时', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (final run in runs.take(6))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${_dateTime(run.startedAt)} · ${run.bookName.isEmpty ? '词书' : run.bookName}'
                        '${run.mode == 'wrong' ? '（错词）' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Text(
                      '${run.answered} 题 · ${_duration(run.activeMs)}',
                      style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _WordsCard extends StatelessWidget {
  const _WordsCard({required this.words});

  final List<WordTimeStat> words;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('最花时间的词', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (final word in words.take(5))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(word.word, style: const TextStyle(fontSize: 13)),
                    ),
                    Text(
                      '共 ${word.answers} 次 · 错 ${word.wrongAnswers} 次 · '
                      '${word.seconds.toStringAsFixed(0)} 秒',
                      style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LabeledText extends StatelessWidget {
  const _LabeledText({required this.label, required this.text});

  final String label;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 64,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: Text(text, style: const TextStyle(fontSize: 12, height: 1.5)),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

String _dateTime(DateTime value) {
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.month}-${two(value.day)} ${two(value.hour)}:${two(value.minute)}';
}

String _duration(int ms) {
  if (ms <= 0) return '0 分钟';
  final minutes = ms / 60000;
  if (minutes < 1) return '${(ms / 1000).round()} 秒';
  return '${minutes.toStringAsFixed(1)} 分钟';
}
