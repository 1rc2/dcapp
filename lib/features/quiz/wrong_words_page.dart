import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/failure.dart';
import '../../domain/entities/word_item.dart';
import '../../domain/repositories/study_overview.dart';
import '../common/status_views.dart';

/// 0.12 错词本：按词书筛选、按最近答错排序，一键重练或手动移出。
///
/// 错词口径与计划页 / 统计页同源：`word_item.last_review_correct = 0` 且未斩。
/// 移出只清「最近答错」标记，不改调度；之后再次答错会重新回流。
class WrongWordsPage extends ConsumerStatefulWidget {
  const WrongWordsPage({super.key});

  @override
  ConsumerState<WrongWordsPage> createState() => _WrongWordsPageState();
}

class _WrongEntry {
  const _WrongEntry({
    required this.item,
    required this.bookId,
    required this.bookName,
  });

  final WordItem item;
  final String bookId;
  final String bookName;
}

class _WrongWordsPageState extends ConsumerState<WrongWordsPage> {
  final _entries = <_WrongEntry>[];
  List<BookOverview> _books = const [];
  String? _bookFilter;
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final overviews = await ref
          .read(studyOverviewRepositoryProvider)
          .bookOverviews(now: ref.read(clockProvider).now());
      final repository = ref.read(wordItemRepositoryProvider);
      final entries = <_WrongEntry>[];
      for (final overview in overviews) {
        if (overview.wrongCount == 0) continue;
        final items = await repository.wrongWords(
          overview.book.id,
          limit: 200,
        );
        for (final item in items) {
          entries.add(
            _WrongEntry(
              item: item,
              bookId: overview.book.id,
              bookName: overview.book.name,
            ),
          );
        }
      }
      entries.sort((a, b) {
        final at = a.item.wrongAt?.millisecondsSinceEpoch ?? 0;
        final bt = b.item.wrongAt?.millisecondsSinceEpoch ?? 0;
        return bt.compareTo(at);
      });
      if (!mounted) return;
      setState(() {
        _books = overviews.where((book) => book.wrongCount > 0).toList();
        _entries
          ..clear()
          ..addAll(entries);
        if (_bookFilter != null &&
            !_books.any((book) => book.book.id == _bookFilter)) {
          _bookFilter = null;
        }
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<_WrongEntry> get _visible => _bookFilter == null
      ? _entries
      : _entries.where((entry) => entry.bookId == _bookFilter).toList();

  /// 多个词书有错词时，一键重练走跨书队列；只有一本时沿用单本错词模式。
  List<String> get _practiceBookIds =>
      (_bookFilter == null ? _books.map((book) => book.book.id) : [_bookFilter!])
          .toList(growable: false);

  void _startPractice() {
    final ids = _practiceBookIds;
    if (ids.isEmpty) return;
    if (ids.length > 1) {
      context.push('/quiz/wrong', extra: ids);
      return;
    }
    final id = ids.single;
    context.push('/quiz/$id?mode=wrong');
  }

  Future<void> _dismiss(_WrongEntry entry) async {
    try {
      await ref.read(wordItemRepositoryProvider).dismissWrongWord(entry.item.id);
      if (!mounted) return;
      setState(() {
        _entries.removeWhere((row) => row.item.id == entry.item.id);
      });
      ref.invalidate(studySummaryProvider);
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(bookOverviewProvider(entry.bookId));
      showToast(context, '已把「${entry.item.word}」移出错词本；再次答错会重新进入。');
      if (_entries.isEmpty) await _load();
    } on Object catch (error) {
      if (mounted) {
        showToast(context, error is AppFailure ? error.message : '操作失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('错词本')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: Builder(
          builder: (context) {
            if (_loading) return const ListSkeleton(count: 4);
            if (_error != null) {
              return ErrorBlock(
                message: '错词本读取失败。',
                details: _error,
                onRetry: _load,
              );
            }
            if (_entries.isEmpty) {
              return ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  EmptyState(
                    icon: Icons.task_alt,
                    title: '错词本是空的',
                    message: '答错的词会自动进来，答对 2 次后自动离开。'
                        '也可以在这里对某个词点「移出」，之后再次答错会重新进入。',
                    primaryLabel: '去今日计划',
                    onPrimary: () => context.go('/plan'),
                  ),
                ],
              );
            }
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '共 ${_visible.length} 个错词'
                        '${_bookFilter == null ? '' : '（已筛选）'}',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '按最近答错排序。错词数与计划页、统计页同一口径。',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        key: const ValueKey('practice-wrong-words'),
                        onPressed: _visible.isEmpty ? null : _startPractice,
                        icon: const Icon(Icons.replay),
                        label: Text(
                          _practiceBookIds.length > 1
                              ? '重练全部错词（${_practiceBookIds.length} 本）'
                              : '重练错词',
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      _BookChip(
                        label: '全部 ${_entries.length}',
                        selected: _bookFilter == null,
                        onTap: () => setState(() => _bookFilter = null),
                      ),
                      for (final book in _books)
                        _BookChip(
                          label: '${book.book.name} ${book.wrongCount}',
                          selected: _bookFilter == book.book.id,
                          onTap: () =>
                              setState(() => _bookFilter = book.book.id),
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                for (final entry in _visible) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      entry.item.word,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    entry.bookName,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                entry.item.primaryDefinition?.text ??
                                    '（暂无释义）',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () => _dismiss(entry),
                          child: const Text('移出'),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _BookChip extends StatelessWidget {
  const _BookChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
      ),
    );
  }
}
