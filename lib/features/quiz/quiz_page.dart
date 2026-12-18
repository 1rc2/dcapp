import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../domain/study/question_policy.dart';
import '../common/source_tag.dart';
import '../common/status_views.dart';
import 'quiz_controller.dart';
import 'quiz_models.dart';

/// P11 刷题：全屏、无 Tab；一题只判定一次，答错即揭晓，不提供重试。
class QuizPage extends ConsumerStatefulWidget {
  const QuizPage({super.key, required this.bookId, this.mode = QuizMode.today});

  final String bookId;
  final QuizMode mode;

  @override
  ConsumerState<QuizPage> createState() => _QuizPageState();
}

class _QuizPageState extends ConsumerState<QuizPage>
    with WidgetsBindingObserver {
  late final QuizController _controller;
  bool _navigated = false;
  bool _resumePrompted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = QuizController(
      ref: ref,
      bookId: widget.bookId,
      mode: widget.mode,
    );
    _controller.addListener(_onChanged);
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller
      ..removeListener(_onChanged)
      ..dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !_resumePrompted &&
        _controller.answered > 0 &&
        _controller.phase != QuizPhase.finished) {
      _resumePrompted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final resume = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('继续本局？'),
            content: Text(
              '已答 ${_controller.answered}/${_controller.total} 题，进度已经记下了。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('结束本局'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('继续'),
              ),
            ],
          ),
        );
        if (resume == false && mounted) {
          _invalidateOverview();
          context.go('/plan');
        }
      });
    }
  }

  /// 已作答就会写流水、改调度，所以离开本局（不管是否答完）都要让计划/统计重新取数。
  void _invalidateOverview() {
    ref.invalidate(studySummaryProvider);
    ref.invalidate(booksOverviewProvider);
    ref.invalidate(bookOverviewProvider(widget.bookId));
    ref.invalidate(officialBookCardsProvider);
  }

  void _onChanged() {
    if (_controller.phase == QuizPhase.finished && !_navigated) {
      _navigated = true;
      // 一局结束就把计划/统计/词书卡片的缓存全部作废：
      // 否则返回计划页看到的还是开局前的数字（tab 页在 Shell 里一直活着）。
      _invalidateOverview();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          context.pushReplacement(
            '/quiz/${widget.bookId}/summary',
            extra: _controller.buildResult(),
          );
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
        title: const Text('结束本局？'),
        content: Text(
          '已记录 ${_controller.answered} 题的作答，剩下 ${_controller.total - _controller.answered} 题留在今天。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('结束本局'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) {
      _invalidateOverview();
      context.go('/plan');
    }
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
                ? '刷题'
                : '刷题 · ${_controller.bookName}',
            style: const TextStyle(fontSize: 16),
          ),
          actions: [
            TextButton(
              onPressed: () => showToast(context, '如果释义有误，可以在词书详情里编辑这条释义。'),
              child: const Text('…'),
            ),
          ],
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
    if (controller.phase == QuizPhase.loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('正在准备题目…（本地生成，通常 < 1 秒）'),
          ],
        ),
      );
    }
    if (controller.phase == QuizPhase.error) {
      final message = controller.errorMessage ?? '题目生成失败。';
      return EmptyState(
        icon: Icons.quiz_outlined,
        title: '暂时没法出题',
        message: message,
        primaryLabel: message.contains('释义') ? '去补释义' : '去追加单词',
        onPrimary: () => context.go('/books/${widget.bookId}?filter=missing'),
        secondaryLabel: '返回计划',
        onSecondary: () => context.go('/plan'),
      );
    }

    final card = controller.card;
    if (card == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final showFeedback = controller.phase == QuizPhase.feedback;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      children: [
        Row(
          children: [
            Text(
              '${controller.progressIndex}/${controller.total}',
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
              controller.questionLabel,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
        if (controller.speechNotice != null)
          NoticeBar(
            message: controller.speechNotice!,
            severity: NoticeSeverity.info,
          ),
        const SizedBox(height: 24),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
          ),
          child: _QuestionContent(controller: controller),
        ),
        const SizedBox(height: 20),
        if (controller.isSpelling)
          _SpellingInput(
            key: ValueKey('spell-${controller.card?.item.id}'),
            controller: controller,
          )
        else
          for (final option in controller.options)
            KeyedSubtree(
              key: ValueKey('option-$option'),
              child: _OptionTile(
                text: option,
                state: _optionState(controller, option),
                onTap: controller.canAnswer
                    ? () => controller.answer(option)
                    : null,
              ),
            ),
        if (controller.actionError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              controller.actionError!,
              style: TextStyle(color: scheme.error, fontSize: 12),
            ),
          ),
        if (showFeedback) ...[
          const SizedBox(height: 12),
          _FeedbackPanel(controller: controller),
          if (controller.spellingHint != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                controller.spellingHint!,
                style: TextStyle(fontSize: 12, color: scheme.primary),
              ),
            ),
          const SizedBox(height: 8),
          TextButton(onPressed: controller.advance, child: const Text('继续')),
        ],
      ],
    );
  }

  _OptionState _optionState(QuizController controller, String option) {
    if (controller.phase != QuizPhase.feedback) return _OptionState.idle;
    if (option == controller.correctOption) return _OptionState.correct;
    if (option == controller.chosenOption) return _OptionState.wrong;
    return _OptionState.disabled;
  }
}

enum _OptionState { idle, correct, wrong, disabled }

class _QuestionContent extends StatelessWidget {
  const _QuestionContent({required this.controller});

  final QuizController controller;

  @override
  Widget build(BuildContext context) {
    final card = controller.card!;
    final scheme = Theme.of(context).colorScheme;
    if (card.type == QuestionType.listening) {
      return Column(
        children: [
          IconButton.filledTonal(
            onPressed: controller.replay,
            iconSize: 36,
            icon: const Icon(Icons.volume_up),
          ),
          const SizedBox(height: 8),
          if (card.item.phonetic != null)
            Text(
              '/${card.item.phonetic}/',
              style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
            ),
          const SizedBox(height: 8),
          Text(
            '听发音，选出正确的单词',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    if (card.type == QuestionType.spelling) {
      final text = card.item.primaryDefinition?.text ?? '';
      final word = card.item.word;
      return Column(
        children: [
          Text(
            text.length > 40 ? '${text.substring(0, 40)}…' : text,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 19,
              height: 1.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '看释义拼出单词 · 首字母 '
            '${word.isEmpty ? '' : word.substring(0, 1)} · ${word.length} 个字母',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    if (card.type == QuestionType.definitionToWord) {
      final text = card.item.primaryDefinition?.text ?? '';
      return Column(
        children: [
          Text(
            text.length > 30 ? '${text.substring(0, 30)}…' : text,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 19,
              height: 1.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '选出对应的单词',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    return Column(
      children: [
        Text(
          card.item.word,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w700),
        ),
        if (card.item.phonetic != null) ...[
          const SizedBox(height: 6),
          Text(
            '/${card.item.phonetic}/',
            style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
          ),
        ],
        const SizedBox(height: 8),
        Text(
          '选出正确释义',
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({required this.text, required this.state, this.onTap});

  final String text;
  final _OptionState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (border, background) = switch (state) {
      _OptionState.idle => (scheme.outlineVariant, Colors.white),
      _OptionState.correct => (
        const Color(0xFF2E7D32),
        const Color(0xFFE8F5E9),
      ),
      _OptionState.wrong => (scheme.error, const Color(0xFFFFEBEE)),
      _OptionState.disabled => (scheme.outlineVariant, const Color(0xFFF5F5F5)),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              border: Border.all(
                color: border,
                width: state == _OptionState.idle ? 1 : 1.5,
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              text,
              style: const TextStyle(fontSize: 15, height: 1.4),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpellingInput extends StatefulWidget {
  const _SpellingInput({super.key, required this.controller});

  final QuizController controller;

  @override
  State<_SpellingInput> createState() => _SpellingInputState();
}

class _SpellingInputState extends State<_SpellingInput> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _text.text.trim();
    if (value.isEmpty) return;
    widget.controller.submitSpelling(value);
  }

  @override
  Widget build(BuildContext context) {
    final canAnswer = widget.controller.canAnswer;
    return Column(
      children: [
        TextField(
          controller: _text,
          enabled: canAnswer,
          autofocus: true,
          autocorrect: false,
          // 关掉输入法联想与自动纠错：否则系统替用户改对拼写，判分就失去意义。
          enableSuggestions: false,
          smartQuotesType: SmartQuotesType.disabled,
          smartDashesType: SmartDashesType.disabled,
          textCapitalization: TextCapitalization.none,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: const InputDecoration(
            labelText: '拼写单词',
            hintText: '大小写、首尾空格不影响判分',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: canAnswer ? _submit : null,
            child: const Text('提交'),
          ),
        ),
      ],
    );
  }
}

class _FeedbackPanel extends StatelessWidget {
  const _FeedbackPanel({required this.controller});

  final QuizController controller;

  @override
  Widget build(BuildContext context) {
    final answer = controller.lastAnswer;
    final primary = answer?.card.item.primaryDefinition;
    final correct = answer?.correct ?? false;
    final scheme = Theme.of(context).colorScheme;
    if (correct) {
      final hesitated = controller.quality == 3;
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFFE8F5E9),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          hesitated
              ? '答对了 · 想了一下，下次 ${controller.nextIntervalDays} 天后'
              : '答对了 · 下次 ${controller.nextIntervalDays} 天后',
          style: const TextStyle(fontSize: 14, color: Color(0xFF1B5E20)),
        ),
      );
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEBEE),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '答错了。正确释义：',
            style: TextStyle(fontSize: 14, color: scheme.error),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                primary?.text ?? '',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (primary != null) SourceTag(source: primary.source),
            ],
          ),
          const SizedBox(height: 6),
          const Text('这个词已加入错词本，明天会再出现。', style: TextStyle(fontSize: 12)),
        ],
      ),
    );
  }
}
