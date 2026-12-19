import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../common/source_tag.dart';
import '../common/status_views.dart';
import 'test_models.dart';

/// 0.14 测试局结果：正确率 + 错题列表。
///
/// 错词**不会自动**进错词本；只有用户点「把这些词加入错词重练」，
/// 才调用仓储写 is_wrong（last_review_correct / wrong_at），且不改调度。
class TestResultPage extends ConsumerStatefulWidget {
  const TestResultPage({super.key, required this.result});

  final TestResult result;

  @override
  ConsumerState<TestResultPage> createState() => _TestResultPageState();
}

class _TestResultPageState extends ConsumerState<TestResultPage> {
  bool _adding = false;
  bool _added = false;

  Future<void> _addWrongToBook() async {
    final wrong = widget.result.wrongEntries;
    if (wrong.isEmpty || _adding || _added) return;
    setState(() => _adding = true);
    var added = 0;
    try {
      final repository = ref.read(wordItemRepositoryProvider);
      for (final entry in wrong) {
        await repository.markWrongForRetry(entry.wordItemId);
        added++;
      }
      _added = true;
      ref.invalidate(studySummaryProvider);
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(bookOverviewProvider(widget.result.bookId));
      ref.invalidate(officialBookCardsProvider);
      if (mounted) {
        showToast(context, '已把 $added 个错词加入错词本，可在错词本里重练。');
      }
    } on Object catch (error) {
      if (mounted) showToast(context, '加入错词本失败：$error');
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.result;
    final scheme = Theme.of(context).colorScheme;
    final minutes = result.elapsed.inMinutes;
    final seconds = result.elapsed.inSeconds % 60;

    return Scaffold(
      appBar: AppBar(
        title: const Text('测试结果'),
        automaticallyImplyLeading: false,
        actions: [
          TextButton(
            onPressed: () => context.push('/test/history'),
            child: const Text('历史成绩'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Center(
            child: Text(
              '${(result.accuracy * 100).round()}%',
              style: TextStyle(
                fontSize: 56,
                fontWeight: FontWeight.w800,
                color: scheme.primary,
              ),
            ),
          ),
          Center(
            child: Text(
              '${result.total} 题 · 答对 ${result.correct} · 答错 ${result.total - result.correct}',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ),
          Center(
            child: Text(
              '用时 $minutes 分 ${seconds.toString().padLeft(2, '0')} 秒',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 12),
          NoticeBar(
            message: result.saved
                ? '本次成绩已存入测试历史；没有改动任何学习进度与复习调度。'
                : '本次成绩没能写入测试历史（${result.saveError ?? '未知原因'}），'
                    '但下面的结果仍然有效。',
            severity: result.saved ? NoticeSeverity.info : NoticeSeverity.warning,
          ),
          if (result.isShort)
            NoticeBar(
              message: '这本书可用词不足，实际出了 ${result.total} 道题（选择 ${result.requestedQuestions} 道）。',
              severity: NoticeSeverity.info,
            ),
          const SizedBox(height: 12),
          if (result.wrongEntries.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  '全对，没有错题。这次测试不改动复习计划，日常练习照原计划进行。',
                  style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                ),
              ),
            )
          else ...[
            Text(
              '答错的词（${result.wrongEntries.length}）',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            for (final entry in result.wrongEntries)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            entry.word,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const Spacer(),
                          Text(
                            '你写/选：${entry.chosen}',
                            style: TextStyle(
                              fontSize: 11,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(entry.correctText, style: const TextStyle(fontSize: 14)),
                          if (entry.source != null) SourceTag(source: entry.source!),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const ValueKey('add-wrong-to-book'),
              onPressed: _adding || _added ? null : _addWrongToBook,
              icon: _adding
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(_added ? Icons.check : Icons.add_task_outlined),
              label: Text(
                _added
                    ? '已加入错词本'
                    : '把这些词加入错词重练（${result.wrongEntries.length}）',
              ),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '只有点这个按钮才会把错词加入错词本；不点就什么都不写。',
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ),
          ],
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: () => context.pushReplacement(
              '/test/${result.bookId}?count=${result.requestedQuestions}',
            ),
            child: Text('再测一次（${result.requestedQuestions} 题）'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () => context.pushReplacement('/test'),
            child: const Text('换词书 / 题量'),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => context.go('/plan'),
            child: const Text('返回计划'),
          ),
        ],
      ),
    );
  }
}
