import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/failure.dart';
import '../../core/study_day.dart';
import '../../domain/repositories/study_overview.dart';
import '../../domain/settings/learning_preferences.dart';
import '../../domain/study/quiz_plan.dart';
import '../common/status_views.dart';

/// P10 今日计划：每本词书独立配额，0 = 只复习；错词重练不占新词额度。
///
/// 0.6 起额外提供「今天只复习」开关（`today_new_override`，次日自动恢复）
/// 与积压黄条；动态配额/自动降新词仍按规格留到 0.7。
class PlanPage extends ConsumerWidget {
  const PlanPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(studySummaryProvider);
    final preferencesAsync = ref.watch(learningPreferencesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('今日计划')),
      body: summary.when(
        loading: () => const ListSkeleton(count: 3),
        error: (error, stack) => ErrorBlock(
          message: '计划读取失败。',
          details: error,
          onRetry: () => ref.invalidate(studySummaryProvider),
        ),
        data: (data) {
          if (data.books.isEmpty) {
            return EmptyState(
              icon: Icons.event_available_outlined,
              title: '还没有词书',
              message: '先导入一本才能排计划。',
              primaryLabel: '去导入',
              onPrimary: () => context.go('/books'),
            );
          }
          final preferences =
              preferencesAsync.value ?? LearningPreferences.defaults;
          final todayKey = studyDayKey(ref.read(clockProvider).now());
          final newOverride = preferences.activeNewOverride(todayKey);
          final onlyReview = newOverride == 0;

          var planNewWords = 0;
          var planReviewWords = 0;
          for (final overview in data.books) {
            final estimate = _estimateForBook(
              overview,
              newOverride: newOverride,
            );
            planNewWords += estimate.newWords;
            planReviewWords += estimate.reviewWords;
          }
          final estimate = estimateQuizPlan(
            newWords: planNewWords,
            reviewWords: planReviewWords,
          );
          final hasTask = data.books.any((book) => book.hasTodayTask);
          final firstBook = data.books.firstWhere(
            (book) => book.hasTodayTask,
            orElse: () => data.books.first,
          );
          // 积压：待复习 > 新词上限 × 3 且 > 60（10 §6.1）。
          final backlog =
              data.totalNewLimit > 0 &&
              data.dueToday > data.totalNewLimit * 3 &&
              data.dueToday > 60;

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hasTask ? '今天还有任务' : '今天的任务都完成了',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '待复习 ${data.dueToday} · 新词配额 $planNewWords · 错词 ${data.wrongTotal}',
                      style: const TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      // 07 §5 / 10 §6.1：开始按钮上方必须给出题量与时长。
                      '今天 $planNewWords 个新词 + $planReviewWords 个复习 '
                      '≈ ${estimate.questions} 题 · 约 ${estimate.minutes} 分钟',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      // Anki 的经验口径：稳态下每天复习量约为新词量的 8~10 倍。
                      '按当前新词配额，稳态每天约 ${data.totalNewLimit * 8} 个复习（估算）',
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () =>
                          context.push('/quiz/${firstBook.book.id}'),
                      icon: const Icon(Icons.play_arrow),
                      label: Text(
                        hasTask ? '开始今日任务' : '再练 ${firstBook.book.name}',
                      ),
                    ),
                  ],
                ),
              ),
              if (backlog)
                NoticeBar(
                  key: const ValueKey('backlog-notice'),
                  message: '有 ${data.dueToday} 个词等着复习，建议今天先清一清（新词可以少学或不学）。',
                  actionLabel: '今天只复习',
                  onAction: () => _setTodayOnlyReview(
                    context,
                    ref,
                    preferences,
                    todayKey,
                    onlyReview: true,
                  ),
                ),
              if (onlyReview)
                NoticeBar(
                  key: const ValueKey('only-review-notice'),
                  message: '今天是只复习模式，明天会自动恢复学新词。',
                  severity: NoticeSeverity.info,
                  actionLabel: '恢复 ${data.totalNewLimit} 个新词',
                  onAction: () => _setTodayOnlyReview(
                    context,
                    ref,
                    preferences,
                    todayKey,
                    onlyReview: false,
                  ),
                ),
              if (estimate.isHeavy)
                NoticeBar(
                  message: '今天题量偏多（约 ${estimate.questions} 题），可以把每日新词调低一些。',
                  actionLabel: '去设置',
                  onAction: () => showToast(context, '在下面的词书卡片里调低「每日新词」即可。'),
                ),
              if (estimate.isOverCap)
                NoticeBar(
                  message:
                      '预计 ${estimate.questions} 题，超过单局 400 题上限：'
                      '本次只做前 400 题，剩下的下次继续。',
                  severity: NoticeSeverity.info,
                ),
              if (newOverride == null && data.totalNewLimit > 80)
                NoticeBar(message: '今天合计新词超过 80 个。想减一点可以把某本调到 0（只复习不学新词）。'),
              const SizedBox(height: 8),
              for (final overview in data.books) ...[
                _PlanCard(overview: overview, newOverride: newOverride),
                const SizedBox(height: 12),
              ],
              ExpansionTile(
                title: const Text(
                  'SM-2 是怎么安排复习的？',
                  style: TextStyle(fontSize: 13),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Text(
                      '答对后由你选择【认识】或【模糊】，答错自动记为【忘记】；'
                      '同一个词一天只结算一次，取当天最差的一档。'
                      '答错的词明天会再出现。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              Center(
                child: TextButton(
                  onPressed: () => context.push('/library'),
                  child: const Text('想看更多词书？去词书库'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 今日只复习开关：只写当日字段，次日按 `override_date` 自动失效（10 §6.2）。
  Future<void> _setTodayOnlyReview(
    BuildContext context,
    WidgetRef ref,
    LearningPreferences preferences,
    String todayKey, {
    required bool onlyReview,
  }) async {
    final updated = onlyReview
        ? preferences.copyWith(todayNewOverride: 0, overrideDate: todayKey)
        : preferences.copyWith(
            clearTodayNewOverride: true,
            clearOverrideDate: true,
          );
    await ref.read(learningPreferencesRepositoryProvider).save(updated);
    ref.invalidate(learningPreferencesProvider);
    ref.invalidate(studySummaryProvider);
    if (context.mounted) {
      showToast(context, onlyReview ? '今天是只复习模式，明天自动恢复。' : '已恢复今日新词配额。');
    }
  }
}

/// 单本词书的今日题量预估，口径与刷题控制器开局一致（07 §5 / 10 §6.1）。
QuizPlanEstimate _estimateForBook(BookOverview overview, {int? newOverride}) {
  final availableNew = math.max(
    0,
    overview.stats.total - overview.stats.learned,
  );
  var newWords = math.min(overview.newRemaining, availableNew);
  if (newOverride != null) newWords = math.min(newWords, newOverride);
  final reviewBudget = math.max(
    0,
    overview.book.dailyReviewLimit - overview.reviewedToday,
  );
  final reviewWords = math.min(overview.stats.dueToday, reviewBudget);
  return estimateQuizPlan(newWords: newWords, reviewWords: reviewWords);
}

class _PlanCard extends ConsumerWidget {
  const _PlanCard({required this.overview, this.newOverride});

  final BookOverview overview;
  final int? newOverride;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final availableNew = overview.stats.total - overview.stats.learned;
    final limitUnreachable = overview.book.dailyNewLimit > availableNew;
    final estimate = _estimateForBook(overview, newOverride: newOverride);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    overview.book.name,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  '进度 ${(overview.stats.progress * 100).round()}%',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: '计划操作',
                  onSelected: (value) {
                    if (value == 'remove') _removeFromPlan(context, ref);
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'remove', child: Text('移出计划')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '今日新词 ${overview.learnedTodayNew}/${overview.book.dailyNewLimit} · '
              '今日复习 ${overview.reviewedToday}/${overview.book.dailyReviewLimit} · '
              '待复习 ${overview.stats.dueToday} · 错词 ${overview.wrongCount}',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 2),
            Text(
              // 开局题量按「词 × 阶梯」算，同一批词会出 2~3 道题。
              '预计 ${estimate.questions} 题 · 约 ${estimate.minutes} 分钟',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: overview.stats.progress,
                minHeight: 6,
              ),
            ),
            if (limitUnreachable && availableNew >= 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '这本只剩 $availableNew 个新词了，上限设 ${overview.book.dailyNewLimit} 也没用，学完就进入纯复习。',
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            const SizedBox(height: 4),
            // 复习上限：控制每天从这本词书最多取多少个到期词，防止积压雪崩。
            Row(
              children: [
                Text(
                  '复习上限',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: '复习上限减少 10',
                  onPressed: overview.book.dailyReviewLimit <= 0
                      ? null
                      : () => _setReviewLimit(
                          context,
                          ref,
                          overview.book.dailyReviewLimit - 10,
                        ),
                  icon: const Icon(Icons.remove_circle_outline, size: 18),
                ),
                Text(
                  '${overview.book.dailyReviewLimit}',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: '复习上限增加 10',
                  onPressed: overview.book.dailyReviewLimit >= 300
                      ? null
                      : () => _setReviewLimit(
                          context,
                          ref,
                          overview.book.dailyReviewLimit + 10,
                        ),
                  icon: const Icon(Icons.add_circle_outline, size: 18),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                IconButton(
                  tooltip: '减少 5 个',
                  onPressed: overview.book.dailyNewLimit <= 0
                      ? null
                      : () => _setLimit(
                          context,
                          ref,
                          overview.book.dailyNewLimit - 5,
                        ),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
                Text(
                  '${overview.book.dailyNewLimit}',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                IconButton(
                  tooltip: '增加 5 个',
                  onPressed: overview.book.dailyNewLimit >= 200
                      ? null
                      : () => _setLimit(
                          context,
                          ref,
                          overview.book.dailyNewLimit + 5,
                        ),
                  icon: const Icon(Icons.add_circle_outline),
                ),
                const Spacer(),
                if (overview.wrongCount > 0)
                  TextButton(
                    onPressed: () =>
                        context.push('/quiz/${overview.book.id}?mode=wrong'),
                    child: Text('错词重练 ${overview.wrongCount}'),
                  ),
                const SizedBox(width: 4),
                FilledButton.tonal(
                  onPressed: () => context.push('/quiz/${overview.book.id}'),
                  child: Text(
                    overview.learnedTodayNew >= overview.book.dailyNewLimit &&
                            overview.stats.dueToday == 0
                        ? '只复习'
                        : '开始',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 从计划移除：只改 state，词条 / SM-2 / 错词 / 统计全部保留，可在词书库重新加入。
  Future<void> _removeFromPlan(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('移出《${overview.book.name}》？'),
        content: const Text(
          '移出后今日计划里不再出现这本词书；词条进度、错词和统计全部保留，'
          '之后可以在词书库重新加入，接着上次的进度学。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移出计划'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref
          .read(wordBookRepositoryProvider)
          .setPlanState(overview.book.id, inPlan: false);
      ref.invalidate(studySummaryProvider);
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(libraryBooksOverviewProvider);
      ref.invalidate(officialBookCardsProvider);
      if (context.mounted) {
        showToast(context, '已移出《${overview.book.name}》，进度已保留');
      }
    } on Object catch (error) {
      if (context.mounted) {
        showToast(context, error is AppFailure ? error.message : '移出失败：$error');
      }
    }
  }

  Future<void> _setLimit(BuildContext context, WidgetRef ref, int limit) async {
    final clamped = limit.clamp(0, 200).toInt();
    await ref
        .read(studyOverviewRepositoryProvider)
        .setDailyNewLimit(overview.book.id, clamped);
    ref.invalidate(studySummaryProvider);
    ref.invalidate(booksOverviewProvider);
    if (context.mounted) {
      showToast(context, '「${overview.book.name}」每日新词已改为 $clamped');
    }
  }

  Future<void> _setReviewLimit(
    BuildContext context,
    WidgetRef ref,
    int limit,
  ) async {
    final clamped = limit.clamp(0, 300).toInt();
    await ref
        .read(studyOverviewRepositoryProvider)
        .setDailyReviewLimit(overview.book.id, clamped);
    ref.invalidate(studySummaryProvider);
    ref.invalidate(booksOverviewProvider);
    if (context.mounted) {
      showToast(context, '「${overview.book.name}」每日复习上限已改为 $clamped');
    }
  }
}
