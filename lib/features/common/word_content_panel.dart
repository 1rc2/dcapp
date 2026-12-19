import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/providers.dart';
import '../../domain/content/word_content.dart';
import '../../domain/settings/learning_preferences.dart';

/// 词条内容面板：例句 / 词组 / 词根。
///
/// 只在用户展开时创建，避免词书列表一次性查几千个词的内容；
/// 展示开关来自学习偏好，三项全关时给去设置页的入口，不留空白。
class WordContentPanel extends ConsumerStatefulWidget {
  const WordContentPanel({
    super.key,
    required this.wordKey,
    required this.word,
    this.showAllWhenPrefsMissing = false,
    this.examplesOnly = false,
  });

  final String wordKey;
  final String word;

  /// 偏好还没读出来时：true = 先按全开渲染（刷题反馈只有一个词，不值得等）。
  final bool showAllWhenPrefsMissing;

  /// 刷题反馈：只显示 1 条例句，且没有例句时整块不占位。
  final bool examplesOnly;

  @override
  ConsumerState<WordContentPanel> createState() => _WordContentPanelState();
}

class _WordContentPanelState extends ConsumerState<WordContentPanel> {
  late Future<WordContent> _future;

  @override
  void initState() {
    super.initState();
    _future = ref.read(wordContentRepositoryProvider).forWord(widget.wordKey);
  }

  @override
  void didUpdateWidget(covariant WordContentPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wordKey != widget.wordKey) {
      _future = ref.read(wordContentRepositoryProvider).forWord(widget.wordKey);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefsAsync = ref.watch(learningPreferencesProvider);
    final prefs =
        prefsAsync.asData?.value ??
        (widget.showAllWhenPrefsMissing ? LearningPreferences.defaults : null);
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<WordContent>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(
                  '正在加载例句与词根…',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          );
        }
        if (snapshot.hasError) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '内容加载失败，不影响背单词。',
              style: TextStyle(fontSize: 12, color: scheme.error),
            ),
          );
        }
        final content = snapshot.data ?? const WordContent();
        if (widget.examplesOnly) {
          if (prefs == null) return const SizedBox.shrink();
          if (!prefs.showExamples || content.examples.isEmpty) {
            return const SizedBox.shrink();
          }
          return Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _SectionLabel('例句'),
                _ExampleTile(example: content.examples.first),
              ],
            ),
          );
        }
        if (prefs == null) {
          return const SizedBox(
            height: 20,
            child: Center(
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        if (!prefs.hasAnyContentSwitch) {
          return Row(
            children: [
              Expanded(
                child: Text(
                  '例句、词组、词根三个展示开关都关着。',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => context.push('/settings/learning'),
                child: const Text('去打开'),
              ),
            ],
          );
        }
        return _ContentSections(content: content, prefs: prefs);
      },
    );
  }
}

class _ContentSections extends StatelessWidget {
  const _ContentSections({required this.content, required this.prefs});

  final WordContent content;
  final LearningPreferences prefs;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final blocks = <Widget>[];

    if (prefs.showExamples) {
      blocks.add(const _SectionLabel('例句'));
      if (content.examples.isEmpty) {
        final fallback = content.phrases.isNotEmpty
            ? '暂无例句，可先看词组：${content.phrases.first.phrase}'
            : '暂无例句，可参考上方释义。';
        blocks.add(_MutedNote(fallback));
      } else {
        for (final example in content.examples.take(2)) {
          blocks.add(_ExampleTile(example: example));
        }
      }
    }

    if (prefs.showPhrases) {
      blocks.add(const _SectionLabel('词组'));
      if (content.phrases.isEmpty) {
        blocks.add(const _MutedNote('暂无词组。'));
      } else {
        for (final phrase in content.phrases.take(3)) {
          blocks.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 128,
                    child: Text(
                      phrase.phrase,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      phrase.meaning,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          );
        }
      }
    }

    if (prefs.showRoots) {
      blocks.add(const _SectionLabel('词根'));
      if (content.roots.isEmpty) {
        blocks.add(const _MutedNote('未匹配到词根；短词根误判率高，这里宁可少显示。'));
      } else {
        for (final root in content.roots) {
          blocks.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        root.root,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: scheme.primary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(root.meaning, style: const TextStyle(fontSize: 13)),
                    ],
                  ),
                  if (root.note != null && root.note!.isNotEmpty)
                    Text(
                      root.note!,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  if (root.exampleLabel.isNotEmpty)
                    Text(
                      '例：${root.exampleLabel}',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          );
        }
      }
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      margin: const EdgeInsets.only(top: 4, bottom: 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: blocks,
      ),
    );
  }
}

class _ExampleTile extends ConsumerStatefulWidget {
  const _ExampleTile({required this.example});

  final ExampleSentence example;

  @override
  ConsumerState<_ExampleTile> createState() => _ExampleTileState();
}

class _ExampleTileState extends ConsumerState<_ExampleTile> {
  bool _speaking = false;

  Future<void> _play() async {
    if (_speaking) return;
    setState(() => _speaking = true);
    try {
      await ref.read(speechServiceProvider).speak(widget.example.textEn);
    } on Object {
      // 语音不可用：静默降级，不打断阅读。
    } finally {
      if (mounted) setState(() => _speaking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  widget.example.textEn,
                  style: const TextStyle(fontSize: 13, height: 1.4),
                ),
              ),
              IconButton(
                tooltip: _speaking ? '正在播放…' : '朗读例句',
                visualDensity: VisualDensity.compact,
                onPressed: _speaking ? null : _play,
                icon: _speaking
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.volume_up_outlined, size: 17),
              ),
            ],
          ),
          Text(widget.example.textZh, style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 2),
          Text(
            widget.example.attribution,
            style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.5,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _MutedNote extends StatelessWidget {
  const _MutedNote(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
