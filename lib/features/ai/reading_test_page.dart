import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/ai_providers.dart';
import '../../domain/ai/ai_failure.dart';
import '../../domain/ai/ai_provider.dart';
import '../../domain/ai/reading_test.dart';
import '../common/status_views.dart';
import 'ai_guide.dart';
import 'reading_highlight.dart';

/// A3 AI 阅读测试：参数 → 生成（6 项校验，不合格重试 1 次）→ 答题 → 结果。
///
/// 只写 `reading_test_record`：不写 memory_level / ef / interval / next_review /
/// is_wrong，也不写 review_log。
class ReadingTestPage extends ConsumerStatefulWidget {
  const ReadingTestPage({super.key, this.bookId});

  final String? bookId;

  @override
  ConsumerState<ReadingTestPage> createState() => _ReadingTestPageState();
}

enum _Stage { params, generating, questions, result }

class _ReadingTestPageState extends ConsumerState<ReadingTestPage> {
  int _wordCount = defaultReadingWordCount;
  ReadingDifficulty _difficulty = ReadingDifficulty.standard;

  List<ReadingWordCandidate> _candidates = const [];
  int _learnedTotal = 0;
  int _offset = 0;
  bool _loadingWords = true;
  Object? _wordError;

  _Stage _stage = _Stage.params;
  ReadingTestSet? _set;
  String _model = '';
  int _promptVersion = readingPromptVersion;
  int _durationMs = 0;
  String? _generationError;
  AiCallException? _failure;

  List<int?> _answers = const [];
  int _correctCount = 0;
  String? _saveError;
  List<ReadingWordCandidate> _usedWords = const [];

  @override
  void initState() {
    super.initState();
    _loadWords();
  }

  int get _effectiveCount =>
      _wordCount < _candidates.length ? _wordCount : _candidates.length;

  Future<void> _loadWords() async {
    setState(() {
      _loadingWords = true;
      _wordError = null;
    });
    try {
      final source = ref.read(readingWordSourceProvider);
      final total = await source.learnedWordCount();
      final picked = await source.pick(count: 20, offset: _offset);
      if (!mounted) return;
      setState(() {
        _learnedTotal = total;
        _candidates = picked;
        _loadingWords = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _wordError = error;
        _loadingWords = false;
      });
    }
  }

  Future<void> _nextBatch() async {
    _offset += 20;
    await _loadWords();
  }

  Future<void> _generate() async {
    final words = _candidates.take(_effectiveCount).toList(growable: false);
    if (words.isEmpty) return;

    setState(() {
      _stage = _Stage.generating;
      _generationError = null;
      _failure = null;
      _saveError = null;
    });

    try {
      final availability = await ref.read(aiAvailabilityProvider.future);
      if (!mounted) return;
      if (!availability.ready) {
        setState(() {
          _stage = _Stage.params;
          _generationError = 'AI 配置不可用：${availability.missingReason}';
        });
        return;
      }
      final config = availability.config!;
      String key;
      try {
        key = await ref
                .read(aiProviderRepositoryProvider)
                .readKey(config) ??
            '';
      } on AiKeyUnavailable catch (error) {
        if (!mounted) return;
        setState(() {
          _stage = _Stage.params;
          _generationError = error.message;
        });
        return;
      }
      if (key.trim().isEmpty) {
        setState(() {
          _stage = _Stage.params;
          _generationError = '本机没有保存 API Key，请重新填写。';
        });
        return;
      }

      final stopwatch = Stopwatch()..start();
      final memoryDigest = await ref.read(aiMemoryServiceProvider).digest();
      final generation = await ref
          .read(readingTestServiceProvider)
          .generate(
            baseUrl: config.baseUrl,
            apiKey: key,
            model: config.model,
            words: words,
            difficulty: _difficulty,
            memoryDigest: memoryDigest,
          );
      stopwatch.stop();
      if (!mounted) return;
      setState(() {
        _set = generation.set;
        _model = generation.model;
        _promptVersion = generation.promptVersion;
        _durationMs = stopwatch.elapsedMilliseconds;
        _answers = List<int?>.filled(generation.set.questions.length, null);
        _usedWords = words;
        _stage = _Stage.questions;
      });
    } on ReadingTestRejected catch (error) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.params;
        _generationError = ReadingTestRejected.message;
      });
      debugPrint('阅读测试整篇丢弃：${error.issues}');
    } on AiCallException catch (error) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.params;
        _failure = error;
        _generationError = error.kind == AiFailureKind.timeout
            ? '生成超时，可以少选几个词再试。'
            : error.message;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.params;
        _generationError = '生成失败：$error';
      });
    }
  }

  Future<void> _submit() async {
    final set = _set;
    if (set == null) return;
    final answers = <int, int>{};
    var correct = 0;
    for (var i = 0; i < set.questions.length; i++) {
      final answer = _answers[i];
      if (answer == null) return;
      answers[i] = answer;
      if (answer == set.questions[i].answerIndex) correct++;
    }
    final score = correct / set.questions.length;
    setState(() {
      _correctCount = correct;
      _saveError = null;
    });
    try {
      await ref
          .read(readingTestRepositoryProvider)
          .save(
            ReadingRecordDraft(
              bookId: widget.bookId,
              wordIds: _usedWords
                  .map((word) => word.wordItemId)
                  .toList(growable: false),
              set: set,
              answers: answers,
              score: score,
              model: _model,
              promptVersion: _promptVersion,
              durationMs: _durationMs,
            ),
          );
    } on Object catch (error) {
      if (mounted) setState(() => _saveError = '记录保存失败（不影响本次结果）：$error');
    }
    if (!mounted) return;
    setState(() => _stage = _Stage.result);
  }

  void _redo() {
    setState(() {
      _answers = List<int?>.filled(_set?.questions.length ?? 0, null);
      _correctCount = 0;
      _stage = _Stage.questions;
    });
  }

  @override
  Widget build(BuildContext context) {
    final availability = ref.watch(aiAvailabilityProvider);
    return PopScope(
      // 答题中途返回会作废这一篇，先给确认（06 文档 A3.4）。
      canPop: _stage != _Stage.questions,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _confirmDiscardQuestion();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('AI 阅读测试')),
        body: availability.when(
          loading: () => const ListSkeleton(count: 3),
          error: (error, stack) => ErrorBlock(
            message: 'AI 配置读取失败。',
            details: error,
            onRetry: () => ref.invalidate(aiAvailabilityProvider),
          ),
          data: (value) {
            if (!value.ready) {
              return AiGuideCard(
                availability: value,
                onConfigure: () async {
                  await context.push('/settings/ai');
                  ref.invalidate(aiAvailabilityProvider);
                },
                onBack: () => context.pop(),
              );
            }
            return _buildBody();
          },
        ),
      ),
    );
  }

  Future<void> _confirmDiscardQuestion() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('这篇测试还没提交'),
        content: const Text('放弃后这一篇作废，不会写入阅读测试记录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('继续答题'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('放弃这篇'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) {
      setState(() {
        _stage = _Stage.params;
        _generationError = null;
      });
    }
  }

  Widget _buildBody() {
    if (_loadingWords) return const ListSkeleton(count: 3);
    if (_wordError != null) {
      return ErrorBlock(
        message: '学习记录读取失败，读不到可用于测试的单词。',
        details: _wordError,
        onRetry: _loadWords,
      );
    }
    if (_stage == _Stage.generating) return _buildGenerating();
    if (_stage == _Stage.questions) return _buildQuestions();
    if (_stage == _Stage.result) return _buildResult();
    return _buildParams();
  }

  Widget _buildGenerating() {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('正在生成阅读短文与题目…'),
          SizedBox(height: 6),
          Text('最多等 180 秒；不合格会自动重试 1 次。', style: TextStyle(fontSize: 12)),
        ],
      ),
    );
  }

  Widget _buildParams() {
    final scheme = Theme.of(context).colorScheme;
    if (_learnedTotal < 5) {
      return EmptyState(
        icon: Icons.menu_book_outlined,
        title: '还不够 5 个已学词',
        message: '至少先学 5 个词才能测。学过的词会成为阅读测试的出题来源。',
        primaryLabel: '去学习',
        onPrimary: () => context.go('/plan'),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (_generationError != null)
          NoticeBar(
            message: _generationError!,
            severity: NoticeSeverity.error,
            actionLabel: _failure != null && _failure!.kind.isConfigProblem
                ? '去配置'
                : '重试',
            onAction: _failure != null && _failure!.kind.isConfigProblem
                ? () async {
                    await context.push('/settings/ai');
                    ref.invalidate(aiAvailabilityProvider);
                  }
                : _generate,
          ),
        const Text('词量', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          children: [
            for (final count in readingWordCountOptions)
              ChoiceChip(
                label: Text('$count'),
                selected: _wordCount == count,
                onSelected: (_) => setState(() => _wordCount = count),
              ),
          ],
        ),
        const SizedBox(height: 16),
        const Text('难度', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        SegmentedButton<ReadingDifficulty>(
          segments: [
            for (final difficulty in ReadingDifficulty.values)
              ButtonSegment(
                value: difficulty,
                label: Text(difficulty.label),
              ),
          ],
          selected: {_difficulty},
          onSelectionChanged: (selection) =>
              setState(() => _difficulty = selection.first),
        ),
        const SizedBox(height: 6),
        Text(
          '句长上限 ${_difficulty.sentenceWordLimit} 词；文章约 ${targetPassageWords(_effectiveCount)} 词（±20%）。',
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Text(
              '本次用到的词（$_effectiveCount/${_candidates.length}）',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            TextButton(
              onPressed: _nextBatch,
              child: const Text('换一组词'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final word in _candidates.take(_effectiveCount))
              Chip(
                label: Text(word.word),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
        if (_effectiveCount < _wordCount)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '已学词只够 $_effectiveCount 个，本次按 $_effectiveCount 个出题。',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 8),
        Text(
          '只从已学或近 7 天作答过的词里选，优先半熟词。'
          '生成的短文必须包含以上全部单词；题目不合格会自动重试一次，仍不合格就整篇丢弃。',
          style: TextStyle(fontSize: 12, height: 1.5, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _effectiveCount == 0 ? null : _generate,
          icon: const Icon(Icons.auto_awesome),
          label: const Text('生成阅读测试'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
        ),
        const SizedBox(height: 8),
        Text(
          '测试结果只保存在本机「阅读测试记录」里，不会改变复习计划、掌握分或错词。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _buildQuestions() {
    final set = _set!;
    final allAnswered = _answers.every((answer) => answer != null);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        _PassageCard(passage: set.passage),
        const SizedBox(height: 12),
        for (var i = 0; i < set.questions.length; i++) ...[
          _QuestionCard(
            index: i,
            question: set.questions[i],
            selected: _answers[i],
            onSelected: (value) => setState(() {
              final next = List<int?>.from(_answers);
              next[i] = value;
              _answers = next;
            }),
          ),
          const SizedBox(height: 12),
        ],
        FilledButton(
          onPressed: allAnswered ? _submit : null,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          child: Text(allAnswered ? '提交答案' : '答完所有题目后提交'),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => setState(() => _stage = _Stage.params),
          child: const Text('放弃这篇，重新选词'),
        ),
      ],
    );
  }

  Widget _buildResult() {
    final set = _set!;
    final scheme = Theme.of(context).colorScheme;
    final total = set.questions.length;
    final rate = total == 0 ? 0 : (_correctCount / total * 100).round();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: scheme.primaryContainer.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '得分 $_correctCount/$total',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text('正确率 $rate% · 用时 ${(_durationMs / 1000).round()} 秒'),
              const SizedBox(height: 4),
              Text(
                '只记录本次阅读测试，没有改变复习计划与错词。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (_saveError != null) ...[
          const SizedBox(height: 8),
          NoticeBar(message: _saveError!, severity: NoticeSeverity.warning),
        ],
        const SizedBox(height: 12),
        _PassageCard(
          passage: set.passage,
          evidence: null,
        ),
        const SizedBox(height: 12),
        for (var i = 0; i < set.questions.length; i++)
          _ResultQuestion(
            index: i,
            question: set.questions[i],
            selected: _answers[i],
            passage: set.passage,
          ),
        const SizedBox(height: 12),
        const Text('给定词回看', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        for (final word in _usedWords)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${word.word} · ${word.definition}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  sentenceContaining(set.passage, word.word),
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _redo,
                child: const Text('重做这一篇'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: () async {
                  await _nextBatch();
                  if (!mounted) return;
                  setState(() {
                    _stage = _Stage.params;
                    _generationError = null;
                  });
                },
                child: const Text('换一组词'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        TextButton(
          onPressed: () => context.pop(),
          child: const Text('返回'),
        ),
      ],
    );
  }
}

class _PassageCard extends StatelessWidget {
  const _PassageCard({required this.passage, this.evidence});

  final String passage;
  final String? evidence;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final evidence = this.evidence?.trim();
    final spans = evidence == null
        ? <TextSpan>[TextSpan(text: passage)]
        : highlightEvidenceSpans(
            passage,
            evidence,
            highlightStyle: TextStyle(
              backgroundColor: const Color(0xFFFFF1A8),
              fontWeight: FontWeight.w600,
            ),
          );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: SelectableText.rich(
        TextSpan(
          style: const TextStyle(fontSize: 14, height: 1.6),
          children: spans,
        ),
      ),
    );
  }
}

class _QuestionCard extends StatelessWidget {
  const _QuestionCard({
    required this.index,
    required this.question,
    required this.selected,
    required this.onSelected,
  });

  final int index;
  final ReadingQuestion question;
  final int? selected;
  final ValueChanged<int> onSelected;

  static const _letters = ['A', 'B', 'C', 'D'];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${index + 1}. [${question.type.label}] ${question.stem}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < question.options.length; i++)
            InkWell(
              onTap: () => onSelected(i),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      selected == i
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 18,
                      color: selected == i ? scheme.primary : scheme.outline,
                    ),
                    const SizedBox(width: 8),
                    Text('${_letters[i]}. '),
                    Expanded(child: Text(question.options[i])),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ResultQuestion extends StatelessWidget {
  const _ResultQuestion({
    required this.index,
    required this.question,
    required this.selected,
    required this.passage,
  });

  final int index;
  final ReadingQuestion question;
  final int? selected;
  final String passage;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final correct = selected == question.answerIndex;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: correct
            ? const Color(0xFFE8F5E9)
            : scheme.errorContainer.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${index + 1}. ${correct ? '正确' : '答错'} · ${question.stem}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(
            selected == null
                ? '你没有作答'
                : '你的选择：${question.options[selected!]}',
            style: TextStyle(
              fontSize: 13,
              color: correct ? const Color(0xFF1B5E20) : scheme.error,
            ),
          ),
          Text(
            '正确项：${question.answer}',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          RichText(
            text: TextSpan(
              style: TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: scheme.onSurface,
              ),
              children: highlightEvidenceSpans(
                passage,
                question.evidence,
                highlightStyle: TextStyle(
                  backgroundColor: const Color(0xFFFFF1A8),
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '证据句已高亮',
            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
