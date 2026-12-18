import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../domain/repositories/study_overview.dart';
import '../common/status_views.dart';

/// P10 今日计划：每本词书独立配额，0 = 只复习；错词重练不占新词额度。
class PlanPage extends ConsumerWidget {
  const PlanPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(studySummaryProvider);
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
          final newRemaining = data.books.fold<int>(0, (sum, book) => sum + book.newRemaining);
          final hasTask = data.books.any((book) => book.hasTodayTask);
          final firstBook = data.books.firstWhere(
            (book) => book.hasTodayTask,
            orElse: () => data.books.first,
          );

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hasTask ? '今天还有任务' : '今天的任务都完成了',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '待复习 ${data.dueToday} · 新词配额 $newRemaining · 错词 ${data.wrongTotal}',
                      style: const TextStyle(fontSize: 13),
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
                      onPressed: hasTask
                          ? () => context.push('/quiz/${firstBook.book.id}')
                          : () => context.push('/quiz/${firstBook.book.id}'),
                      icon: const Icon(Icons.play_arrow),
                      label: Text(hasTask ? '开始今日任务' : '再练 ${firstBook.book.name}'),
                    ),
                  ],
                ),
              ),
              if (newRemaining > 80)
                const NoticeBar(
                  message: '今天合计新词超过 80 个，预计要 45 分钟以上。想减一点可以把某本调到 0（只复习不学新词）。',
                ),
              if (newRemaining == 0)
                const NoticeBar(
                  message: '所有词书的新词上限都是 0，今天只复习。新词上限设 0 就是「只复习」模式。',
                  severity: NoticeSeverity.info,
                ),
              for (final backlog in _backlogBooks(data.books))
                NoticeBar(
                  message:
                      '《${backlog.book.name}》积压了 ${backlog.stats.dueToday} 个待复习，'
                      '已暂停给它加新词，先把复习消化掉再学新的。',
                ),
              const SizedBox(height: 8),
              for (final overview in data.books) ...[
                _PlanCard(overview: overview),
                const SizedBox(height: 12),
              ],
              ExpansionTile(
                title: const Text('SM-2 是怎么安排复习的？', style: TextStyle(fontSize: 13)),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Text(
                      '答对的词下次出现时间会拉长（1 天 → 6 天 → 按熟练度递增）；'
                      '答错的词明天会再出现。单局一题只判定一次，答错不当场重考。',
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
}

/// 积压判定：待复习超过「复习上限 × 2.5」就认为进入雪崩区，先停新词。
List<BookOverview> _backlogBooks(List<BookOverview> books) => books
    .where(
      (book) =>
          book.book.dailyNewLimit > 0 &&
          book.book.dailyReviewLimit > 0 &&
          book.stats.dueToday > book.book.dailyReviewLimit * 2.5,
    )
    .toList(growable: false);

class _PlanCard extends ConsumerWidget {
  const _PlanCard({required this.overview});

  final BookOverview overview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final availableNew = overview.stats.total - overview.stats.learned;
    final limitUnreachable = overview.book.dailyNewLimit > availableNew;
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
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  '进度 ${(overview.stats.progress * 100).round()}%',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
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
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: overview.stats.progress, minHeight: 6),
            ),
            if (limitUnreachable && availableNew >= 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '这本只剩 $availableNew 个新词了，上限设 ${overview.book.dailyNewLimit} 也没用，学完就进入纯复习。',
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
              ),
            const SizedBox(height: 4),
            // 复习上限：控制每天从这本词书最多取多少个到期词，防止积压雪崩。
            Row(
              children: [
                Text(
                  '复习上限',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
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
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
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
                if (overview.stats.dueToday >
                    overview.book.dailyReviewLimit * 2.5)
                  Expanded(
                    child: Text(
                      '积压中，先复习',
                      textAlign: TextAlign.right,
                      style: TextStyle(fontSize: 11, color: scheme.error),
                    ),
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
                      : () => _setLimit(context, ref, overview.book.dailyNewLimit - 5),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
                Text(
                  '${overview.book.dailyNewLimit}',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                IconButton(
                  tooltip: '增加 5 个',
                  onPressed: overview.book.dailyNewLimit >= 200
                      ? null
                      : () => _setLimit(context, ref, overview.book.dailyNewLimit + 5),
                  icon: const Icon(Icons.add_circle_outline),
                ),
                const Spacer(),
                if (overview.wrongCount > 0)
                  TextButton(
                    onPressed: () => context.push('/quiz/${overview.book.id}?mode=wrong'),
                    child: Text('错词重练 ${overview.wrongCount}'),
                  ),
                const SizedBox(width: 4),
                FilledButton.tonal(
                  onPressed: () => context.push('/quiz/${overview.book.id}'),
                  child: Text(overview.learnedTodayNew >= overview.book.dailyNewLimit &&
                          overview.stats.dueToday == 0
                      ? '只复习'
                      : '开始'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _setLimit(BuildContext context, WidgetRef ref, int limit) async {
    final clamped = limit.clamp(0, 200).toInt();
    await ref.read(studyOverviewRepositoryProvider).setDailyNewLimit(overview.book.id, clamped);
    ref.invalidate(studySummaryProvider);
    ref.invalidate(booksOverviewProvider);
    if (context.mounted) showToast(context, '「${overview.book.name}」每日新词已改为 $clamped');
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
