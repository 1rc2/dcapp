/// 0.15 AI 判分题（造句 / 中译英）的判分端口。
///
/// 设计约束：
///   * 判分只在「有可用 AI 配置」时才会被调用，无密钥时偏好层会把这两类题置为不可选，
///     主流程（选义 / 拼写 / 填空 / 判断）完全不依赖网络；
///   * 判分失败要抛可读异常，由控制器提示重试或跳过本词（本局不结算），
///     不能伪造一个「对/错」把调度写歪。
library;

import 'question_policy.dart';

class AiJudgeVerdict {
  const AiJudgeVerdict({required this.correct, this.reason});

  final bool correct;

  /// 给用户看的一句话点评（模型原文，可能为空）。
  final String? reason;
}

abstract interface class AiAnswerJudge {
  /// [type] 只能是 [QuestionType.sentenceMaking] 或 [QuestionType.translation]。
  Future<AiJudgeVerdict> judge({
    required QuestionType type,
    required String word,
    required String definition,
    String? sourceText,
    required String answer,
  });
}
