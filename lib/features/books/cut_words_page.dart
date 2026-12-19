import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/failure.dart';
import '../../domain/entities/word_item.dart';
import '../common/status_views.dart';

/// 0.12「已斩」列表：斩词不删除词条，可随时撤销。
///
/// 斩词只写 word_item.cut_at：新词 / 复习 / 错词队列都会跳过它，
/// 词条、释义、SM-2 历史与统计全部保留，搜索也仍然能搜到（带「已斩」标签）。
class CutWordsPage extends ConsumerStatefulWidget {
  const CutWordsPage({super.key, required this.bookId});

  final String bookId;

  @override
  ConsumerState<CutWordsPage> createState() => _CutWordsPageState();
}

class _CutWordsPageState extends ConsumerState<CutWordsPage> {
  final _items = <WordItem>[];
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
      final items = await ref
          .read(wordItemRepositoryProvider)
          .cutWords(widget.bookId, limit: 500);
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(items);
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _undo(WordItem item) async {
    try {
      await ref.read(wordItemRepositoryProvider).setCut(item.id, cut: false);
      if (!mounted) return;
      setState(() => _items.removeWhere((row) => row.id == item.id));
      ref.invalidate(bookOverviewProvider(widget.bookId));
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(studySummaryProvider);
      showToast(context, '已恢复「${item.word}」，会重新进入学习队列。');
      if (_items.isEmpty) await _load();
    } on Object catch (error) {
      if (mounted) {
        showToast(context, error is AppFailure ? error.message : '撤销失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final overview = ref.watch(bookOverviewProvider(widget.bookId)).asData?.value;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          overview == null ? '已斩单词' : '《${overview.book.name}》· 已斩',
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: Builder(
          builder: (context) {
            if (_loading) return const ListSkeleton(count: 4);
            if (_error != null) {
              return ErrorBlock(
                message: '已斩列表读取失败。',
                details: _error,
                onRetry: _load,
              );
            }
            if (_items.isEmpty) {
              return ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  EmptyState(
                    icon: Icons.content_cut_outlined,
                    title: '还没有斩掉的词',
                    message: '在词书详情或刷题页把词标为「斩掉」，它就不会再出现在新词和复习里；'
                        '词条、历史和搜索都不受影响，随时可以撤销。',
                    primaryLabel: '返回词书',
                    onPrimary: () => context.go('/books/${widget.bookId}'),
                  ),
                ],
              );
            }
            return ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              itemCount: _items.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final item = _items[index];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.phonetic == null
                                  ? item.word
                                  : '${item.word}  /${item.phonetic}/',
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.primaryDefinition?.text ?? '（暂无释义）',
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: () => _undo(item),
                        child: const Text('撤销'),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
