import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/failure.dart';
import '../../core/settings_keys.dart';
import '../../domain/library/official_library.dart';
import '../../domain/repositories/study_overview.dart';
import '../common/status_views.dart';

/// 词书库：官方词书（加入/移出计划）+ 我的词书。
///
/// 官方词书只读；移出计划只改状态，进度、错词、统计全部保留。
/// 《28考研刘晓燕》是用户导入词表，单独标注来源，不当官方授权词库展示。
class BookLibraryPage extends ConsumerWidget {
  const BookLibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final official = ref.watch(officialBookCardsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('词书库')),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(officialBookCardsProvider);
          ref.invalidate(booksOverviewProvider);
          await ref.read(officialBookCardsProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            _SearchEntry(onTap: () => context.push('/search')),
            official.when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: ListSkeleton(count: 3, embedded: true),
              ),
              error: (error, stack) => ErrorBlock(
                message: '词书库读取失败，内置词库可能没有正确安装。',
                details: error,
                onRetry: () => ref.invalidate(officialBookCardsProvider),
              ),
              data: (cards) => cards.isEmpty
                  ? Column(
                      children: [
                        EmptyState(
                          icon: Icons.book_outlined,
                          title: '内置词书没有加载出来',
                          message: '可以先用导入功能添加自己的词书。',
                          primaryLabel: '去导入',
                          onPrimary: () => context.go('/books'),
                        ),
                      ],
                    )
                  : _OfficialSection(cards: cards),
            ),
            const SizedBox(height: 20),
            const _SectionTitle(title: '我的词书'),
            _MyBooksSection(onImport: () => context.go('/books')),
          ],
        ),
      ),
    );
  }
}

class _SearchEntry extends StatelessWidget {
  const _SearchEntry({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Row(
            children: [
              Icon(Icons.search, size: 20, color: scheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(
                '搜索单词或中文释义',
                style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OfficialSection extends ConsumerWidget {
  const _OfficialSection({required this.cards});

  final List<OfficialBookSummary> cards;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allAdded = cards.every((card) => card.hasAnyActive);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle(title: '官方词书'),
        Text(
          '内置 ECDICT · MIT；《28考研刘晓燕》为用户导入词表（非官方授权）。',
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (allAdded)
          NoticeBar(
            message: '${cards.length} 本官方词书都已加入计划。',
            severity: NoticeSeverity.info,
          ),
        for (final card in cards) ...[
          _OfficialCard(card: card),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        title,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _OfficialCard extends ConsumerWidget {
  const _OfficialCard({required this.card});

  final OfficialBookSummary card;

  static const _coverColors = <Color>[
    Color(0xFF3B6FE0),
    Color(0xFF7C5CE0),
    Color(0xFF0E9F8A),
    Color(0xFFE08A2E),
    Color(0xFFD0526A),
    Color(0xFF4A8FA8),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final color = _coverColors[card.sortOrder % _coverColors.length];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 52,
              height: 64,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                card.title.characters.first,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          card.title,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      _StatusChip(
                        status: card.status == OfficialBookStatus.notAdded
                            ? card.coreStatus
                            : card.status,
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    card.subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (card.status == OfficialBookStatus.active) ...[
                    const SizedBox(height: 4),
                    Text(
                      '完整版 已学 ${card.learned}/${card.wordCount} · 待复习 ${card.dueCount}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                  if (card.coreStatus == OfficialBookStatus.active) ...[
                    const SizedBox(height: 2),
                    Text(
                      '核心版 已学 ${card.coreLearned}/${card.coreWordCount} · '
                      '待复习 ${card.coreDueCount}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                  if (card.overlapNotice != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        card.overlapNotice!,
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: _Actions(card: card),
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

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});

  final OfficialBookStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground) = switch (status) {
      OfficialBookStatus.active => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      OfficialBookStatus.removed => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
      OfficialBookStatus.notAdded => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        status.label,
        style: TextStyle(fontSize: 10, color: foreground),
      ),
    );
  }
}

class _Actions extends ConsumerWidget {
  const _Actions({required this.card});

  final OfficialBookSummary card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!card.coreAvailable) {
      return _EditionRow(
        label: '${card.wordCount} 词',
        status: card.status,
        onAdd: () => _add(context, ref, BookEdition.full),
        onOpen: card.userBookId == null
            ? null
            : () => context.push('/books/${card.userBookId}'),
        onRemove: card.userBookId == null
            ? null
            : () => _remove(context, ref, card.userBookId!, card.title),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _EditionRow(
          label: '完整版 ${card.wordCount} 词',
          status: card.status,
          onAdd: () => _add(context, ref, BookEdition.full),
          onOpen: card.userBookId == null
              ? null
              : () => context.push('/books/${card.userBookId}'),
          onRemove: card.userBookId == null
              ? null
              : () => _remove(context, ref, card.userBookId!, card.title),
        ),
        const SizedBox(height: 4),
        _EditionRow(
          label: '核心版 ${card.coreWordCount} 词',
          status: card.coreStatus,
          onAdd: () => _add(context, ref, BookEdition.core),
          onOpen: card.coreUserBookId == null
              ? null
              : () => context.push('/books/${card.coreUserBookId}'),
          onRemove: card.coreUserBookId == null
              ? null
              : () => _remove(context, ref, card.coreUserBookId!, card.coreTitle),
        ),
      ],
    );
  }

  Future<void> _add(
    BuildContext context,
    WidgetRef ref,
    BookEdition edition,
  ) async {
    try {
      final repository = await ref.read(officialBookRepositoryProvider.future);
      final result = await repository.addToPlan(card.id, edition: edition);
      await ref
          .read(settingsRepositoryProvider)
          .write(SettingKeys.lastOfficialEdition, edition.dbValue);
      _refresh(ref);
      if (context.mounted) showToast(context, result.toastMessage);
    } on Object catch (error) {
      if (context.mounted) {
        showToast(context, error is AppFailure ? error.message : '加入失败：$error');
      }
    }
  }

  Future<void> _remove(
    BuildContext context,
    WidgetRef ref,
    String userBookId,
    String title,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('移出《$title》？'),
        content: Text('移出后今日任务里不再出现《$title》，学习进度会保留，重新添加可继续。'
            '另一版本（完整版/核心版）的进度互不影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref
          .read(wordBookRepositoryProvider)
          .setPlanState(userBookId, inPlan: false);
      _refresh(ref);
      if (context.mounted) showToast(context, '已移出《$title》，进度已保留');
    } on Object catch (error) {
      if (context.mounted) {
        showToast(context, error is AppFailure ? error.message : '移出失败：$error');
      }
    }
  }

  void _refresh(WidgetRef ref) {
    ref.invalidate(officialBookCardsProvider);
    ref.invalidate(booksOverviewProvider);
    ref.invalidate(studySummaryProvider);
  }
}

/// 单个版本（完整/核心）的状态与操作。
class _EditionRow extends StatelessWidget {
  const _EditionRow({
    required this.label,
    required this.status,
    required this.onAdd,
    this.onOpen,
    this.onRemove,
  });

  final String label;
  final OfficialBookStatus status;
  final VoidCallback onAdd;
  final VoidCallback? onOpen;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            switch (status) {
              OfficialBookStatus.notAdded => '未添加',
              OfficialBookStatus.active => '已加入',
              OfficialBookStatus.removed => '已移出',
            },
            style: TextStyle(
              fontSize: 11,
              color: status == OfficialBookStatus.active
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
            ),
          ),
        ),
        const Spacer(),
        switch (status) {
          OfficialBookStatus.notAdded => FilledButton.tonal(
              onPressed: onAdd,
              child: const Text('加入计划'),
            ),
          OfficialBookStatus.active => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(onPressed: onRemove, child: const Text('移出')),
                const SizedBox(width: 2),
                FilledButton.tonal(
                  onPressed: onOpen,
                  child: const Text('继续学习'),
                ),
              ],
            ),
          OfficialBookStatus.removed => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(onPressed: onOpen, child: const Text('查看')),
                const SizedBox(width: 2),
                FilledButton.tonal(
                  onPressed: onAdd,
                  child: const Text('重新加入'),
                ),
              ],
            ),
        },
      ],
    );
  }
}

class _MyBooksSection extends ConsumerWidget {
  const _MyBooksSection({required this.onImport});

  final VoidCallback onImport;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 含已移出计划的词书：移出只是不再出现在今日计划，进度全部保留。
    final overviews = ref.watch(libraryBooksOverviewProvider);
    return overviews.when(
      loading: () => const ListSkeleton(count: 2, embedded: true),
      error: (error, stack) => ErrorBlock(
        message: '我的词书读取失败。',
        details: error,
        onRetry: () => ref.invalidate(libraryBooksOverviewProvider),
      ),
      data: (books) {
        final mine = books
            .where((overview) => !overview.book.isOfficial)
            .toList(growable: false);
        if (mine.isEmpty) {
          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('还没有自己的词书。', style: TextStyle(fontSize: 13)),
                const SizedBox(height: 8),
                OutlinedButton(onPressed: onImport, child: const Text('去导入')),
              ],
            ),
          );
        }
        return Column(
          children: [
            for (final overview in mine) ...[
              _MyBookTile(overview: overview),
              const SizedBox(height: 8),
            ],
          ],
        );
      },
    );
  }
}

class _MyBookTile extends ConsumerWidget {
  const _MyBookTile({required this.overview});

  final BookOverview overview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final removed = overview.book.isRemoved;
    return Card(
      child: ListTile(
        title: Row(
          children: [
            Flexible(
              child: Text(
                overview.book.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (removed) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '已移出',
                  style: TextStyle(
                    fontSize: 10,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
        subtitle: Text(
          '${overview.stats.total} 词 · 已学 ${overview.stats.learned} · 待复习 ${overview.stats.dueToday}',
        ),
        onTap: () => context.push('/books/${overview.book.id}'),
        trailing: removed
            ? FilledButton.tonal(
                onPressed: () => _restore(context, ref),
                child: const Text('重新加入'),
              )
            : TextButton(
                onPressed: () => _remove(context, ref),
                child: const Text('移出计划'),
              ),
      ),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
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
      _refresh(ref);
      if (context.mounted) {
        showToast(context, '已移出《${overview.book.name}》，进度已保留');
      }
    } on Object catch (error) {
      if (context.mounted) {
        showToast(context, error is AppFailure ? error.message : '移出失败：$error');
      }
    }
  }

  Future<void> _restore(BuildContext context, WidgetRef ref) async {
    try {
      await ref
          .read(wordBookRepositoryProvider)
          .setPlanState(overview.book.id, inPlan: true);
      _refresh(ref);
      if (context.mounted) {
        showToast(
          context,
          '《${overview.book.name}》已回到计划，已学 ${overview.stats.learned}/${overview.stats.total}，接着学即可。',
        );
      }
    } on Object catch (error) {
      if (context.mounted) {
        showToast(
          context,
          error is AppFailure ? error.message : '重新加入失败：$error',
        );
      }
    }
  }

  void _refresh(WidgetRef ref) {
    ref.invalidate(libraryBooksOverviewProvider);
    ref.invalidate(booksOverviewProvider);
    ref.invalidate(officialBookCardsProvider);
    ref.invalidate(studySummaryProvider);
  }
}
