import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/providers.dart';
import '../../domain/study/test_records.dart';
import '../common/status_views.dart';

/// 0.14 测试局历史成绩：独立表，按完成时间倒序。
class TestHistoryPage extends ConsumerWidget {
  const TestHistoryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(testHistoryProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('测试历史')),
      body: history.when(
        loading: () => const ListSkeleton(count: 4),
        error: (error, stack) => ErrorBlock(
          message: '测试历史读取失败。',
          details: error,
          onRetry: () => ref.invalidate(testHistoryProvider),
        ),
        data: (sessions) {
          if (sessions.isEmpty) {
            return EmptyState(
              icon: Icons.history_edu_outlined,
              title: '还没有测试记录',
              message: '测试局不会影响日常学习，随时可以来测一局。',
              primaryLabel: '去测试',
              onPrimary: () => context.pushReplacement('/test'),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            itemCount: sessions.length,
            separatorBuilder: (context, index) => const SizedBox(height: 8),
            itemBuilder: (context, index) => _SessionTile(session: sessions[index]),
          );
        },
      ),
    );
  }
}

class _SessionTile extends ConsumerWidget {
  const _SessionTile({required this.session});

  final TestSessionRecord session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: ListTile(
        title: Text(session.bookName.isEmpty ? '测试' : session.bookName),
        subtitle: Text(
          '${_formatDate(session.finishedAt ?? session.createdAt)} · '
          '${session.questionCount} 题 · 答对 ${session.correctCount}',
          style: const TextStyle(fontSize: 12),
        ),
        trailing: Text(
          '${(session.accuracy * 100).round()}%',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: session.accuracy >= 0.6 ? scheme.primary : scheme.error,
          ),
        ),
        onTap: () => _showDetail(context, ref),
      ),
    );
  }

  Future<void> _showDetail(BuildContext context, WidgetRef ref) async {
    try {
      final answers = await ref
          .read(testRecordRepositoryProvider)
          .answersFor(session.id);
      if (!context.mounted) return;
      final wrong = answers.where((answer) => !answer.correct).toList();
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheetContext) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.7,
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              children: [
                Text(
                  '${session.bookName} · ${(session.accuracy * 100).round()}%',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${answers.length} 题 · 答错 ${wrong.length} 题',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(sheetContext).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                if (wrong.isEmpty)
                  const Text('这次没有错题。')
                else
                  for (final answer in wrong)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(answer.word),
                      subtitle: Text(
                        '正确答案：${answer.correctText} · '
                        '你的答案：${answer.chosen}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
              ],
            ),
          ),
        ),
      );
    } on Object catch (error) {
      if (context.mounted) showToast(context, '读取详情失败：$error');
    }
  }

  static String _formatDate(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')} '
      '${date.hour.toString().padLeft(2, '0')}:'
      '${date.minute.toString().padLeft(2, '0')}';
}
