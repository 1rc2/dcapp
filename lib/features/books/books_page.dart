import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/settings_keys.dart';
import '../../core/study_day.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/repositories/study_overview.dart';
import '../../platform/files/export_saver.dart';
import '../common/status_views.dart';
import 'create_book_dialog.dart';

/// P01 词书列表：导入是首屏主路径，卡片直接可开始学习。
class BooksPage extends ConsumerWidget {
  const BooksPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overviews = ref.watch(booksOverviewProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('我的词书'),
        actions: [
          IconButton(
            tooltip: '搜索',
            onPressed: () => context.push('/search'),
            icon: const Icon(Icons.search),
          ),
          IconButton(
            tooltip: '词书库',
            onPressed: () => context.push('/library'),
            icon: const Icon(Icons.library_books_outlined),
          ),
          IconButton(
            tooltip: '设置',
            onPressed: () => context.push('/settings'),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: overviews.when(
        loading: () => const ListSkeleton(),
        error: (error, stack) => ErrorBlock(
          message: '词书读取失败，数据可能损坏。可以先导出备份文件再重试。',
          details: error,
          onRetry: () => ref.invalidate(booksOverviewProvider),
        ),
        data: (books) => _BooksBody(books: books),
      ),
    );
  }
}

class _BooksBody extends ConsumerWidget {
  const _BooksBody({required this.books});

  final List<BookOverview> books;

  Future<void> _importFlow(BuildContext context, WidgetRef ref) async {
    if (books.isEmpty) {
      final book = await showDialog<WordBook>(
        context: context,
        builder: (_) => const CreateBookDialog(existingNames: []),
      );
      if (book == null || !context.mounted) return;
      ref.invalidate(booksOverviewProvider);
      unawaited(context.push('/import/${book.id}'));
      return;
    }
    final book = await showModalBottomSheet<WordBook>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                '导入到哪本词书？',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
            for (final overview in books)
              ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: Text(overview.book.name),
                subtitle: Text('已有 ${overview.stats.total} 词'),
                onTap: () => Navigator.pop(context, overview.book),
              ),
          ],
        ),
      ),
    );
    if (book == null || !context.mounted) return;
    unawaited(context.push('/import/${book.id}'));
  }

  Future<void> _createBook(BuildContext context, WidgetRef ref) async {
    final book = await showDialog<WordBook>(
      context: context,
      builder: (_) => CreateBookDialog(
        existingNames: [for (final overview in books) overview.book.name],
      ),
    );
    if (book == null || !context.mounted) return;
    ref.invalidate(booksOverviewProvider);
    showToast(context, '已创建「${book.name}」，可以开始导入了');
    unawaited(context.push('/books/${book.id}'));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (books.isEmpty) {
      return EmptyState(
        icon: Icons.menu_book_outlined,
        title: '还没有词书',
        message:
            '把你自己整理的单词表导进来，粘贴、TXT、Excel 都行。'
            '也可以先从词书库里挑一本现成的。不需要联网，也不需要 AI。',
        primaryLabel: '导入词书',
        onPrimary: () => _importFlow(context, ref),
        secondaryLabel: '从词书库添加',
        onSecondary: () => context.push('/library'),
        tertiaryLabel: '新建空白词书',
        onTertiary: () => _createBook(context, ref),
      );
    }

    final newToday = books.fold<int>(0, (sum, book) => sum + book.newRemaining);
    final dueToday = books.fold<int>(
      0,
      (sum, book) => sum + book.stats.dueToday,
    );
    final totalWords = books.fold<int>(
      0,
      (sum, book) => sum + book.stats.total,
    );

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(booksOverviewProvider);
        await ref.read(booksOverviewProvider.future);
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          if (newToday > 80)
            NoticeBar(
              message:
                  '今天 ${books.length} 本书合计 $newToday 个新词，预计要 45 分钟以上。可以去计划页调低。',
              actionLabel: '去调整',
              onAction: () => context.go('/plan'),
            ),
          _BackupReminder(totalWords: totalWords),
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Theme.of(
                context,
              ).colorScheme.primaryContainer.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.today_outlined,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    dueToday == 0 && newToday == 0
                        ? '今天的任务已完成，可以自由加练。'
                        : '今天 ${books.where((book) => book.hasTodayTask).length} 本书待完成 · '
                              '复习 $dueToday · 新词 $newToday',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          FilledButton.icon(
            onPressed: () => _importFlow(context, ref),
            icon: const Icon(Icons.add),
            label: const Text('导入词书'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(50),
            ),
          ),
          const SizedBox(height: 8),
          // 0.14：测试局与词汇量测评都是独立入口，不影响日常学习进度。
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => context.push('/test'),
                  icon: const Icon(Icons.fact_check_outlined, size: 18),
                  label: const Text('测试局'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => context.push('/vocab'),
                  icon: const Icon(Icons.query_stats_outlined, size: 18),
                  label: const Text('词汇量测评'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          for (final overview in books) ...[
            _BookCard(overview: overview),
            const SizedBox(height: 12),
          ],
          TextButton(
            onPressed: () => _createBook(context, ref),
            child: const Text('新建空白词书'),
          ),
        ],
      ),
    );
  }
}

class _BackupReminder extends ConsumerWidget {
  const _BackupReminder({required this.totalWords});

  final int totalWords;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider).asData?.value;
    if (settings == null || totalWords == 0) return const SizedBox.shrink();

    final now = ref.watch(clockProvider).now();
    final today = studyDayKey(now);
    if (settings.reminderDismissedOn == today) return const SizedBox.shrink();

    final days = settings.lastExportAt == null
        ? 999
        : now.difference(settings.lastExportAt!).inDays;
    final newWords = totalWords - settings.wordsAtLastExport;
    if (days <= 30 && newWords <= 500) return const SizedBox.shrink();

    return NoticeBar(
      message: settings.lastExportAt == null
          ? '还没有导出过备份，建议现在导出一份。数据只存在这台设备，卸载会丢失。'
          : '上次备份是 $days 天前，期间新增 $newWords 词，建议导出一份。',
      actionLabel: '去导出',
      onAction: () => context.push('/settings'),
      onDismiss: () async {
        await ref
            .read(settingsRepositoryProvider)
            .write(SettingKeys.backupReminderDismissedOn, today);
        ref.invalidate(appSettingsProvider);
      },
    );
  }
}

class _BookCard extends ConsumerWidget {
  const _BookCard({required this.overview});

  final BookOverview overview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final book = overview.book;
    final today = overview.learnedTodayNew;
    final limit = book.dailyNewLimit;
    final progress = overview.stats.progress;

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => context.push('/books/${book.id}'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      book.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (book.isOfficial)
                    Container(
                      margin: const EdgeInsets.only(left: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '官方 · 只读',
                        style: TextStyle(
                          fontSize: 10,
                          color: scheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  PopupMenuButton<String>(
                    onSelected: (value) => _onMenu(context, ref, value),
                    itemBuilder: (_) => book.isOfficial
                        ? const [
                            PopupMenuItem(
                              value: 'export',
                              child: Text('导出 TXT'),
                            ),
                            PopupMenuItem(value: 'remove', child: Text('移出计划')),
                          ]
                        : const [
                            PopupMenuItem(value: 'rename', child: Text('重命名')),
                            PopupMenuItem(
                              value: 'export',
                              child: Text('导出 TXT'),
                            ),
                            PopupMenuItem(value: 'delete', child: Text('彻底删除')),
                          ],
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${overview.stats.total} 词 · 今日 $today/$limit · 待复习 ${overview.stats.dueToday}',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(value: progress, minHeight: 6),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '我导入 ${overview.userDefinitionWords} · 词库 ${overview.dictDefinitionWords}'
                      '${overview.missingDefinitionWords > 0 ? ' · 缺失 ${overview.missingDefinitionWords}' : ''}',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (overview.lastReviewedAt != null)
                    Text(
                      '上次学习：${_relativeDay(ref.watch(clockProvider).now(), overview.lastReviewedAt!)}',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                  onPressed: () => context.push('/quiz/${book.id}'),
                  child: const Text('开始'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _onMenu(
    BuildContext context,
    WidgetRef ref,
    String value,
  ) async {
    switch (value) {
      case 'rename':
        final controller = TextEditingController(text: overview.book.name);
        final name = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('重命名词书'),
            content: TextField(
              controller: controller,
              autofocus: true,
              maxLength: 30,
              decoration: const InputDecoration(labelText: '词书名称'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, controller.text.trim()),
                child: const Text('保存'),
              ),
            ],
          ),
        );
        if (name == null || name.isEmpty) return;
        try {
          await ref
              .read(wordBookRepositoryProvider)
              .rename(overview.book.id, name);
          ref.invalidate(booksOverviewProvider);
        } on Object catch (error) {
          if (context.mounted) showToast(context, '重命名失败：$error');
        }
      case 'export':
        await _export(ref, context);
      case 'remove':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('移出《${overview.book.name}》？'),
            content: const Text('移出后今日任务里不再出现这本词书，学习进度会保留，重新添加可继续。'),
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
        await ref
            .read(wordBookRepositoryProvider)
            .setPlanState(overview.book.id, inPlan: false);
        ref.invalidate(booksOverviewProvider);
        ref.invalidate(officialBookCardsProvider);
        ref.invalidate(studySummaryProvider);
        ref.invalidate(libraryBooksOverviewProvider);
        if (context.mounted) {
          showToast(context, '已移出《${overview.book.name}》，进度已保留');
        }
      case 'delete':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('彻底删除「${overview.book.name}」？'),
            content: Text(
              '这本词书的 ${overview.stats.total} 个单词、学习进度和统计会一起删除，无法恢复。建议先导出备份。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('直接删除'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        await ref.read(wordBookRepositoryProvider).softDelete(overview.book.id);
        ref.invalidate(booksOverviewProvider);
        ref.invalidate(studySummaryProvider);
        if (context.mounted) showToast(context, '已删除「${overview.book.name}」');
    }
  }

  Future<void> _export(WidgetRef ref, BuildContext context) async {
    try {
      final outcome = await ref
          .read(exportPortProvider)
          .exportTxt(bookId: overview.book.id);
      final saved = await saveExportFile(
        sourcePath: outcome.path,
        fileName: outcome.fileName,
      );
      if (!saved) {
        if (context.mounted) showToast(context, '已取消保存。');
        return;
      }
      final settings = ref.read(settingsRepositoryProvider);
      await settings.write(
        SettingKeys.lastExportAt,
        DateTime.now().toIso8601String(),
      );
      await settings.write(
        SettingKeys.wordsAtLastExport,
        '${outcome.wordCount}',
      );
      ref.invalidate(appSettingsProvider);
      if (context.mounted) {
        showToast(context, '已保存 ${outcome.wordCount} 词到「${outcome.fileName}」');
      }
    } on Object catch (error) {
      if (context.mounted) showToast(context, '导出失败：$error');
    }
  }

  static String _relativeDay(DateTime now, DateTime at) {
    final days = DateTime(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime(at.year, at.month, at.day)).inDays;
    if (days <= 0) return '今天';
    if (days == 1) return '昨天';
    return '$days 天前';
  }
}
