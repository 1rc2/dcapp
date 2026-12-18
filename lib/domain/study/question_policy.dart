/// 题型可用性策略：TTS 不可用时不是「报错」，而是「换题型」，保证学习不中断。
library;

import '../srs/sm2.dart';

enum QuestionType {
  wordToDefinition('word_to_definition'),
  definitionToWord('definition_to_word'),
  listening('listening'),
  spelling('spelling'),
  judge('judge'),
  matching('matching'),
  flashcard('flashcard');

  const QuestionType(this.dbValue);
  final String dbValue;
}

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
  if (type == QuestionType.listening) return AnswerTiming.extended;
  // 拼写要敲字母，跟听音题一样给 12 秒，避免「打字慢」被误判为没掌握。
  if (type == QuestionType.spelling) return AnswerTiming.extended;
  if (type == QuestionType.definitionToWord && stemCharacters >= longDefinitionCharacterThreshold) {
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
