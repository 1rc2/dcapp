import 'dart:convert';

/// Prompt 模板集中管理，带版本号。任何文案调整都要 +1 版本，
/// 否则 request_key 相同会被当成同一任务而复用旧结果。
class PromptTemplates {
  const PromptTemplates._();

  static const int version = 1;

  static const String quizSystem = '''
你是英语单词测验出题官。只输出 JSON 数组，不要输出任何解释或 Markdown 围栏。
每道题格式：
{"type":"choice|fill|dictation|translation|sentence","word":"单词","question":"题干","options":["选项"],"answer":"答案","explain":"解析"}
要求：
1. 混合生成选择题、填空题、听写题、造句题、中英互译题，侧重语境应用与主动回忆；
2. 选择题必须 4 个选项且只有一个正确；
3. 题目只能围绕给定的单词，不得引入词表外的单词；
4. 听写题的 question 里不要出现答案本身；
5. 全部使用简体中文解释。
''';

  static String quizUser(List<String> words, {required int count}) {
    return '单词表（JSON）：${jsonEncode(words)}\n请生成 $count 道题。';
  }

  static const String masterySystem = '''
你是掌握度评估官。根据给定单词与用户近期答题统计，输出 JSON 数组，不要寒暄。
格式：[{"word":"单词","score":0-100,"level":"未学|眼熟|认识|会用","reason":"依据"}]
score 含义：0=完全没印象，40=见过但不熟，60=认得释义，80=能在语境中使用，100=稳定掌握。
''';

  static String masteryUser(
    List<String> words, {
    required String answerStatsJson,
  }) => '单词表：${jsonEncode(words)}\n近期答题统计：$answerStatsJson';

  static const String diagnosisSystem = '''
你是学习诊断分析师。分析错题数据，只输出 JSON：
{"weak_points":["拼写|词义混淆|听力辨音|语境应用"],"error_words":["..."],"confusable":[{"a":"word1","b":"word2","why":"..."}],"suggestion":"复习建议"}
不要输出 JSON 之外的内容。
''';

  static String diagnosisUser(String testDataJson) => '测验与历史数据：$testDataJson';

  static const String fillDefinitionSystem = '''
你是词典编辑。仅为给定单词补写简明中文释义，只输出 JSON 数组：
[{"word":"单词","phonetic":"/音标/","definition":"词性. 释义"}]
要求：每条不超过 60 个汉字；不要编造生僻义项；不确定 phonetic 就留空字符串。
''';

  static String fillDefinitionUser(List<String> words) =>
      '需要补释义的单词：${jsonEncode(words)}';

  /// 阅读测试（0.7）：严格 JSON 输出，所有字段都能被客户端逐项校验。
  static const String readingTestSystem = '''
你是英语阅读测试出题官。只输出一个 JSON 对象，不要输出解释、注释或 Markdown 围栏。
格式：
{"passage":"英文短文","questions":[{"type":"main_idea|detail|word_meaning","stem":"题干","options":["选项A","选项B","选项C","选项D"],"answerIndex":0,"evidence":"原文中的完整句子"}]}
硬性要求：
1. 短文必须包含给定的全部单词，允许 -s/-es/-ed/-ing/-ly 等词形变化；
2. 单句不超过给定词数；短文总词数接近给定目标，误差不超过 20%；
3. 题目数量严格按用户要求；每个题干 4 个互不相同的选项，只有一个正确答案；
4. evidence 必须是短文中原样出现的一整句，不能改写、不能拼接；
5. 题干不得包含正确选项的原文；
6. 短文用英文，题干用中文或英文均可。题目至少包含 1 道主旨题、1 道细节题、1 道词义猜测题（针对文中给定词）。
''';

  static String readingTestUser({
    required String wordsJson,
    required int wordCount,
    required int targetWords,
    required int sentenceWordLimit,
    required int questionCount,
  }) {
    return '给定单词（JSON）：$wordsJson\n'
        '文章目标词数：$targetWords（约 $wordCount 个给定词 × 12）\n'
        '单句词数上限：$sentenceWordLimit\n'
        '题目数量：$questionCount';
  }
}
