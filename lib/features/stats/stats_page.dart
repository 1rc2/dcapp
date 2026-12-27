import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/study_day.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/repositories/study_overview.dart';
import '../common/status_views.dart';

/// P13 统计：总览 / 分词书；P0 不含任何 AI 区块。
class StatsPage extends ConsumerStatefulWidget {
  const StatsPage({super.key});

  @override
  ConsumerState<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends ConsumerState<StatsPage> {
  bool _overview = true;

  @override
  Widget build(BuildContext context) {
    final summary = ref.watch(studySummaryProvider);
    // 统计口径与计划页共用同一个 Clock 与 04:00 学习日，避免两页数字对不上。
    final now = ref.watch(clockProvider).now();
    return Scaffold(
      appBar: AppBar(
        title: const Text('统计'),
        actions: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('总览')),
              ButtonSegment(value: false, label: Text('分词书')),
            ],
            selected: {_overview},
            onSelectionChanged: (value) =>
                setState(() => _overview = value.first),
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: summary.when(
        loading: () => const ListSkeleton(count: 3),
        error: (error, stack) => ErrorBlock(
          message: '统计读取失败。',
          details: error,
          onRetry: () => ref.invalidate(studySummaryProvider),
        ),
        data: (data) {
          if (!data.hasActivity) {
            return EmptyState(
              icon: Icons.insert_chart_outlined,
              title: '还没有学习记录',
              message: '背完第一局这里就有数据了。',
              primaryLabel: '开始学习',
              onPrimary: () => context.go('/plan'),
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: _overview
                ? _overviewChildren(context, data, now)
                : _bookChildren(context, data),
          );
        },
      ),
    );
  }

  List<Widget> _overviewChildren(
    BuildContext context,
    StudySummary data,
    DateTime now,
  ) {
    return [
      GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 2.2,
        children: [
          _MetricCard(
            label: '今日新词',
            value: '${data.totalNewToday}/${data.totalNewLimit}',
          ),
          _MetricCard(label: '待复习', value: '${data.dueToday}'),
          _MetricCard(label: '错词数', value: '${data.wrongTotal}'),
          _MetricCard(label: '连续打卡', value: '${data.streakDays} 天'),
        ],
      ),
      const SizedBox(height: 6),
      Text(
        '今日已学 ${data.learnedToday} 词（新词 + 复习；同一词只算 1 个）。',
        style: TextStyle(
          fontSize: 11,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '近 7 天',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                '蓝色 = 复习，绿色 = 新词，灰色 = 错词重练（不占复习名额）',
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              _WeekChart(days: data.last7Days),
            ],
          ),
        ),
      ),
      const SizedBox(height: 16),
      const _RatingDistribution(),
      const SizedBox(height: 16),
      _MonthCalendar(activeDays: data.activeDays, now: now),
      const SizedBox(height: 12),
      Text(
        '连续打卡按学习日（04:00 切日）计算，中断 1 天后从 1 重新开始。',
        style: TextStyle(
          fontSize: 11,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ];
  }

  List<Widget> _bookChildren(BuildContext context, StudySummary data) {
    return [
      for (final overview in data.books) ...[
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        overview.book.name,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(
                      '${overview.stats.total} 词',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: overview.stats.progress,
                  minHeight: 6,
                ),
                const SizedBox(height: 8),
                Text(
                  '进度 ${(overview.stats.progress * 100).round()}% · 累计复习 ${overview.totalReviews} · '
                  '正确率 ${(overview.accuracy * 100).round()}%（按题数加权）',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                if (overview.totalReviews == 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '这本词书还没开始学。',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
      ],
    ];
  }
}

class _RatingDistribution extends ConsumerWidget {
  const _RatingDistribution();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final counts = ref.watch(ratingCountsProvider).value;
    final scheme = Theme.of(context).colorScheme;
    final known = counts?['known'] ?? 0;
    final fuzzy = counts?['fuzzy'] ?? 0;
    final forgot = counts?['forgot'] ?? 0;
    final total = known + fuzzy + forgot;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text(
                  '自评分布',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                Text(
                  '从 0.6 起统计',
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (total == 0)
              Text(
                '还没有 0.6 之后的三档记录。旧版本作答的 rating 为空，不计入这里。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              )
            else ...[
              Row(
                children: [
                  Expanded(child: _RatingMetric(label: '认识', value: known)),
                  Expanded(child: _RatingMetric(label: '模糊', value: fuzzy)),
                  Expanded(child: _RatingMetric(label: '忘记', value: forgot)),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '按答题次数统计；旧版本记录 rating 为空，不计入三档分布。',
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RatingMetric extends StatelessWidget {
  const _RatingMetric({required this.label, required this.value});

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$value',
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
        ),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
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
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              value,
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
            ),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WeekChart extends StatelessWidget {
  const _WeekChart({required this.days});

  final List<DailyCount> days;

  @override
  Widget build(BuildContext context) {
    final maxValue = days.fold<int>(
      1,
      (max, day) => [
        max,
        day.newWords + day.reviews + day.retrain,
      ].reduce((a, b) => a > b ? a : b),
    );
    return SizedBox(
      height: 120,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final day in days)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      '${day.newWords + day.reviews + day.retrain}',
                      style: const TextStyle(fontSize: 10),
                    ),
                    const SizedBox(height: 2),
                    Expanded(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          height: (70 *
                                  (day.newWords + day.reviews + day.retrain) /
                                  maxValue)
                              .clamp(2, 70)
                              .toDouble(),
                          width: 16,
                          decoration: BoxDecoration(
                            color: Theme.of(
                              context,
                            ).colorScheme.primary.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                // 错词重练画在新词上方，单独一段灰色。
                                Container(
                                  height: (70 * day.retrain / maxValue)
                                      .clamp(0, 70)
                                      .toDouble(),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF9E9E9E),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                                Container(
                                  height: (70 * day.newWords / maxValue)
                                      .clamp(0, 70)
                                      .toDouble(),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF4CAF50),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                              ],
                            ),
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
    );
  }
}

class _MonthCalendar extends StatelessWidget {
  const _MonthCalendar({required this.activeDays, required this.now});

  final Set<String> activeDays;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    // 用学习日锚点而不是 DateTime.now()：凌晨 4 点前仍算前一天，月历才不会跳月。
    final anchor = studyDayStart(now);
    final first = DateTime(anchor.year, anchor.month, 1);
    final daysInMonth = DateTime(anchor.year, anchor.month + 1, 0).day;
    final leading = first.weekday - 1;
    final scheme = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${anchor.year} 年 ${anchor.month} 月打卡',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (final label in const ['一', '二', '三', '四', '五', '六', '日'])
                  Expanded(
                    child: Center(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 10,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: leading + daysInMonth,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 7,
                mainAxisExtent: 30,
              ),
              itemBuilder: (context, index) {
                if (index < leading) return const SizedBox.shrink();
                final day = index - leading + 1;
                final key = formatStudyDay(
                  DateTime(anchor.year, anchor.month, day),
                );
                final active = activeDays.contains(key);
                return Center(
                  child: Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: active ? scheme.primary : null,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '$day',
                      style: TextStyle(
                        fontSize: 11,
                        color: active
                            ? scheme.onPrimary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
