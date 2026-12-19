import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/failure.dart';
import '../../core/settings_keys.dart';
import '../../platform/files/export_saver.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/entities/word_item.dart';
import '../../domain/library/official_library.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/repositories/study_overview.dart';
import '../common/definition_stack.dart';
import '../common/status_views.dart';
import '../common/word_content_panel.dart';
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
                      PopupMenuItem(value: 'cut', child: Text('已斩列表')),
                      PopupMenuItem(value: 'export', child: Text('导出 TXT')),
                      PopupMenuItem(value: 'remove', child: Text('移出计划')),
                    ]
                  : const [
                      PopupMenuItem(value: 'ai', child: Text('AI 检验')),
                      PopupMenuItem(value: 'rename', child: Text('重命名')),
                      PopupMenuItem(value: 'cut', child: Text('已斩列表')),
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
      case 'cut':
        if (context.mounted) {
          await context.push('/books/${overview.book.id}/cut');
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
          // 0.12 斩词：词条仍在列表/搜索里，只是不再进新词与复习队列。
          if (overview.cutCount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: InkWell(
                onTap: () => context.push('/books/${overview.book.id}/cut'),
                child: Text(
                  '已斩 ${overview.cutCount} 个词（不再出现，点这里撤销）',
                  style: TextStyle(fontSize: 12, color: scheme.primary),
                ),
              ),
            ),
          if (overview.learnedTodayNew >= overview.book.dailyNewLimit)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: NoticeBar(
                message: '今日新词已学完，去计划页调整',
                actionLabel: '去计划页',
                onAction: () => context.go('/plan'),
              ),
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
      final result = await repository.addToPlan(
        sourceBookId,
        edition: BookEdition.fromDb(overview.book.edition),
      );
      ref.invalidate(bookOverviewProvider(overview.book.id));
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(studySummaryProvider);
      ref.invalidate(officialBookCardsProvider);
      if (context.mounted) showToast(context, result.toastMessage);
    } on Object catch (error) {
      if (context.mounted) showToast(context, '重新加入失败：$error');
    }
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

  /// 0.8：导入分组目录。为 null 表示还没取到，此时按旧版平铺列表显示。
  List<WordUnitSummary>? _units;
  int _groupGeneration = 0;

  @override
  void initState() {
    super.initState();
    _filter = widget.initialFilter;
    _scroll.addListener(_onScroll);
    _load(reset: true);
    _loadUnits();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 300) _load();
  }

  Future<void> _loadUnits() async {
    try {
      final units = await ref
          .read(wordItemRepositoryProvider)
          .listUnits(widget.bookId);
      if (!mounted) return;
      setState(() {
        _units = units;
        _groupGeneration++;
      });
    } on Object {
      // 分组目录拿不到就退回平铺列表，不影响查看单词
    }
  }

  /// 有显式单元/小节标记才切到分组视图；老数据（默认单元 0、无标题）保持平铺。
  bool get _grouped {
    final units = _units;
    if (units == null || units.isEmpty) return false;
    if (units.length > 1) return true;
    final unit = units.single;
    if (unit.unitIndex != 0 || unit.title != null) return true;
    if (unit.sections.length > 1) return true;
    return unit.sections.any((s) => s.sectionIndex != 0 || s.title != null);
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
      await _loadUnits();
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
          child: _grouped
              ? _GroupedWordList(
                  key: ValueKey('group-$_groupGeneration-${_filter.name}'),
                  bookId: widget.bookId,
                  units: _units!,
                  filter: _filter,
                  onEdit: _edit,
                )
              : _buildFlatList(),
        ),
      ],
    );
  }

  Widget _buildFlatList() {
    if (_initialLoading) return const ListSkeleton(count: 4);
    if (_items.isEmpty) {
      return EmptyState(
        icon: Icons.search_off,
        title: '没有符合条件的单词',
        message: widget.readOnly ? '官方词书按词频排序，可以点上方搜索框查找。' : '换个筛选条件，或去导入更多单词。',
        primaryLabel: widget.readOnly ? null : '导入单词',
        onPrimary: widget.readOnly
            ? null
            : () => context.push('/import/${widget.bookId}'),
      );
    }
    return ListView.separated(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: _items.length + (_hasMore ? 1 : 0),
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        if (index >= _items.length) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        final item = _items[index];
        return _WordTile(item: item, onTap: () => _edit(item));
      },
    );
  }
}

/// 单词行：平铺列表与分组列表共用，样式保持一致。
class _WordTile extends ConsumerStatefulWidget {
  const _WordTile({required this.item, required this.onTap});

  final WordItem item;
  final VoidCallback onTap;

  @override
  ConsumerState<_WordTile> createState() => _WordTileState();
}

class _WordTileState extends ConsumerState<_WordTile> {
  late bool _cut = widget.item.isCut;
  bool _saving = false;

  /// 0.13：展开后懒加载例句/词组/词根，收起不查库。
  bool _expanded = false;

  /// 0.12 斩词：只写 cut_at。词条仍留在列表和搜索里，可随时撤销。
  Future<void> _toggleCut() async {
    if (_saving) return;
    final target = !_cut;
    setState(() => _saving = true);
    try {
      await ref
          .read(wordItemRepositoryProvider)
          .setCut(widget.item.id, cut: target);
      if (!mounted) return;
      setState(() => _cut = target);
      ref.invalidate(bookOverviewProvider(widget.item.wordBookId));
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(studySummaryProvider);
      showToast(
        context,
        target
            ? '已斩掉「${widget.item.word}」，它不会再出现在新词和复习里。'
            : '已恢复「${widget.item.word}」，会重新进入学习队列。',
      );
    } on Object catch (error) {
      if (mounted) {
        showToast(context, error is AppFailure ? error.message : '操作失败：$error');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final item = widget.item;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: widget.onTap,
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
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          decoration: _cut ? TextDecoration.lineThrough : null,
                          color: _cut ? scheme.onSurfaceVariant : null,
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
                      if (_cut)
                        Container(
                          margin: const EdgeInsets.only(top: 2),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.errorContainer,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            '已斩',
                            style: TextStyle(
                              fontSize: 10,
                              color: scheme.onErrorContainer,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: DefinitionStack(
                    item: item,
                    boldMode:
                        ref.watch(appSettingsProvider).asData?.value.boldMode ??
                        BoldMode.source,
                    density: DefinitionDensity.compact,
                  ),
                ),
                _WordSpeakButton(word: item.word),
                IconButton(
                  tooltip: '问 AI',
                  onPressed: () => context.push(
                    '/ai/chat?wordId=${Uri.encodeComponent(item.id)}',
                  ),
                  icon: const Icon(Icons.forum_outlined, size: 18),
                ),
                IconButton(
                  tooltip: _cut ? '撤销斩词' : '斩掉（不再出现）',
                  onPressed: _saving ? null : _toggleCut,
                  icon: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          _cut ? Icons.undo : Icons.content_cut,
                          size: 18,
                          color: _cut
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                ),
                _ExpandButton(
                  expanded: _expanded,
                  onTap: () => setState(() => _expanded = !_expanded),
                ),
              ],
            ),
          ),
        ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: WordContentPanel(wordKey: item.wordKey, word: item.word),
          ),
      ],
    );
  }
}

/// 行尾展开按钮：只控制内容面板，不触发编辑。
class _ExpandButton extends StatelessWidget {
  const _ExpandButton({required this.expanded, required this.onTap});

  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: expanded ? '收起例句/词组/词根' : '展开例句/词组/词根',
      child: InkResponse(
        onTap: onTap,
        radius: 18,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(
            expanded ? Icons.expand_less : Icons.expand_more,
            size: 18,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// 词条行喇叭：只朗读，不写任何数据；失败静默。
class _WordSpeakButton extends ConsumerStatefulWidget {
  const _WordSpeakButton({required this.word});

  final String word;

  @override
  ConsumerState<_WordSpeakButton> createState() => _WordSpeakButtonState();
}

class _WordSpeakButtonState extends ConsumerState<_WordSpeakButton> {
  bool _speaking = false;

  Future<void> _play() async {
    if (_speaking) return;
    setState(() => _speaking = true);
    try {
      await ref.read(speechServiceProvider).speak(widget.word);
    } on Object {
      // 语音不可用：不影响其它功能，也不弹错误。
    } finally {
      if (mounted) setState(() => _speaking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: _speaking ? '正在播放…' : '朗读',
      visualDensity: VisualDensity.compact,
      onPressed: _speaking ? null : _play,
      icon: _speaking
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.volume_up_outlined, size: 18),
    );
  }
}

/// 0.8：按单元 / 小节分组的词书列表，单元可折叠，展开时才加载该单元的词。
class _GroupedWordList extends StatefulWidget {
  const _GroupedWordList({
    super.key,
    required this.bookId,
    required this.units,
    required this.filter,
    required this.onEdit,
  });

  final String bookId;
  final List<WordUnitSummary> units;
  final DefinitionFilter filter;
  final Future<void> Function(WordItem item) onEdit;

  @override
  State<_GroupedWordList> createState() => _GroupedWordListState();
}

class _GroupedWordListState extends State<_GroupedWordList> {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      itemCount: widget.units.length,
      itemBuilder: (context, index) {
        final unit = widget.units[index];
        final title = unit.title ?? '第 ${unit.unitIndex + 1} 单元';
        final sectionHint = unit.sections.length > 1
            ? ' · ${unit.sections.length} 个小节'
            : '';
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 4),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            title: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '${unit.wordCount} 词$sectionHint',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            // 默认只展开第一个单元，避免一次性拉全本词书的释义
            initiallyExpanded: index == 0,
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            children: [
              _UnitWordList(
                bookId: widget.bookId,
                unit: unit,
                filter: widget.filter,
                onEdit: widget.onEdit,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 单个单元内的词条：分页加载，遇到小节变化插一条小节标题。
class _UnitWordList extends ConsumerStatefulWidget {
  const _UnitWordList({
    required this.bookId,
    required this.unit,
    required this.filter,
    required this.onEdit,
  });

  final String bookId;
  final WordUnitSummary unit;
  final DefinitionFilter filter;
  final Future<void> Function(WordItem item) onEdit;

  @override
  ConsumerState<_UnitWordList> createState() => _UnitWordListState();
}

class _UnitWordListState extends ConsumerState<_UnitWordList> {
  static const _pageSize = 100;
  final _items = <WordItem>[];
  bool _loading = false;
  bool _hasMore = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading || !_hasMore) return;
    setState(() => _loading = true);
    try {
      final page = await ref
          .read(wordItemRepositoryProvider)
          .pageByUnit(
            widget.bookId,
            unitIndex: widget.unit.unitIndex,
            limit: _pageSize,
            offset: _items.length,
            filter: widget.filter,
          );
      if (!mounted) return;
      setState(() {
        _items.addAll(page);
        _hasMore = page.length == _pageSize;
        _error = null;
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 只有单元里确实分了小节（或多个小节）时才插小节标题。
  bool get _showSectionHeaders {
    final sections = widget.unit.sections;
    if (sections.length > 1) return true;
    return sections.any((s) => s.sectionIndex != 0 || s.title != null);
  }

  String _sectionLabel(int sectionIndex) {
    for (var i = 0; i < widget.unit.sections.length; i++) {
      final section = widget.unit.sections[i];
      if (section.sectionIndex == sectionIndex) {
        return section.title ?? '第 ${i + 1} 节';
      }
    }
    return '第 ${sectionIndex + 1} 节';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_items.isEmpty) {
      if (_loading) {
        return const Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        );
      }
      if (_error != null) {
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            '这个单元的词条加载失败。',
            style: TextStyle(color: scheme.error, fontSize: 12),
          ),
        );
      }
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Text('这个单元没有符合条件的单词。', style: TextStyle(fontSize: 12)),
      );
    }

    final rows = <Widget>[];
    int? lastSection;
    for (final item in _items) {
      if (_showSectionHeaders && item.sectionIndex != lastSection) {
        lastSection = item.sectionIndex;
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 2),
            child: Text(
              _sectionLabel(item.sectionIndex),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
          ),
        );
      }
      rows.add(_WordTile(item: item, onTap: () => widget.onEdit(item)));
    }
    if (_hasMore) {
      rows.add(
        TextButton(
          onPressed: _loading ? null : _load,
          child: Text(_loading ? '加载中…' : '加载更多'),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }
}
