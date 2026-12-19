import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../domain/study/test_quiz.dart';
import '../common/status_views.dart';
import 'test_quiz_controller.dart';

/// 0.14 测试局：一题一词，只判对错，不写学习进度与调度。
class TestQuizPage extends ConsumerStatefulWidget {
  const TestQuizPage({
    super.key,
    required this.bookId,
    required this.questionCount,
  });

  final String bookId;
  final int questionCount;

  @override
  ConsumerState<TestQuizPage> createState() => _TestQuizPageState();
}

class _TestQuizPageState extends ConsumerState<TestQuizPage> {
  late final TestQuizController _controller;
  final TextEditingController _spelling = TextEditingController();
  bool _navigated = false;

  @override
  void initState() {
    super.initState();
    _controller = TestQuizController(
      ref: ref,
      bookId: widget.bookId,
      requestedQuestions: widget.questionCount,
    );
    _controller.addListener(_onChanged);
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onChanged)
      ..dispose();
    _spelling.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (_controller.phase == TestPhase.question) {
      _spelling.clear();
    }
    if (_controller.phase == TestPhase.finished && !_navigated) {
      _navigated = true;
      final result = _controller.buildResult();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          context.pushReplacement('/test/result', extra: result);
        }
      });
    }
  }

  Future<void> _exit() async {
    if (_controller.answered == 0) {
      Navigator.pop(context);
      return;
    }
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('结束本次测试？'),
        content: const Text('测试局不会写学习进度；现在离开不会记录本次成绩。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('结束'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _exit();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(onPressed: _exit, icon: const Icon(Icons.close)),
          title: Text(
            _controller.bookName.isEmpty
                ? '测试'
                : '测试 · ${_controller.bookName}',
            style: const TextStyle(fontSize: 16),
          ),
        ),
        body: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => _buildBody(context),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final controller = _controller;
    if (controller.phase == TestPhase.loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('正在抽题…'),
          ],
        ),
      );
    }
    if (controller.phase == TestPhase.error) {
      return EmptyState(
        icon: Icons.quiz_outlined,
        title: '暂时没法出题',
        message: controller.errorMessage ?? '测试题生成失败。',
        primaryLabel: '重试',
        onPrimary: () => controller.load(),
        secondaryLabel: '返回',
        onSecondary: () => Navigator.pop(context),
      );
    }

    final question = controller.current;
    if (question == null) {
      return const Center(child: Text('正在生成结果…'));
    }
    final scheme = Theme.of(context).colorScheme;
    final feedback = controller.showingFeedback;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      children: [
        Row(
          children: [
            Text(
              '第 ${controller.progressIndex}/${controller.total} 题',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: controller.total == 0
                      ? 0
                      : controller.progressIndex / controller.total,
                  minHeight: 5,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              _kindLabel(question),
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: 8),
        NoticeBar(
          message: '测试模式：不影响复习计划与错词本。',
          severity: NoticeSeverity.info,
        ),
        if (controller.notice != null)
          NoticeBar(
            message: controller.notice!,
            severity: NoticeSeverity.info,
          ),
        const SizedBox(height: 16),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _prompt(question),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              Text(
                _stem(question),
                style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
              ),
              if (question.item.phonetic?.isNotEmpty ?? false)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    question.item.phonetic!,
                    style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (question.isSpelling)
          _SpellingInput(
            controller: _spelling,
            enabled: !feedback,
            onSubmit: controller.submitSpelling,
          )
        else
          for (final option in question.options)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _OptionButton(
                text: option,
                state: _optionState(controller, question, option),
                onTap: feedback ? null : () => controller.answerChoice(option),
              ),
            ),
        if (controller.actionError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              controller.actionError!,
              style: TextStyle(fontSize: 12, color: scheme.error),
            ),
          ),
        if (feedback) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: (controller.isCorrect ? Colors.green : scheme.error)
                  .withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  controller.isCorrect ? '答对了' : '答错了',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: controller.isCorrect ? Colors.green.shade800 : scheme.error,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  controller.isCorrect
                      ? '正确答案：${question.correctText}'
                      : '正确答案：${question.correctText}'
                          '（你选的是「${controller.feedbackChosen}」）',
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('test-next'),
            onPressed: controller.phase == TestPhase.feedback
                ? controller.advance
                : null,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            child: Text(controller.isLast ? '查看结果' : '下一题'),
          ),
        ],
      ],
    );
  }

  static _OptionState _optionState(
    TestQuizController controller,
    TestQuestion question,
    String option,
  ) {
    if (!controller.showingFeedback) return _OptionState.idle;
    if (option == question.correctText) return _OptionState.correct;
    if (option == controller.feedbackChosen) return _OptionState.wrong;
    return _OptionState.idle;
  }

  static String _kindLabel(TestQuestion question) => switch (question.kind) {
        TestQuestionKind.wordToDefinition => '看词选义',
        TestQuestionKind.definitionToWord => '看义选词',
        TestQuestionKind.spelling => '拼写',
      };

  static String _prompt(TestQuestion question) => switch (question.kind) {
        TestQuestionKind.wordToDefinition => '选出正确的中文释义',
        TestQuestionKind.definitionToWord => '根据释义选出单词',
        TestQuestionKind.spelling => '根据释义拼写单词',
      };

  static String _stem(TestQuestion question) => switch (question.kind) {
        TestQuestionKind.wordToDefinition => question.item.word,
        TestQuestionKind.definitionToWord => question.correctText,
        TestQuestionKind.spelling => question.correctText,
      };
}

enum _OptionState { idle, correct, wrong }

class _OptionButton extends StatelessWidget {
  const _OptionButton({
    required this.text,
    required this.state,
    required this.onTap,
  });

  final String text;
  final _OptionState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, border, foreground) = switch (state) {
      _OptionState.correct => (
          Colors.green.withValues(alpha: 0.12),
          Colors.green,
          Colors.green.shade900,
        ),
      _OptionState.wrong => (
          scheme.errorContainer,
          scheme.error,
          scheme.onErrorContainer,
        ),
      _OptionState.idle => (Colors.white, scheme.outlineVariant, scheme.onSurface),
    };
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: background,
          border: Border.all(color: border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(text, style: TextStyle(fontSize: 15, color: foreground)),
      ),
    );
  }
}

class _SpellingInput extends StatelessWidget {
  const _SpellingInput({
    required this.controller,
    required this.enabled,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final bool enabled;
  final ValueChanged<String> onSubmit;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        TextField(
          controller: controller,
          enabled: enabled,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.done,
          onSubmitted: (value) {
            if (enabled) onSubmit(value);
          },
          decoration: const InputDecoration(
            labelText: '拼写单词',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        FilledButton(
          onPressed: enabled ? () => onSubmit(controller.text) : null,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
          child: const Text('提交'),
        ),
      ],
    );
  }
}
