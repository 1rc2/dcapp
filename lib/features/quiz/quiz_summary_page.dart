import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import '../../domain/settings/learning_preferences.dart';
import '../../domain/study/question_policy.dart';
import '../common/source_tag.dart';
import 'quiz_models.dart';

/// P12 会话小结：正确率、三题型正确率、错词清单与下一步。
class QuizSummaryPage extends StatelessWidget {
  const QuizSummaryPage({super.key, required this.result});

  final QuizResult result;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final minutes = result.elapsed.inMinutes;
    final seconds = result.elapsed.inSeconds % 60;
    final counts = result.ratingCounts;

    return Scaffold(
      appBar: AppBar(
        title: const Text('本局小结'),
        automaticallyImplyLeading: false,
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Center(
            child: Text(
              '${(result.accuracy * 100).round()}%',
              style: TextStyle(fontSize: 56, fontWeight: FontWeight.w800, color: scheme.primary),
            ),
          ),
          Center(
            child: Text(
              // 07 §4：三个数一起给，解释「为什么题比词多」。
              '${result.totalWords} 个词 · ${result.total} 道题 · '
              '正确率 ${(result.accuracy * 100).round()}%',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ),
          Center(
            child: Text(
              '用时 $minutes 分 ${seconds.toString().padLeft(2, '0')} 秒',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 6),
          Center(
            child: Text(
              // 10 §2.4：三档分布按答题次数，正确率仍按题算。
              '认识 ${counts[AnswerRating.known] ?? 0} · '
              '模糊 ${counts[AnswerRating.fuzzy] ?? 0} · '
              '忘记 ${counts[AnswerRating.forgot] ?? 0}',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: Text(
              result.total == 0
                  ? ''
                  : result.correct == result.total
                      ? '${result.total} 题全对。这些词下次会在更久以后出现。'
                      : result.correct == 0
                          ? '这一局都没答对，别急——答错的词明天会重新出现，先看清释义再来一遍。'
                          : '错词已加入错词本，明天会重练。',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          const SizedBox(height: 20),
          _TypeAccuracy(result: result),
          const SizedBox(height: 20),
          if (result.wrongEntries.isNotEmpty) ...[
            Text('答错的词（${result.wrongEntries.length}）', style: const TextStyle(fontWeight: FontWeight.w600)),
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
                          Text(entry.word, style: const TextStyle(fontWeight: FontWeight.w600)),
                          const Spacer(),
                          Text(
                            '你选了：${entry.chosen}',
                            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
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
            if (result.wrongEntries.any((entry) => entry.isStubborn))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '其中 '
                  '${result.wrongEntries.where((entry) => entry.isStubborn).length} '
                  '个词已经错了 4 次以上（顽固词）。再刷同样的题收益很低，'
                  '建议去词书详情给它补一条自己的助记或例句。',
                  style: TextStyle(fontSize: 12, color: scheme.error),
                ),
              ),
            Text(
              '已加入错词本，明天重练。',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 20),
          if (result.wrongEntries.isNotEmpty)
            FilledButton(
              onPressed: () {
                // 跨书错词局要回到同一批词书；单本局沿用原来的单本错词模式。
                if (result.wrongBookIds.length > 1) {
                  context.pushReplacement('/quiz/wrong', extra: result.wrongBookIds);
                } else {
                  context.pushReplacement('/quiz/${result.bookId}?mode=wrong');
                }
              },
              child: const Text('再练错词'),
            ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () => context.go('/plan'),
            child: const Text('返回计划'),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => context.go('/books'),
            child: const Text('返回词书列表'),
          ),
        ],
      ),
    );
  }
}

class _TypeAccuracy extends StatelessWidget {
  const _TypeAccuracy({required this.result});

  final QuizResult result;

  @override
  Widget build(BuildContext context) {
    final groups = <QuestionType, List<bool>>{};
    for (final answer in result.answers) {
      groups.putIfAbsent(answer.card.type, () => []).add(answer.correct);
    }
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('题型正确率', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (final entry in groups.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(child: Text(_label(entry.key), style: const TextStyle(fontSize: 13))),
                    Text(
                      '${entry.value.where((correct) => correct).length}/${entry.value.length}',
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _label(QuestionType type) => switch (type) {
        QuestionType.wordToDefinition => '英文选释义',
        QuestionType.definitionToWord => '看义选词',
        QuestionType.listenToDefinition => '听音选义',
        QuestionType.spelling => '拼写',
        QuestionType.listenSpelling => '听音拼写',
        QuestionType.cloze => '例句填空',
        QuestionType.sentenceMaking => '造句',
        QuestionType.translation => '中译英',
        QuestionType.judge => '判断',
        QuestionType.listening => '听音选词（旧）',
        QuestionType.matching => '配对',
        QuestionType.flashcard => '闪卡',
      };
}
