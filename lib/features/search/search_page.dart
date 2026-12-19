import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/failure.dart';
import '../../core/settings_keys.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/library/official_library.dart';
import '../../domain/search/search.dart';
import '../common/source_tag.dart';
import '../common/status_views.dart';

/// 全局搜索 / 词书内搜索。
///
/// 交互口径（05 文档 §5）：
///   * 防抖 200ms，上一次查询结果用请求序号丢弃，避免旧结果覆盖新结果；
///   * 结果最多 200 条，排序由 [SearchHit.compare] 保证确定性；
///   * 结果详情可把所属官方词书加入计划，或用该词新建个人词书。
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key, this.bookId, this.bookTitle});

  final String? bookId;
  final String? bookTitle;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;

  String? _bookScope;
  String? _sourceScope;
  bool _userBooksOnly = false;
  bool _loading = false;
  bool _searched = false;
  Object? _error;
  List<SearchHit> _hits = const [];
  String? _suggestion;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _bookScope = widget.bookId;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    // 清空按钮要立刻跟随输入出现/消失；查询本身仍然防抖 200ms。
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), _runSearch);
  }

  Future<void> _runSearch() async {
    final text = _controller.text.trim();
    final request = ++_requestId;
    if (text.isEmpty) {
      setState(() {
        _hits = const [];
        _suggestion = null;
        _searched = false;
        _loading = false;
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final repository = await ref.read(searchRepositoryProvider.future);
      final query = SearchQuery.parse(text);
      final hits = await repository.search(
        query,
        bookId: _bookScope,
        sourceBookId: _sourceScope,
        userBooksOnly: _userBooksOnly,
      );
      String? suggestion;
      if (hits.isEmpty) {
        suggestion = await repository.suggest(text);
      }
      if (!mounted || request != _requestId) return;
      setState(() {
        _hits = hits;
        _suggestion = suggestion;
        _loading = false;
        _searched = true;
      });
    } on Object catch (error) {
      if (!mounted || request != _requestId) return;
      setState(() {
        _error = error;
        _loading = false;
        _searched = true;
      });
    }
  }

  void _selectFilter({String? source, bool userOnly = false}) {
    setState(() {
      _sourceScope = source;
      _userBooksOnly = userOnly;
    });
    _debounce?.cancel();
    unawaited(_runSearch());
  }

  @override
  Widget build(BuildContext context) {
    final officialCards = ref.watch(officialBookCardsProvider).asData?.value ?? const <OfficialBookSummary>[];
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: TextField(
          controller: _controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          onChanged: _onChanged,
          onSubmitted: (_) => _runSearch(),
          decoration: InputDecoration(
            hintText: '输入英文单词或中文释义，例如 abandon / 放弃',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _controller.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清空',
                    onPressed: () {
                      _controller.clear();
                      _onChanged('');
                    },
                    icon: const Icon(Icons.close),
                  ),
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
          ),
        ),
      ),
      body: Column(
        children: [
          if (_bookScope != null && widget.bookTitle != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Row(
                children: [
                  Chip(
                    label: Text('在《${widget.bookTitle}》内搜索'),
                    visualDensity: VisualDensity.compact,
                  ),
                  const SizedBox(width: 4),
                  TextButton(
                    onPressed: () {
                      setState(() => _bookScope = null);
                      unawaited(_runSearch());
                    },
                    child: const Text('搜全部'),
                  ),
                ],
              ),
            ),
          SizedBox(
            height: 46,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                _FilterChip(
                  label: '全部',
                  selected: _sourceScope == null && !_userBooksOnly,
                  onSelected: () => _selectFilter(),
                ),
                for (final card in officialCards)
                  _FilterChip(
                    label: _shortTitle(card.title),
                    selected: _sourceScope == card.id,
                    onSelected: () => _selectFilter(source: card.id),
                  ),
                _FilterChip(
                  label: '我的词书',
                  selected: _userBooksOnly,
                  onSelected: () => _selectFilter(userOnly: true),
                ),
              ],
            ),
          ),
          Expanded(child: _buildBody(context, scheme)),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, ColorScheme scheme) {
    if (_error != null) {
      return ErrorBlock(
        message: '搜索出错了，可以重试；词书与学习记录不受影响。',
        details: _error,
        onRetry: _runSearch,
      );
    }
    if (_loading) return const ListSkeleton(count: 4);
    if (!_searched) {
      return EmptyState(
        icon: Icons.search,
        title: '想找哪个词？',
        message: '输入英文单词或中文释义，例如 abandon / 放弃。'
            '支持完全匹配、前缀匹配、包含匹配和中文释义包含。',
      );
    }
    if (_hits.isEmpty) {
      final text = _controller.text.trim();
      final chinese = RegExp(r'[\u4e00-\u9fa5]').hasMatch(text);
      return EmptyState(
        icon: Icons.search_off,
        title: '没有找到「$text」',
        message: chinese
            ? '词库里没有包含「$text」的词，可以把它加进自己的词书。'
            : '检查拼写，或试试中文释义。',
        primaryLabel: _suggestion == null ? null : '是不是想搜「$_suggestion」？',
        onPrimary: _suggestion == null
            ? null
            : () {
                _controller.text = _suggestion!;
                unawaited(_runSearch());
              },
      );
    }

    return ListView.separated(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: _hits.length + 1,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              _hits.length >= 200
                  ? '找到 200+ 条，只看前 200 条。加点前缀会更快。'
                  : '找到 ${_hits.length} 条 · 按匹配度排序',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          );
        }
        final hit = _hits[index - 1];
        return _ResultRow(hit: hit, onTap: () => _showDetail(hit));
      },
    );
  }

  Future<void> _showDetail(SearchHit hit) async {
    final cards = ref.read(officialBookCardsProvider).asData?.value ?? const <OfficialBookSummary>[];
    final statusById = {for (final card in cards) card.id: card};
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _DetailSheet(
        hit: hit,
        statuses: statusById,
        onAdd: (card) async {
          try {
            // 0.12 修复：支持分层的考试词书先选完整版/核心版，
            // 默认沿用上次选择；不支持分层的书（高频核心）直接加入完整版。
            var edition = BookEdition.full;
            final settings = ref.read(settingsRepositoryProvider);
            if (card.coreAvailable) {
              final saved = BookEdition.fromDb(
                await settings.read(SettingKeys.lastOfficialEdition),
              );
              if (!sheetContext.mounted) return;
              final picked = await showDialog<BookEdition>(
                context: sheetContext,
                builder: (dialogContext) => SimpleDialog(
                  title: Text('加入《${card.title}》'),
                  children: [
                    SimpleDialogOption(
                      onPressed: () =>
                          Navigator.pop(dialogContext, BookEdition.full),
                      child: _EditionOption(
                        label: '完整版',
                        detail: '${card.wordCount} 词',
                        selected: saved == BookEdition.full,
                      ),
                    ),
                    SimpleDialogOption(
                      onPressed: () =>
                          Navigator.pop(dialogContext, BookEdition.core),
                      child: _EditionOption(
                        label: '核心版',
                        detail: '${card.coreWordCount} 词 · 词频前 30%，进度独立',
                        selected: saved == BookEdition.core,
                      ),
                    ),
                  ],
                ),
              );
              if (picked == null) return;
              edition = picked;
            }
            final repository = await ref.read(officialBookRepositoryProvider.future);
            final result = await repository.addToPlan(card.id, edition: edition);
            await settings.write(
              SettingKeys.lastOfficialEdition,
              edition.dbValue,
            );
            _refreshAfterChange();
            if (sheetContext.mounted) Navigator.pop(sheetContext);
            if (mounted) showToast(context, result.toastMessage);
          } on Object catch (error) {
            if (mounted) {
              showToast(context, error is AppFailure ? error.message : '加入失败：$error');
            }
          }
        },
        onCreateBook: () async {
          try {
            final repository = await ref.read(searchRepositoryProvider.future);
            final bookId = await repository.createBookWithWord(hit);
            _refreshAfterChange();
            if (sheetContext.mounted) Navigator.pop(sheetContext);
            if (mounted) unawaited(context.push('/books/$bookId'));
          } on Object catch (error) {
            if (mounted) {
              showToast(context, error is AppFailure ? error.message : '新建词书失败：$error');
            }
          }
        },
      ),
    );
  }

  void _refreshAfterChange() {
    ref.invalidate(officialBookCardsProvider);
    ref.invalidate(booksOverviewProvider);
    ref.invalidate(studySummaryProvider);
  }

  /// 「四级核心」→「四级」，chips 更省空间。
  static String _shortTitle(String title) =>
      title.endsWith('核心') ? title.substring(0, title.length - 2) : title;
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onSelected});

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => onSelected(),
      ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.hit, required this.onTap});

  final SearchHit hit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(hit.word, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                if (hit.phonetic != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    '/${hit.phonetic}/',
                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 2),
            Text(
              hit.primaryDefinition.isEmpty ? '（暂无释义）' : hit.primaryDefinition,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (hit.fromDictionary) const SourceTag(source: DefinitionSource.localDict),
                for (final book in hit.officialBooks)
                  _MiniTag(
                    text: _shortTitle(book.title),
                    background: scheme.primaryContainer,
                    foreground: scheme.onPrimaryContainer,
                  ),
                if (hit.learnedBookNames.isNotEmpty)
                  _MiniTag(
                    text: '已在《${hit.learnedBookNames.first}》学过',
                    background: scheme.tertiaryContainer,
                    foreground: scheme.onTertiaryContainer,
                  )
                else if (hit.inPlan)
                  _MiniTag(
                    text: '已在计划',
                    background: scheme.secondaryContainer,
                    foreground: scheme.onSecondaryContainer,
                  ),
                // 0.12：斩词不删词条，搜索照常能搜到，只标状态。
                if (hit.isCut)
                  _MiniTag(
                    text: '已斩（不再出现）',
                    background: scheme.errorContainer,
                    foreground: scheme.onErrorContainer,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _shortTitle(String title) =>
      title.endsWith('核心') ? title.substring(0, title.length - 2) : title;
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({required this.text, required this.background, required this.foreground});

  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(6)),
      child: Text(text, style: TextStyle(fontSize: 10, color: foreground)),
    );
  }
}

class _DetailSheet extends StatelessWidget {
  const _DetailSheet({
    required this.hit,
    required this.statuses,
    required this.onAdd,
    required this.onCreateBook,
  });

  final SearchHit hit;
  final Map<String, OfficialBookSummary> statuses;
  final Future<void> Function(OfficialBookSummary card) onAdd;
  final Future<void> Function() onCreateBook;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(hit.word, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                  if (hit.phonetic != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      '/${hit.phonetic}/',
                      style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                    ),
                  ],
                  const Spacer(),
                  if (hit.fromDictionary)
                    const SourceTag(source: DefinitionSource.localDict),
                ],
              ),
              const SizedBox(height: 12),
              if (hit.definitions.isEmpty)
                const Text('这个词还没有释义。', style: TextStyle(fontSize: 13))
              else
                for (var index = 0; index < hit.definitions.length; index++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      hit.definitions[index],
                      style: TextStyle(
                        fontSize: index == 0 ? 15 : 13,
                        fontWeight: index == 0 ? FontWeight.w600 : FontWeight.w400,
                        color: index == 0 ? scheme.onSurface : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              if (hit.learnedBookNames.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '已在《${hit.learnedBookNames.first}》学过，其他词书的进度各自独立。',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ),
              const SizedBox(height: 16),
              if (hit.officialBooks.isEmpty)
                Text(
                  '这个词来自你的词书，没有可加入的官方词书。',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                )
              else ...[
                const Text('加入计划', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                for (final book in hit.officialBooks)
                  _OfficialBookAction(
                    book: book,
                    status: statuses[book.id]?.status,
                    onAdd: () {
                      final card = statuses[book.id];
                      if (card != null) unawaited(onAdd(card));
                    },
                  ),
              ],
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => unawaited(onCreateBook()),
                icon: const Icon(Icons.library_add_outlined),
                label: const Text('用这个词新建词书'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OfficialBookAction extends StatelessWidget {
  const _OfficialBookAction({required this.book, required this.status, required this.onAdd});

  final SearchBookRef book;
  final OfficialBookStatus? status;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final resolved = status ?? OfficialBookStatus.notAdded;
    final label = switch (resolved) {
      OfficialBookStatus.active => '已在计划中',
      OfficialBookStatus.removed => '重新加入《${book.title}》',
      OfficialBookStatus.notAdded => '加入《${book.title}》',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(book.title, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          ),
          resolved == OfficialBookStatus.active
              ? const Text('已在计划中', style: TextStyle(fontSize: 12))
              : TextButton(onPressed: onAdd, child: Text(label)),
        ],
      ),
    );
  }
}

/// 版本选择项：上次选过的那版带勾，未选过默认落在完整版。
class _EditionOption extends StatelessWidget {
  const _EditionOption({
    required this.label,
    required this.detail,
    required this.selected,
  });

  final String label;
  final String detail;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(
          selected ? Icons.check_circle : Icons.circle_outlined,
          size: 18,
          color: selected ? scheme.primary : scheme.outline,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                selected ? '$label · 上次选择' : label,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              Text(
                detail,
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
