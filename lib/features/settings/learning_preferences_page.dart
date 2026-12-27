import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/ai_providers.dart';
import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../domain/settings/learning_preferences.dart';
import '../../domain/study/question_policy.dart';
import '../common/status_views.dart';

/// P36 学习偏好（10 文档 §7.1）。
///
/// 单行表即时落库；锁定项（看词选义、判断题）置灰不可关；
/// 至少保留一种「义→词」题型，否则关到只剩判断题就凑不齐回忆档。
class LearningPreferencesPage extends ConsumerStatefulWidget {
  const LearningPreferencesPage({super.key});

  @override
  ConsumerState<LearningPreferencesPage> createState() =>
      _LearningPreferencesPageState();
}

class _LearningPreferencesPageState
    extends ConsumerState<LearningPreferencesPage> {
  bool _saving = false;

  Future<void> _save(LearningPreferences next) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(learningPreferencesRepositoryProvider).save(next);
      ref.invalidate(learningPreferencesProvider);
      ref.invalidate(appSettingsProvider);
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('偏好保存失败，这次改动没生效。'),
            action: SnackBarAction(
              label: '重试',
              onPressed: () => _save(next),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preferences = ref.watch(learningPreferencesProvider);
    final scheme = Theme.of(context).colorScheme;
    // AI 判分题（造句 / 中译英）依赖可用配置：没配置就置灰并写清原因。
    final aiAvailability = ref.watch(aiAvailabilityProvider).asData?.value;
    final aiReady = aiAvailability?.ready ?? false;
    final aiUnavailableReason = aiAvailability == null
        ? '不可选：正在读取 AI 配置…'
        : '不可选：${aiAvailability.missingReason}';
    return Scaffold(
      appBar: AppBar(title: const Text('学习偏好')),
      body: preferences.when(
        loading: () => const ListSkeleton(count: 4),
        error: (error, stack) => ErrorBlock(
          message: '学习偏好读取失败。',
          details: error,
          onRetry: () => ref.invalidate(learningPreferencesProvider),
        ),
        data: (prefs) {
          return ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              const _SectionTitle('发音'),
              _SegmentTile<PronAccent>(
                title: '口音',
                value: prefs.pronAccent,
                segments: PronAccent.values,
                labelOf: (value) => value.label,
                onChanged: (value) => _save(prefs.copyWith(pronAccent: value)),
              ),
              SwitchListTile(
                title: const Text('听音题'),
                subtitle: const Text('听音题总开关。关掉后两类听音题都禁用，拼写和选义题不受影响。'),
                value: prefs.audioQuestions,
                onChanged: (value) =>
                    _save(prefs.copyWith(audioQuestions: value)),
              ),
              _SegmentTile<AutoPron>(
                title: '自动发音',
                value: prefs.autoPron,
                segments: AutoPron.values,
                labelOf: (value) => value.label,
                onChanged: (value) => _save(prefs.copyWith(autoPron: value)),
              ),
              _SegmentTile<double>(
                title: '语速',
                value: prefs.speechRate,
                segments: const [1.0, 0.75],
                labelOf: (value) => value == 1.0 ? '标准' : '慢速',
                onChanged: (value) => _save(prefs.copyWith(speechRate: value)),
              ),
              const Divider(height: 24),
              const _SectionTitle('题型'),
              // 0.14 三档预设：只批量改下面的题型开关，不引入隐藏行为。
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '题型预设',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SegmentedButton<QuizPreset>(
                      key: const ValueKey('quiz-preset'),
                      segments: [
                        for (final preset in QuizPreset.values)
                          ButtonSegment(
                            value: preset,
                            label: Text(preset.label),
                          ),
                      ],
                      selected: {
                        if (prefs.quizPreset != null) prefs.quizPreset!,
                      },
                      emptySelectionAllowed: true,
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                      ),
                      onSelectionChanged: (selection) {
                        if (selection.isEmpty) return;
                        final preset = selection.first;
                        if (preset == prefs.quizPreset) return;
                        _save(prefs.applyPreset(preset));
                      },
                    ),
                    const SizedBox(height: 6),
                    Text(
                      prefs.quizPreset == null
                          ? '当前：自定义（按下面的开关出题）'
                          : '当前：${prefs.quizPreset!.label} · '
                              '${prefs.quizPreset!.description}',
                      key: const ValueKey('quiz-preset-label'),
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              SwitchListTile(
                title: const Text('看词选义'),
                subtitle: const Text('认识档。锁定开启，作为新词第一次出现。'),
                value: true,
                onChanged: null,
              ),
              SwitchListTile(
                title: const Text('看义选词'),
                subtitle: const Text('回忆档。与听音选义至少保留一种。'),
                value: prefs.def2en,
                onChanged: prefs.canDisable(QuestionType.definitionToWord)
                    ? (value) => _save(
                          prefs.withQuestion(
                            QuestionType.definitionToWord,
                            value,
                          ),
                        )
                    : null,
              ),
              SwitchListTile(
                title: const Text('听音选义'),
                subtitle: const Text('回忆档。有音标且设备支持时与看义选词轮换。'),
                value: prefs.listen2def,
                onChanged: prefs.canDisable(QuestionType.listenToDefinition)
                    ? (value) => _save(
                          prefs.withQuestion(
                            QuestionType.listenToDefinition,
                            value,
                          ),
                        )
                    : null,
              ),
              SwitchListTile(
                title: const Text('拼写'),
                subtitle: const Text('产出档。关闭后第三档改出判断题。'),
                value: prefs.spell,
                onChanged: (value) => _save(
                  prefs.withQuestion(QuestionType.spelling, value),
                ),
              ),
              SwitchListTile(
                title: const Text('听音拼写'),
                subtitle: const Text('产出档，默认关。与单词拼写按词轮换。'),
                value: prefs.listenSpell,
                onChanged: (value) => _save(
                  prefs.withQuestion(QuestionType.listenSpelling, value),
                ),
              ),
              SwitchListTile(
                title: const Text('例句填空'),
                subtitle: const Text(
                  '产出档，离线判分（与拼写同一口径）。只有带例句、能挖出空的词才出这道题，'
                  '缺例句的词照常出其它题型，不会少题。',
                ),
                value: prefs.cloze,
                onChanged: (value) => _save(
                  prefs.withQuestion(QuestionType.cloze, value),
                ),
              ),
              SwitchListTile(
                title: const Text('造句（AI 判分）'),
                subtitle: Text(
                  aiReady
                      ? '产出档。用给定单词写英文句子，判分走 AI，每次作答会消耗一次模型调用。'
                      : aiUnavailableReason,
                ),
                value: aiReady && prefs.sentenceMaking,
                onChanged: aiReady
                    ? (value) => _save(
                          prefs.withQuestion(QuestionType.sentenceMaking, value),
                        )
                    : null,
              ),
              SwitchListTile(
                title: const Text('中译英（AI 判分）'),
                subtitle: Text(
                  aiReady
                      ? '产出档。把例句的中文译成英文，判分走 AI；没有中文例句的词不出这道题。'
                      : aiUnavailableReason,
                ),
                value: aiReady && prefs.translation,
                onChanged: aiReady
                    ? (value) => _save(
                          prefs.withQuestion(QuestionType.translation, value),
                        )
                    : null,
              ),
              SwitchListTile(
                title: const Text('判断配对'),
                subtitle: const Text('锁定开启。拼写关闭或词量不足时兜底，不会把一局卡死。'),
                value: true,
                onChanged: null,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  '至少要保留一种看词选义（英文选释义）和一种看义选词（看义选词）；'
                  '判断题锁定开启。题型与选项数改动会在下一局生效，这一局不受影响。',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ),
              _SegmentTile<SpellScope>(
                title: '拼写范围',
                subtitle: '默认新词+复习。选「关」时第三档全部走判断题；'
                    '选「仅新词」时复习词的第二档改为看义选词。',
                value: prefs.spellScope,
                segments: SpellScope.values,
                labelOf: (value) => value.label,
                onChanged: (value) => _save(prefs.copyWith(spellScope: value)),
              ),
              SwitchListTile(
                title: const Text('拼写提示'),
                subtitle: const Text(
                  '是否允许使用拼写提示。开启后拼写题上出现「提示」按钮，点了才显示首字母/字母数，'
                  '该词本局最高记为「模糊」；不点提示拼对仍可记「认识」。',
                ),
                value: prefs.spellHint,
                onChanged: (value) => _save(prefs.copyWith(spellHint: value)),
              ),
              const Divider(height: 24),
              const _SectionTitle('节奏'),
              _SegmentTile<WordOrder>(
                title: '排序',
                value: prefs.wordOrder,
                segments: WordOrder.values,
                labelOf: (value) => value.label,
                subtitle: '只影响取词顺序，不影响复习间隔。随机排序在每局开始时固定。',
                onChanged: (value) => _save(prefs.copyWith(wordOrder: value)),
              ),
              const Divider(height: 24),
              const _SectionTitle('反馈'),
              const _Explain(
                '答对后由你选择【认识】或【模糊】，答错自动记为【忘记】。'
                '作答时长只决定预选哪一档，不直接决定 q。'
                '同一个词一天只结算一次，多次出现取最差的一档：'
                '任一次忘记 = 明天再来；有模糊无忘记 = 间隔更保守；全认识 = 正常推进。',
              ),
              const Divider(height: 24),
              const _SectionTitle('展示'),
              SwitchListTile(
                title: const Text('例句'),
                subtitle: const Text('词书详情展开词条时显示 Tatoeba 例句；刷题只在作答后的反馈里出 1 条。'),
                value: prefs.showExamples,
                onChanged: (value) => _save(prefs.copyWith(showExamples: value)),
              ),
              SwitchListTile(
                title: const Text('词组'),
                subtitle: const Text('显示 ECDICT 的多词条目（每词最多 3 条）。'),
                value: prefs.showPhrases,
                onChanged: (value) => _save(prefs.copyWith(showPhrases: value)),
              ),
              SwitchListTile(
                title: const Text('词根'),
                subtitle: const Text('显示自建的高频词根、释义与示例词；匹配不到时明确说明。'),
                value: prefs.showRoots,
                onChanged: (value) => _save(prefs.copyWith(showRoots: value)),
              ),
              _SegmentTile<int>(
                title: '选项数',
                value: prefs.optionCount,
                segments: const [3, 4],
                labelOf: (value) => '$value 个',
                subtitle: '词书里的词少于选项数时，选择题凑不齐干扰项，自动降级为判断题。',
                onChanged: (value) => _save(prefs.copyWith(optionCount: value)),
              ),
              const Divider(height: 24),
              const _SectionTitle('关于偏好'),
              const _Explain(
                '为什么要有三档：只看对错会把「蒙对」和「真会」混在一起；'
                '模糊档让间隔更保守，忘记档直接回到 1 天后。',
              ),
              const _Explain(
                '发音取决于系统语音：App 只向系统请求 en-US / en-GB，'
                '设备没装英式音色时会回落美式并提示一次。',
              ),
              const _Explain(
                '偏好改动何时生效：发音与提示立即生效；'
                '题型、拼写范围与选项数在下一局生效。'
                '计划页的「今天只复习」只影响当天，次日自动恢复。',
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: OutlinedButton(
                  onPressed: _saving
                      ? null
                      : () => _confirmReset(context, prefs),
                  child: const Text('恢复默认值'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _confirmReset(
    BuildContext context,
    LearningPreferences current,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('恢复默认学习偏好？'),
        content: const Text(
          '发音、题型、拼写、选项数与排序都会回到默认值；'
          '今天的「只复习」开关也会清除。不会影响学习进度。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _save(
      LearningPreferences.defaults.copyWith(
        clearTodayNewOverride: true,
        clearOverrideDate: true,
      ),
    );
    if (context.mounted) showToast(context, '已恢复默认学习偏好。');
  }
}

class _SegmentTile<T> extends StatelessWidget {
  const _SegmentTile({
    required this.title,
    required this.value,
    required this.segments,
    required this.labelOf,
    required this.onChanged,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final T value;
  final List<T> segments;
  final String Function(T value) labelOf;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 15)),
          if (subtitle != null) ...[
            const SizedBox(height: 2),
            Text(
              subtitle!,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 8),
          SegmentedButton<T>(
            segments: [
              for (final segment in segments)
                ButtonSegment(value: segment, label: Text(labelOf(segment))),
            ],
            selected: {value},
            onSelectionChanged: (selection) => onChanged(selection.first),
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
          ),
        ],
      ),
    );
  }
}

class _Explain extends StatelessWidget {
  const _Explain(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          height: 1.6,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
