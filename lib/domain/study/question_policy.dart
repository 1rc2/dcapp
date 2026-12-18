/// 题型可用性策略：TTS 不可用时不是「报错」，而是「换题型」，保证学习不中断。
library;

import '../srs/sm2.dart';

enum QuestionType {
  /// 认识：英文选释义。
  wordToDefinition('en2def'),

  /// 回忆：看义选词。
  definitionToWord('def2en'),

  /// 回忆：听音选义（0.6 新增，替代旧的「听音选词」）。
  listenToDefinition('listen2def'),

  /// 产出：单词拼写。
  spelling('spell'),

  /// 产出：听音拼写（默认关）。
  listenSpelling('listen_spell'),

  /// 保底：判断词义是否配对（锁定不可关）。
  judge('judge'),

  /// 旧「听音选词」（音→形）已下线，仅用于读取 0.5 及更早的历史记录。
  listening('listening'),

  matching('matching'),
  flashcard('flashcard');

  const QuestionType(this.dbValue);
  final String dbValue;
}

/// 0.6 题池内的六类题（不含已下线的旧听音选词）。
const List<QuestionType> questionPoolTypes = [
  QuestionType.wordToDefinition,
  QuestionType.definitionToWord,
  QuestionType.listenToDefinition,
  QuestionType.spelling,
  QuestionType.listenSpelling,
  QuestionType.judge,
];

/// 规则：
///   1. 听力题依赖发音，无语音能力时移除；
///   2. 用户选的题型被移空时，回退到「单词选释义」，而不是给一个空会话；
///   3. 闪卡/拼写等不依赖发音，永远保留。
///
/// 另外提供「作答时限档位」：听音题，或「释义选单词」题面达到 24 个字符时放宽到 12 秒。
/// 看词选义的题面是单词本身，不因释义长而放宽。
/// 该阈值是可调实现参数（架构文档初值 20，本轮按定稿口径取 24），
/// 只影响 q=3 与 q=4 的分界，不影响 SM-2 公式。
const int longDefinitionCharacterThreshold = 24;

AnswerTiming answerTimingFor({
  required QuestionType type,
  required int stemCharacters,
}) {
  // 听音题与拼写题固定 12 秒；0.6 起这一档只决定反馈按钮的「预选高亮」，
  // 不再直接决定 q（10 文档 §2.1）。
  if (type == QuestionType.listening ||
      type == QuestionType.listenToDefinition ||
      type == QuestionType.listenSpelling) {
    return AnswerTiming.extended;
  }
  if (type == QuestionType.spelling) return AnswerTiming.extended;
  if (type == QuestionType.definitionToWord &&
      stemCharacters >= longDefinitionCharacterThreshold) {
    return AnswerTiming.extended;
  }
  return AnswerTiming.standard;
}

Set<QuestionType> resolveQuestionTypes({
  required Set<QuestionType> selected,
  required bool speechAvailable,
}) {
  final result = {...selected};
  if (!speechAvailable) result.remove(QuestionType.listening);
  if (result.isEmpty) result.add(QuestionType.wordToDefinition);
  return result;
}
