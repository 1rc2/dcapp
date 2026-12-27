import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../domain/settings/learning_preferences.dart';
import '../../domain/study/question_policy.dart';
import '../../domain/study/study_session.dart';
import '../common/source_tag.dart';
import '../common/status_views.dart';
import '../common/word_content_panel.dart';
import 'quiz_controller.dart';
import 'quiz_models.dart';

/// P11 刷题：全屏、无 Tab；一题只判定一次，答错即揭晓，不提供重试。
class QuizPage extends ConsumerStatefulWidget {
  const QuizPage({
    super.key,
    required this.bookId,
    this.mode = QuizMode.today,
    this.wrongBookIds = const [],
  });

  final String bookId;
  final QuizMode mode;

  /// 0.12 错词本「重练全部」：跨书取错词；为空时只看 [bookId]。
  final List<String> wrongBookIds;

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
      wrongBookIds: widget.wrongBookIds,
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
          await _controller.discardProgress();
          if (!mounted) return;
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
    // 有没写成功的结算：先补一次，避免用户一退就把这次调度弄丢。
    if (_controller.hasFailedCommit) {
      await _controller.retryCommit();
      if (!mounted) return;
    }
    if (_controller.answered == 0) {
      Navigator.pop(context);
      return;
    }
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('结束本局？'),
        content: Text(
          '已结算 ${_controller.settledWords} 个词（已写进复习计划）。'
          '没结算的词不会改动进度，下次会重新排。',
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
      // 用户主动结束本局：清掉断点，下次重新按当前计划开局。
      await _controller.discardProgress();
      if (!mounted) return;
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
      // 今日新词配额用完时，唯一入口是计划页（不允许在别处临时加词）。
      if (controller.limitReached) {
        return EmptyState(
          icon: Icons.today_outlined,
          title: '今日新词已学完',
          message: message,
          primaryLabel: '去计划页调整',
          onPrimary: () => context.go('/plan'),
          secondaryLabel: '返回词书',
          onSecondary: () => context.go('/books/${widget.bookId}'),
        );
      }
      return EmptyState(
        icon: Icons.quiz_outlined,
        title: '暂时没法出题',
        message: message,
        primaryLabel: message.contains('释义') ? '去补释义' : '返回词书',
        onPrimary: () => context.go(
          message.contains('释义')
              ? '/books/${widget.bookId}?filter=missing'
              : '/books/${widget.bookId}',
        ),
        secondaryLabel: '返回计划',
        onSecondary: () => context.go('/plan'),
      );
    }

    final card = controller.displayCard;
    if (card == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final showFeedback = controller.phase == QuizPhase.feedback;

    final content = ListView(
      padding: EdgeInsets.fromLTRB(20, 4, 20, showFeedback ? 12 : 24),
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
              controller.questionLabel,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
        // 进度按题，副信息按词：小局不显示，避免拥挤（AC-828）。
        if (controller.showWordProgress)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '${controller.settledWords}/${controller.totalWords} 词',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          ),
        if (controller.speechNotice != null)
          NoticeBar(
            message: controller.speechNotice!,
            severity: NoticeSeverity.info,
          ),
        if (controller.aiNotice != null)
          NoticeBar(
            key: const ValueKey('ai-notice'),
            message: controller.aiNotice!,
            severity: NoticeSeverity.info,
          ),
        if (controller.resumeNotice != null)
          NoticeBar(
            key: const ValueKey('resume-notice'),
            message: controller.resumeNotice!,
            severity: NoticeSeverity.info,
          ),
        if (controller.truncationNotice != null)
          NoticeBar(
            message: controller.truncationNotice!,
            severity: NoticeSeverity.info,
          ),
        if (controller.deferNotice != null)
          NoticeBar(
            key: const ValueKey('defer-notice'),
            message: controller.deferNotice!,
            severity: NoticeSeverity.info,
            actionLabel: '去计划页',
            onAction: () => context.go('/plan'),
          ),
        if (controller.cutNotice != null)
          NoticeBar(
            key: const ValueKey('cut-notice'),
            message: controller.cutNotice!,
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
        // 0.12 提示阶梯：答错 1 次给首字母/释义片段，第 3 次是最后一次机会。
        if (controller.hintText != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: NoticeBar(
              key: const ValueKey('hint-ladder'),
              message: controller.hintText!,
              severity: NoticeSeverity.info,
            ),
          ),
        const SizedBox(height: 20),
        if (controller.isJudge)
          _JudgeButtons(controller: controller)
        else if (controller.isSpelling)
          _SpellingInput(
            key: ValueKey('spell-${controller.displayCard?.item.id}'),
            controller: controller,
          )
        else if (controller.isCloze)
          _ClozeInput(
            key: ValueKey('cloze-${controller.displayCard?.item.id}'),
            controller: controller,
          )
        else if (controller.isAiJudged)
          _AiAnswerInput(
            key: ValueKey('ai-${controller.displayCard?.item.id}'),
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
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    controller.actionError!,
                    style: TextStyle(color: scheme.error, fontSize: 12),
                  ),
                ),
                if (controller.hasFailedCommit)
                  TextButton(
                    onPressed: () => unawaited(controller.retryCommit()),
                    child: const Text('重试提交'),
                  ),
              ],
            ),
          ),
        if (showFeedback) ...[
          const SizedBox(height: 12),
          _FeedbackPanel(controller: controller),
          if (controller.canCutCurrent && !controller.currentWordCut)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('cut-current-word'),
                onPressed: () => unawaited(controller.cutCurrentWord()),
                icon: const Icon(Icons.content_cut, size: 18),
                label: const Text('斩掉这个词（不再出现）'),
              ),
            ),
        ],
      ],
    );

    // 0.14.1：反馈态的「继续」固定在底部安全区之上，题面/选项/解析独立滚动，
    // 释义再长、屏幕再小也不会把按钮顶出视口。
    final body = Column(
      children: [
        Expanded(child: content),
        if (showFeedback) _FeedbackActionBar(controller: controller),
      ],
    );

    if (!showFeedback) return body;
    // 键盘 Enter / 空格 = 采用当前高亮档位，省一次点击（10 §2.1）。
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): () =>
            unawaited(controller.advance()),
        const SingleActivator(LogicalKeyboardKey.space): () =>
            unawaited(controller.advance()),
      },
      child: Focus(autofocus: true, child: body),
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

/// 题面喇叭：播放中显示进度，语音不可用时自动隐藏。
class _SpeakButton extends StatelessWidget {
  const _SpeakButton({required this.controller});

  final QuizController controller;

  @override
  Widget build(BuildContext context) {
    if (!controller.speechAvailable) return const SizedBox.shrink();
    final speaking = controller.speaking;
    return IconButton(
      tooltip: speaking ? '正在播放…' : '重播发音',
      visualDensity: VisualDensity.compact,
      onPressed: speaking ? null : () => unawaited(controller.replay()),
      icon: speaking
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.volume_up_outlined, size: 22),
    );
  }
}

class _QuestionContent extends StatelessWidget {
  const _QuestionContent({required this.controller});

  final QuizController controller;

  @override
  Widget build(BuildContext context) {
    final card = controller.displayCard ?? controller.card!;
    final scheme = Theme.of(context).colorScheme;
    if (card.type == QuestionType.listenToDefinition ||
        card.type == QuestionType.listening) {
      return Column(
        children: [
          IconButton.filledTonal(
            onPressed:
                controller.speaking ? null : () => unawaited(controller.replay()),
            iconSize: 36,
            icon: controller.speaking
                ? const SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  )
                : const Icon(Icons.volume_up),
            tooltip: controller.speaking ? '正在播放…' : '重播发音',
          ),
          const SizedBox(height: 8),
          if (card.item.phonetic != null)
            Text(
              '/${card.item.phonetic}/',
              style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
            ),
          const SizedBox(height: 8),
          Text(
            '听发音，选出正确的释义',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    if (card.type == QuestionType.listenSpelling) {
      return Column(
        children: [
          IconButton.filledTonal(
            onPressed:
                controller.speaking ? null : () => unawaited(controller.replay()),
            iconSize: 36,
            icon: controller.speaking
                ? const SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  )
                : const Icon(Icons.volume_up),
            tooltip: controller.speaking ? '正在播放…' : '重播发音',
          ),
          const SizedBox(height: 8),
          Text(
            '听发音，拼出这个单词',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    if (card.type == QuestionType.spelling) {
      final text = card.item.primaryDefinition?.text ?? '';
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
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  '看释义拼出单词',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              _SpeakButton(controller: controller),
            ],
          ),
        ],
      );
    }
    if (card.type == QuestionType.cloze) {
      return Column(
        children: [
          Text(
            card.clozeText ?? '',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 19,
              height: 1.6,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  '补全例句里缺少的单词',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              _SpeakButton(controller: controller),
            ],
          ),
        ],
      );
    }
    if (card.type == QuestionType.sentenceMaking) {
      return Column(
        children: [
          Text(
            card.item.word,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700),
          ),
          if (card.item.primaryDefinition != null) ...[
            const SizedBox(height: 6),
            Text(
              card.item.primaryDefinition!.text,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 10),
          Text(
            '用这个单词写一个英文句子（AI 判分）',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    if (card.type == QuestionType.translation) {
      return Column(
        children: [
          Text(
            card.aiSourceText ?? '',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 19,
              height: 1.6,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '把这个句子译成英文（AI 判分）',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    if (card.type == QuestionType.judge) {
      final text = card.judgeDefinitionText ??
          card.item.primaryDefinition?.text ??
          '';
      return Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                card.item.word,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700),
              ),
              _SpeakButton(controller: controller),
            ],
          ),
          if (card.item.phonetic != null) ...[
            const SizedBox(height: 4),
            Text(
              '/${card.item.phonetic}/',
              style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 17, height: 1.5),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '这条释义和这个单词配对吗？',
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
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              card.item.word,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w700),
            ),
            _SpeakButton(controller: controller),
          ],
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

class _JudgeButtons extends StatelessWidget {
  const _JudgeButtons({required this.controller});

  final QuizController controller;

  @override
  Widget build(BuildContext context) {
    final card = controller.displayCard;
    if (card == null) return const SizedBox.shrink();
    return Row(
      children: [
        Expanded(
          child: _JudgeTile(
            key: const ValueKey('judge-true'),
            label: '配对正确',
            icon: Icons.check_circle_outline,
            paired: true,
            card: card,
            controller: controller,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _JudgeTile(
            key: const ValueKey('judge-false'),
            label: '不配对',
            icon: Icons.cancel_outlined,
            paired: false,
            card: card,
            controller: controller,
          ),
        ),
      ],
    );
  }
}

class _JudgeTile extends StatelessWidget {
  const _JudgeTile({
    super.key,
    required this.label,
    required this.icon,
    required this.paired,
    required this.card,
    required this.controller,
  });

  final String label;
  final IconData icon;
  final bool paired;
  final StudyCard card;
  final QuizController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final feedback = controller.phase == QuizPhase.feedback;
    final isCorrectChoice = paired == card.judgePairCorrect;
    final isChosen = controller.judgeChosen == paired;
    final (background, border) = !feedback
        ? (Colors.white, scheme.outlineVariant)
        : isCorrectChoice
            ? (const Color(0xFFE8F5E9), const Color(0xFF2E7D32))
            : isChosen
                ? (const Color(0xFFFFEBEE), scheme.error)
                : (const Color(0xFFF5F5F5), scheme.outlineVariant);
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: controller.canAnswer
            ? () => controller.submitJudge(paired)
            : null,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 18),
          decoration: BoxDecoration(
            border: Border.all(
              color: border,
              width: !feedback ? 1 : 1.5,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            children: [
              Icon(icon, size: 28),
              const SizedBox(height: 6),
              Text(label, style: const TextStyle(fontSize: 15)),
            ],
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
    final scheme = Theme.of(context).colorScheme;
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
        // 提示按需触发：点了才出，且本词这次最高记「模糊」。
        if (canAnswer && widget.controller.spellingHintAllowed && !widget.controller.spellingHintOpen)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('spelling-hint-button'),
              onPressed: widget.controller.revealSpellingHint,
              icon: const Icon(Icons.lightbulb_outline, size: 18),
              label: const Text('提示'),
            ),
          ),
        if (widget.controller.spellingHintOpen)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '${widget.controller.spellingHintText}（这题最高记为「模糊」）',
                key: const ValueKey('spelling-hint-text'),
                style: TextStyle(fontSize: 12, color: scheme.primary),
              ),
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

/// 例句填空：填缺少的单词，离线判分。
class _ClozeInput extends StatefulWidget {
  const _ClozeInput({super.key, required this.controller});

  final QuizController controller;

  @override
  State<_ClozeInput> createState() => _ClozeInputState();
}

class _ClozeInputState extends State<_ClozeInput> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _text.text.trim();
    if (value.isEmpty) return;
    widget.controller.submitCloze(value);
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
          enableSuggestions: false,
          textCapitalization: TextCapitalization.none,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: const InputDecoration(
            labelText: '补全单词',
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

/// 造句 / 中译英：答案交给 AI 判分；失败时给「重试」与「跳过本词」。
class _AiAnswerInput extends StatefulWidget {
  const _AiAnswerInput({super.key, required this.controller});

  final QuizController controller;

  @override
  State<_AiAnswerInput> createState() => _AiAnswerInputState();
}

class _AiAnswerInputState extends State<_AiAnswerInput> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _text.text.trim();
    if (value.isEmpty) return;
    widget.controller.submitAiAnswer(value);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final canAnswer = controller.canAnswer && !controller.aiJudging;
    return Column(
      children: [
        TextField(
          controller: _text,
          enabled: canAnswer,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          minLines: 2,
          maxLines: 4,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            labelText: controller.displayCard?.type == QuestionType.translation
                ? '英文译文'
                : '英文句子',
            hintText: '写完提交，由 AI 判分（需要已配置 AI）',
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        if (controller.aiJudging)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 8),
                Text('AI 正在判分…', style: TextStyle(fontSize: 12)),
              ],
            ),
          ),
        Row(
          children: [
            Expanded(
              child: FilledButton(
                onPressed: canAnswer ? _submit : null,
                child: const Text('提交'),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              key: const ValueKey('ai-skip-word'),
              onPressed: controller.aiJudging
                  ? null
                  : () => unawaited(controller.abandonCurrentWord()),
              child: const Text('跳过本词'),
            ),
          ],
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
    final card = answer?.card ?? controller.displayCard;
    final primary = card?.item.primaryDefinition;
    final rating = controller.selectedRating;
    final correct = rating != AnswerRating.forgot;
    final settles = controller.willSettle;
    final interval = controller.intervalPreview;
    final scheme = Theme.of(context).colorScheme;

    // 0.14.1：文案压缩成「对错 + 下次间隔」一行，不再重复解释档位规则。
    // AC-827：「下次 X 天后」只在结算那次出现；中途出现只说「本局还会再考」。
    final String title;
    if (!correct) {
      title = '答错了。';
    } else if (settles) {
      title = rating == AnswerRating.fuzzy
          ? '答对了 · 想了一下，下次 ${interval ?? '—'} 天后'
          : '答对了 · 下次 ${interval ?? '—'} 天后';
    } else {
      title = '答对了 · 本局还会再考一次';
    }

    final tone = correct
        ? (const Color(0xFFE8F5E9), const Color(0xFF1B5E20))
        : (const Color(0xFFFFEBEE), scheme.error);

    final isSpellingQuestion = card?.type == QuestionType.spelling ||
        card?.type == QuestionType.listenSpelling;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: tone.$1,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                correct ? Icons.check_circle : Icons.cancel,
                size: 18,
                color: tone.$2,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: tone.$2,
                  ),
                ),
              ),
              if (!correct)
                const _RatingTag(label: '忘记', tone: _RatingTone.forgot),
            ],
          ),
          // 答错后说清楚「这词还会不会再来」：回炉与结算的去向不同，别让用户猜。
          if (!correct)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                controller.wrongWillRepeat
                    ? '这个词本局还会再考一次（答错不结算，本局内回炉）。'
                    : '这个词本局结束，明天会重新排一次。',
                key: const ValueKey('wrong-repeat-notice'),
                style: const TextStyle(fontSize: 12),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                '正确答案',
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  card?.item.word ?? '',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (primary != null) SourceTag(source: primary.source),
            ],
          ),
          const SizedBox(height: 2),
          _DefinitionBlock(text: primary?.text ?? ''),
          if (isSpellingQuestion &&
              card != null &&
              controller.spellingHintUsedFor(card.item.id)) ...[
            const SizedBox(height: 4),
            const Text(
              '这个单词本局用过提示，这次最高记为「模糊」。',
              style: TextStyle(fontSize: 12),
            ),
          ],
          if (isSpellingQuestion && controller.lastFormatMismatch) ...[
            const SizedBox(height: 4),
            const Text(
              '拼写只差连字符/空格写法，算近似正确，记「模糊」。',
              key: ValueKey('spelling-format-mismatch'),
              style: TextStyle(fontSize: 12),
            ),
          ],
          if (isSpellingQuestion && !correct) ...[
            const SizedBox(height: 4),
            Text(
              '你写的是「${controller.chosenOption ?? ''}」，'
              '正确答案是「${card?.item.word ?? ''}」。',
              style: const TextStyle(fontSize: 12),
            ),
          ],
          if (card?.type == QuestionType.judge) ...[
            const SizedBox(height: 4),
            Text(
              card!.judgePairCorrect
                  ? '这条释义确实属于「${card.item.word}」。'
                  : '这条释义不是「${card.item.word}」的释义。',
              style: const TextStyle(fontSize: 12),
            ),
          ],
          if (card?.type == QuestionType.cloze &&
              (card?.clozeSourceText?.isNotEmpty ?? false)) ...[
            const SizedBox(height: 4),
            Text(
              '原句：${card!.clozeSourceText}',
              key: const ValueKey('cloze-source'),
              style: const TextStyle(fontSize: 12),
            ),
          ],
          if ((card?.type == QuestionType.sentenceMaking ||
                  card?.type == QuestionType.translation) &&
              controller.aiJudgeReason != null) ...[
            const SizedBox(height: 4),
            Text(
              'AI 点评：${controller.aiJudgeReason}',
              key: const ValueKey('ai-judge-reason'),
              style: const TextStyle(fontSize: 12),
            ),
          ],
          // 0.13：只在作答后的反馈里出 1 条例句；作答前绝不出现。
          if (card != null)
            WordContentPanel(
              wordKey: card.item.wordKey,
              word: card.item.word,
              showAllWhenPrefsMissing: true,
              examplesOnly: true,
            ),
        ],
      ),
    );
  }
}

/// 解析正文：短释义直接展示；长释义（≥80 字）在反馈内部滚动，
/// 避免把例句和底部操作条顶出屏幕。
class _DefinitionBlock extends StatelessWidget {
  const _DefinitionBlock({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    final body = Text(
      text,
      style: const TextStyle(fontSize: 14, height: 1.4),
    );
    if (text.length <= 80) return body;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 92),
      child: Scrollbar(
        child: SingleChildScrollView(child: body),
      ),
    );
  }
}

/// 0.14.1 反馈态底部固定操作条（含 safe area）：
/// 「认识 / 模糊」紧凑并排，「继续」始终可见；答错时只留「继续」。
class _FeedbackActionBar extends StatelessWidget {
  const _FeedbackActionBar({required this.controller});

  final QuizController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rating = controller.selectedRating;
    return Material(
      key: const ValueKey('feedback-action-bar'),
      color: scheme.surface,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              if (controller.showRatingChoices) ...[
                _RatingChoice(
                  key: const ValueKey('rating-known'),
                  label: '认识',
                  tone: _RatingTone.known,
                  selected: rating == AnswerRating.known,
                  // 用了拼写提示：认识置灰，最高只能记「模糊」。
                  onTap: controller.ratingLocked || controller.knownRatingDisabled
                      ? null
                      : () => controller.chooseRating(AnswerRating.known),
                ),
                const SizedBox(width: 8),
                _RatingChoice(
                  key: const ValueKey('rating-fuzzy'),
                  label: '模糊',
                  tone: _RatingTone.fuzzy,
                  selected: rating == AnswerRating.fuzzy,
                  onTap: controller.ratingLocked
                      ? null
                      : () => controller.chooseRating(AnswerRating.fuzzy),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: FilledButton(
                    key: const ValueKey('quiz-continue'),
                    onPressed: () => unawaited(controller.advance()),
                    child: const Text('继续'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _RatingTone { known, fuzzy, forgot }

class _RatingChoice extends StatelessWidget {
  const _RatingChoice({
    super.key,
    required this.label,
    required this.tone,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final _RatingTone tone;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (accent, soft) = switch (tone) {
      _RatingTone.known => (const Color(0xFF2E7D32), const Color(0xFFE8F5E9)),
      _RatingTone.fuzzy => (const Color(0xFFB26A00), const Color(0xFFFFF4DB)),
      _RatingTone.forgot => (scheme.error, const Color(0xFFFFEBEE)),
    };
    final solid = selected && tone == _RatingTone.known;
    final disabled = onTap == null;
    return ConstrainedBox(
      // 0.14.1：紧凑胶囊，高度 44，不再占大块卡片面积。
      constraints: const BoxConstraints(minWidth: 68, minHeight: 44),
      child: Material(
        color: solid ? accent : (selected ? soft : Colors.white),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              border: Border.all(
                color: disabled ? scheme.outlineVariant : accent,
                width: selected ? 1.6 : 1,
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: disabled
                    ? scheme.onSurfaceVariant
                    : (solid ? Colors.white : accent),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RatingTag extends StatelessWidget {
  const _RatingTag({required this.label, required this.tone});

  final String label;
  final _RatingTone tone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = switch (tone) {
      _RatingTone.known => const Color(0xFF2E7D32),
      _RatingTone.fuzzy => const Color(0xFFB26A00),
      _RatingTone.forgot => scheme.error,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        border: Border.all(color: accent),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11, color: accent),
      ),
    );
  }
}
