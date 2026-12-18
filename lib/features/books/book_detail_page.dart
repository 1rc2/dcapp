import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/settings_keys.dart';
import '../../platform/files/export_saver.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/entities/word_item.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/repositories/study_overview.dart';
import '../common/definition_stack.dart';
import '../common/status_views.dart';
import '../ai/ai_guide.dart';
import 'edit_definition_sheet.dart';

/// P08 词书详情：进度、每日新词、单词列表（搜索/来源筛选）。
class BookDetailPage extends ConsumerWidget {
  const BookDetailPage({
    super.key,
    required this.bookId,
    this.initialFilter = DefinitionFilter.all,
  });

  final String bookId;
  final DefinitionFilter initialFilter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(bookOverviewProvider(bookId));
    return Scaffold(
      appBar: AppBar(
        title: Text(overview.asData?.value?.book.name ?? '词书详情'),
        actions: [
          if (overview.asData?.value != null)
            PopupMenuButton<String>(
              onSelected: (value) =>
                  _onMenu(context, ref, overview.value!, value),
              itemBuilder: (_) => overview.value!.book.isOfficial
                  ? const [
                      PopupMenuItem(value: 'ai', child: Text('AI 检验')),
                      PopupMenuItem(value: 'export', child: Text('导出 TXT')),
                      PopupMenuItem(value: 'remove', child: Text('移出计划')),
                    ]
                  : const [
                      PopupMenuItem(value: 'ai', child: Text('AI 检验')),
                      PopupMenuItem(value: 'rename', child: Text('重命名')),
                      PopupMenuItem(value: 'export', child: Text('导出 TXT')),
                      PopupMenuItem(value: 'delete', child: Text('彻底删除')),
                    ],
            ),
        ],
      ),
      body: overview.when(
        loading: () => const ListSkeleton(count: 4),
        error: (error, stack) => ErrorBlock(
          message: '词书加载失败。',
          details: error,
          onRetry: () => ref.invalidate(bookOverviewProvider(bookId)),
        ),
        data: (data) {
          if (data == null) {
            return const EmptyState(
              icon: Icons.menu_book_outlined,
              title: '词书不存在',
              message: '这本词书可能已被删除。',
            );
          }
          return Column(
            children: [
              _Header(overview: data),
              Expanded(
                child: _WordList(
                  bookId: bookId,
                  bookName: data.book.name,
                  readOnly: data.book.isOfficial,
                  initialFilter: initialFilter,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _onMenu(
    BuildContext context,
    WidgetRef ref,
    BookOverview overview,
    String value,
  ) async {
    switch (value) {
      case 'ai':
        final ok = await requireAiConfigured(context, ref, action: '用 AI 检验');
        if (ok && context.mounted) {
          showToast(context, 'AI 检验还在开发中；可以先在词条右侧用「问 AI」或去设置里用「AI 阅读测试」。');
        }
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
          await ref.read(wordBookRepositoryProvider).rename(bookId, name);
          ref.invalidate(bookOverviewProvider(bookId));
          ref.invalidate(booksOverviewProvider);
        } on Object catch (error) {
          if (context.mounted) showToast(context, '重命名失败：$error');
        }
      case 'export':
        try {
          final outcome = await ref
              .read(exportPortProvider)
              .exportTxt(bookId: bookId);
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
          if (context.mounted) showToast(context, '已保存到「${outcome.fileName}」');
        } on Object catch (error) {
          if (context.mounted) showToast(context, '导出失败：$error');
        }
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
            .setPlanState(bookId, inPlan: false);
        ref.invalidate(booksOverviewProvider);
        ref.invalidate(officialBookCardsProvider);
        ref.invalidate(studySummaryProvider);
        ref.invalidate(libraryBooksOverviewProvider);
        if (context.mounted) {
          context.go('/books');
          showToast(context, '已移出《${overview.book.name}》，进度已保留');
        }
      case 'delete':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('彻底删除「${overview.book.name}」？'),
            content: Text(
              '这本词书的 ${overview.stats.total} 个单词、学习进度和统计会一起删除，无法恢复。',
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
        await ref.read(wordBookRepositoryProvider).softDelete(bookId);
        ref.invalidate(booksOverviewProvider);
        ref.invalidate(studySummaryProvider);
        if (context.mounted) context.go('/books');
    }
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.overview});

  final BookOverview overview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${overview.stats.total} 词 · 今日新词 ${overview.learnedTodayNew}/${overview.book.dailyNewLimit}',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              TextButton(
                onPressed: () => _editLimit(context, ref),
                child: Text('上限 ${overview.book.dailyNewLimit}'),
              ),
            ],
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: overview.stats.progress,
              minHeight: 6,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '待复习 ${overview.stats.dueToday} · 错词 ${overview.wrongCount} · '
            '我导入 ${overview.userDefinitionWords} · 词库 ${overview.dictDefinitionWords}',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          if (overview.missingDefinitionWords > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: InkWell(
                onTap: () => showToast(context, '切换到「缺失」筛选，逐条编辑即可补齐。'),
                child: Text(
                  '🔴 ${overview.missingDefinitionWords} 个词缺释义，暂不进入刷题',
                  style: TextStyle(fontSize: 12, color: scheme.error),
                ),
              ),
            ),
          if (overview.book.isOfficial)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Container(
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
                  const SizedBox(width: 8),
                  Text(
                    'ECDICT · MIT',
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          if (overview.book.state == BookState.removed) ...[
            const SizedBox(height: 8),
            NoticeBar(
              message: '这本词书已移出计划，进度、错词和统计都保留着。重新加入后可以接着学。',
              actionLabel: '重新加入',
              onAction: () => _readd(context, ref),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: overview.book.state == BookState.removed
                      ? null
                      : () => context.push('/quiz/${overview.book.id}'),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('开始学习'),
                ),
              ),
              if (!overview.book.isOfficial) ...[
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: () => context.push('/import/${overview.book.id}'),
                  icon: const Icon(Icons.add),
                  label: const Text('导入单词'),
                ),
              ],
            ],
          ),
          if (overview.stats.total == 0)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('这本词书还没有单词，导入后即可开始。', style: TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }

  Future<void> _readd(BuildContext context, WidgetRef ref) async {
    final sourceBookId = overview.book.sourceBookId;
    if (sourceBookId == null) return;
    try {
      final repository = await ref.read(officialBookRepositoryProvider.future);
      final result = await repository.addToPlan(sourceBookId);
      ref.invalidate(bookOverviewProvider(overview.book.id));
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(studySummaryProvider);
      ref.invalidate(officialBookCardsProvider);
      if (context.mounted) showToast(context, result.toastMessage);
    } on Object catch (error) {
      if (context.mounted) showToast(context, '重新加入失败：$error');
    }
  }

  Future<void> _editLimit(BuildContext context, WidgetRef ref) async {
    var limit = overview.book.dailyNewLimit;
    final saved = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('每日新词上限'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    onPressed: limit <= 0
                        ? null
                        : () => setState(() => limit -= 5),
                    icon: const Icon(Icons.remove_circle_outline),
                  ),
                  SizedBox(
                    width: 64,
                    child: Text(
                      '$limit',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 22),
                    ),
                  ),
                  IconButton(
                    onPressed: limit >= 200
                        ? null
                        : () => setState(() => limit += 5),
                    icon: const Icon(Icons.add_circle_outline),
                  ),
                ],
              ),
              const Text(
                '范围 0~200，步进 5；0 表示只复习不学新词。',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, limit),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (saved == null) return;
    await ref
        .read(studyOverviewRepositoryProvider)
        .setDailyNewLimit(overview.book.id, saved);
    ref.invalidate(bookOverviewProvider(overview.book.id));
    ref.invalidate(booksOverviewProvider);
    if (context.mounted) showToast(context, '每日新词上限已改为 $saved');
  }
}

class _WordList extends ConsumerStatefulWidget {
  const _WordList({
    required this.bookId,
    required this.bookName,
    required this.readOnly,
    required this.initialFilter,
  });

  final String bookId;
  final String bookName;
  final bool readOnly;
  final DefinitionFilter initialFilter;

  @override
  ConsumerState<_WordList> createState() => _WordListState();
}

class _WordListState extends ConsumerState<_WordList> {
  static const _pageSize = 50;
  final _scroll = ScrollController();
  final _items = <WordItem>[];
  DefinitionFilter _filter = DefinitionFilter.all;
  bool _loading = false;
  bool _initialLoading = true;
  int _generation = 0;
  bool _hasMore = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _filter = widget.initialFilter;
    _scroll.addListener(_onScroll);
    _load(reset: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 300) _load();
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_loading || !_hasMore)) return;
    // 切换筛选时如果上一页还在飞，旧请求的结果必须丢弃，
    // 否则会出现「筛选条已经是缺失，列表还是全部」的错位。
    final generation = reset ? ++_generation : _generation;
    setState(() {
      _loading = true;
      if (reset) {
        _initialLoading = true;
        _error = null;
      }
    });
    try {
      final page = await ref
          .read(wordItemRepositoryProvider)
          .pageByBook(
            widget.bookId,
            limit: _pageSize,
            offset: reset ? 0 : _items.length,
            filter: _filter,
          );
      if (!mounted || generation != _generation) return;
      setState(() {
        if (reset) _items.clear();
        _items.addAll(page);
        _hasMore = page.length == _pageSize;
        _initialLoading = false;
      });
    } on Object catch (error) {
      if (mounted && generation == _generation) setState(() => _error = error);
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _initialLoading = false;
        });
      }
    }
  }

  Future<void> _edit(WordItem item) async {
    if (widget.readOnly) {
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.word,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (item.phonetic != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '/${item.phonetic}/',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                DefinitionStack(
                  item: item,
                  boldMode:
                      ref.watch(appSettingsProvider).asData?.value.boldMode ??
                      BoldMode.source,
                ),
                const SizedBox(height: 12),
                const Text(
                  '官方词书不能修改。想改释义可以导出后导入成自己的词书。',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => EditDefinitionSheet(item: item),
    );
    if (changed == true) {
      await _load(reset: true);
      ref.invalidate(bookOverviewProvider(widget.bookId));
      ref.invalidate(booksOverviewProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            readOnly: true,
            onTap: () => context.push(
              '/search?bookId=${Uri.encodeComponent(widget.bookId)}'
              '&title=${Uri.encodeQueryComponent(widget.bookName)}',
            ),
            decoration: const InputDecoration(
              hintText: '搜索单词或中文释义',
              prefixIcon: Icon(Icons.search),
              isDense: true,
            ),
          ),
        ),
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final filter in const [
                (DefinitionFilter.all, '全部'),
                (DefinitionFilter.userImport, '我导入'),
                (DefinitionFilter.localDict, '词库'),
                (DefinitionFilter.missing, '缺失'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(filter.$2),
                    selected: _filter == filter.$1,
                    onSelected: (_) {
                      setState(() => _filter = filter.$1);
                      _load(reset: true);
                    },
                  ),
                ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              '单词列表加载失败。',
              style: TextStyle(color: scheme.error, fontSize: 12),
            ),
          ),
        Expanded(
          child: _initialLoading
              ? const ListSkeleton(count: 4)
              : _items.isEmpty
              ? EmptyState(
                  icon: Icons.search_off,
                  title: '没有符合条件的单词',
                  message: widget.readOnly
                      ? '官方词书按词频排序，可以点上方搜索框查找。'
                      : '换个筛选条件，或去导入更多单词。',
                  primaryLabel: widget.readOnly ? null : '导入单词',
                  onPrimary: widget.readOnly
                      ? null
                      : () => context.push('/import/${widget.bookId}'),
                )
              : ListView.separated(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  itemCount: _items.length + (_hasMore ? 1 : 0),
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    if (index >= _items.length) {
                      return const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      );
                    }
                    final item = _items[index];
                    return InkWell(
                      onTap: () => _edit(item),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 118,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.word,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (item.phonetic != null)
                                    Text(
                                      '/${item.phonetic}/',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: DefinitionStack(
                                item: item,
                                boldMode:
                                    ref
                                        .watch(appSettingsProvider)
                                        .asData
                                        ?.value
                                        .boldMode ??
                                    BoldMode.source,
                                density: DefinitionDensity.compact,
                              ),
                            ),
                            IconButton(
                              tooltip: '问 AI',
                              onPressed: () => context.push(
                                '/ai/chat?wordId=${Uri.encodeComponent(item.id)}',
                              ),
                              icon: const Icon(
                                Icons.forum_outlined,
                                size: 18,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
