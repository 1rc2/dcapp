import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../domain/repositories/study_overview.dart';
import '../common/status_views.dart';

/// 0.14 测试局入口：选词书 + 题量（10/20/30），只出题不写学习进度。
class TestSetupPage extends ConsumerStatefulWidget {
  const TestSetupPage({super.key});

  @override
  ConsumerState<TestSetupPage> createState() => _TestSetupPageState();
}

class _TestSetupPageState extends ConsumerState<TestSetupPage> {
  String? _bookId;
  int _count = 10;

  @override
  Widget build(BuildContext context) {
    final summary = ref.watch(studySummaryProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('测试局'),
        actions: [
          TextButton(
            onPressed: () => context.push('/test/history'),
            child: const Text('历史成绩'),
          ),
        ],
      ),
      body: summary.when(
        loading: () => const ListSkeleton(count: 3),
        error: (error, stack) => ErrorBlock(
          message: '词书读取失败。',
          details: error,
          onRetry: () => ref.invalidate(studySummaryProvider),
        ),
        data: (data) {
          if (data.books.isEmpty) {
            return EmptyState(
              icon: Icons.fact_check_outlined,
              title: '还没有词书',
              message: '测试局从词书里抽词，先导入一本词书。',
              primaryLabel: '去导入',
              onPrimary: () => context.go('/books'),
            );
          }
          final selected = _selectedBook(data.books);
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              NoticeBar(
                key: const ValueKey('test-mode-notice'),
                message:
                    '测试局只出题、只看对错：不写 SM-2、不计入今日进度、不进错词本。'
                    '结果页可以手动把错词加入错词重练。',
                severity: NoticeSeverity.info,
              ),
              const SizedBox(height: 12),
              const Text(
                '选择词书',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              for (final overview in data.books)
                _BookTile(
                  overview: overview,
                  selected: overview.book.id == selected.book.id,
                  onTap: () =>
                      setState(() => _bookId = overview.book.id),
                ),
              const SizedBox(height: 16),
              const Text(
                '题量',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              SegmentedButton<int>(
                key: const ValueKey('test-count'),
                segments: const [
                  ButtonSegment(value: 10, label: Text('10 题')),
                  ButtonSegment(value: 20, label: Text('20 题')),
                  ButtonSegment(value: 30, label: Text('30 题')),
                ],
                selected: {_count},
                showSelectedIcon: false,
                onSelectionChanged: (value) =>
                    setState(() => _count = value.first),
              ),
              const SizedBox(height: 8),
              Text(
                '共 ${selected.stats.total} 个词，随机抽题；'
                '可用词不足时会少于所选题量并提示。',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                key: const ValueKey('start-test'),
                onPressed: () => context.push(
                  '/test/${selected.book.id}?count=$_count',
                ),
                icon: const Icon(Icons.play_arrow),
                label: Text('开始 $_count 题测试'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => context.push('/test/history'),
                child: const Text('查看历史成绩'),
              ),
            ],
          );
        },
      ),
    );
  }

  BookOverview _selectedBook(List<BookOverview> books) {
    for (final overview in books) {
      if (overview.book.id == _bookId) return overview;
    }
    return books.first;
  }
}

class _BookTile extends StatelessWidget {
  const _BookTile({
    required this.overview,
    required this.selected,
    required this.onTap,
  });

  final BookOverview overview;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: selected ? scheme.primaryContainer.withValues(alpha: 0.4) : null,
      child: ListTile(
        onTap: onTap,
        leading: Icon(
          selected ? Icons.check_circle : Icons.circle_outlined,
          color: selected ? scheme.primary : scheme.onSurfaceVariant,
        ),
        title: Text(overview.book.name),
        subtitle: Text(
          '${overview.stats.total} 词 · 已学 ${overview.stats.learned} · '
          '错词 ${overview.wrongCount}',
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }
}
