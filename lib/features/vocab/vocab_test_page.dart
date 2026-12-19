import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/providers.dart';
import '../../domain/study/vocab_estimate.dart';
import '../common/status_views.dart';
import 'vocab_test_controller.dart';

/// 0.14 词汇量快速测评：6 档词频各抽 5 词，估算词汇量区间。
///
/// 只读内置词库、只写 vocab_test；不关联词书，不写调度与计划数据。
class VocabTestPage extends ConsumerStatefulWidget {
  const VocabTestPage({super.key});

  @override
  ConsumerState<VocabTestPage> createState() => _VocabTestPageState();
}

class _VocabTestPageState extends ConsumerState<VocabTestPage> {
  late final VocabTestController _controller;

  @override
  void initState() {
    super.initState();
    _controller = VocabTestController(ref: ref);
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('词汇量快速测评'),
        actions: [
          IconButton(
            tooltip: '说明',
            onPressed: () => _showExplain(context),
            icon: const Icon(Icons.help_outline),
          ),
        ],
      ),
      body: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) => _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    switch (_controller.phase) {
      case VocabPhase.loading:
        return const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('正在按词频抽题…'),
            ],
          ),
        );
      case VocabPhase.error:
        return EmptyState(
          icon: Icons.query_stats_outlined,
          title: '测评选不开',
          message: _controller.errorMessage ?? '未知错误。',
          primaryLabel: '重试',
          onPrimary: () => _controller.load(),
          secondaryLabel: '返回',
          onSecondary: () => Navigator.pop(context),
        );
      case VocabPhase.question:
        return _buildQuestion(context);
      case VocabPhase.result:
        return _buildResult(context);
    }
  }

  Widget _buildQuestion(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final word = _controller.current;
    if (word == null) return const SizedBox.shrink();
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        Row(
          children: [
            Text(
              '第 ${_controller.progressIndex}/${_controller.total} 个词',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: _controller.progress,
                  minHeight: 5,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '凭第一反应选择，不要查词。结果只是估算，不是考试分数。',
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 32),
        Center(
          child: Text(
            word.word,
            style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: Text(
            '这个词你认识吗？',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: 40),
        _AnswerButton(
          key: const ValueKey('vocab-known'),
          label: '认识',
          hint: '看到就知道意思',
          color: Colors.green,
          onTap: () => _controller.answer(VocabAnswer.known),
        ),
        const SizedBox(height: 12),
        _AnswerButton(
          key: const ValueKey('vocab-unsure'),
          label: '不确定',
          hint: '好像见过，但说不准',
          color: Colors.orange,
          onTap: () => _controller.answer(VocabAnswer.unsure),
        ),
        const SizedBox(height: 12),
        _AnswerButton(
          key: const ValueKey('vocab-unknown'),
          label: '不认识',
          hint: '完全没印象',
          color: scheme.error,
          onTap: () => _controller.answer(VocabAnswer.unknown),
        ),
      ],
    );
  }

  Widget _buildResult(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final estimate = _controller.estimate;
    if (estimate == null) return const SizedBox.shrink();
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        if (_controller.saveError != null)
          NoticeBar(
            message: '本次结果没能写入历史（${_controller.saveError}），但仍可查看下面的估算。',
            severity: NoticeSeverity.warning,
          ),
        Center(
          child: Text(
            '估计词汇量',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text(
            estimate.rangeLabel,
            key: const ValueKey('vocab-range'),
            style: TextStyle(
              fontSize: 40,
              fontWeight: FontWeight.w800,
              color: scheme.primary,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Center(
          child: Text(
            '估算区间 · 不是考试分数',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('掌握分布', style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _Metric(
                        label: '认识',
                        value: '${estimate.known}',
                        color: Colors.green,
                      ),
                    ),
                    Expanded(
                      child: _Metric(
                        label: '不确定',
                        value: '${estimate.unsure}',
                        color: Colors.orange,
                      ),
                    ),
                    Expanded(
                      child: _Metric(
                        label: '不认识',
                        value: '${estimate.unknown}',
                        color: scheme.error,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                for (final band in estimate.bands)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                band.band.label,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            Text(
                              '认识 ${band.known}/${band.answered} · '
                              '${(band.mastery * 100).round()}%',
                              style: TextStyle(
                                fontSize: 11,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: band.mastery,
                            minHeight: 6,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        NoticeBar(
          message:
              '怎么算的：每档「认识」记 1 分、「不确定」记 0.5 分，'
              '乘该档在内置词库里的词数后求和，再给 ±10% 的区间。'
              '样本只有 30 个词，结果仅供纵向对比，不是考试或证书分数。',
          severity: NoticeSeverity.info,
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () => _controller.retake(),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          child: const Text('再测一次（重新抽词）'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: () => context.go('/books'),
          child: const Text('返回词书'),
        ),
        const SizedBox(height: 8),
        _HistorySection(),
      ],
    );
  }

  Future<void> _showExplain(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('关于词汇量测评'),
        content: const SingleChildScrollView(
          child: Text(
            '从内置词库按词频分 6 档，每档随机抽 5 个词，共 30 个词。\n\n'
            '看到单词后按第一反应选「认识 / 不确定 / 不认识」。\n\n'
            '结果是一个估算区间，用于观察自己的变化，不是考试分数，'
            '也不代表任何官方词汇量认证。\n\n'
            '测评不会写词书、复习计划或调度数据；'
            '只保留最近 5 次结果，方便对比。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }
}

class _AnswerButton extends StatelessWidget {
  const _AnswerButton({
    super.key,
    required this.label,
    required this.hint,
    required this.color,
    required this.onTap,
  });

  final String label;
  final String hint;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: color,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: color),
            ],
          ),
        ),
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: color),
        ),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 最近 5 次测评（与本次结果共用同一张表）。
class _HistorySection extends ConsumerWidget {
  const _HistorySection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(vocabHistoryProvider);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        const Text('最近 5 次', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        history.when(
          loading: () => const Text('正在读取历史…', style: TextStyle(fontSize: 12)),
          error: (error, stack) => Text(
            '历史读取失败：$error',
            style: TextStyle(fontSize: 12, color: scheme.error),
          ),
          data: (records) {
            if (records.isEmpty) {
              return Text(
                '还没有历史记录。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              );
            }
            return Column(
              children: [
                for (final record in records.take(5))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(record.rangeLabel),
                    subtitle: Text(
                      '${_formatDate(record.takenAt)} · '
                      '认识 ${record.known} / 不确定 ${record.unsure} / '
                      '不认识 ${record.unknown}',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  static String _formatDate(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')} '
      '${date.hour.toString().padLeft(2, '0')}:'
      '${date.minute.toString().padLeft(2, '0')}';
}
