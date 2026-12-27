import '../../domain/ai/ai_provider.dart';
import '../../domain/study/ai_judge.dart';
import '../../domain/study/question_policy.dart';
import 'ai_gateway.dart';
import 'ai_json_parser.dart';
import 'ai_memory_service.dart';
import 'prompt_templates.dart';

/// 造句 / 中译英的 AI 判分实现。
///
/// 只在偏好里开启且 AI 配置就绪时才会被调用；未配置或读不到 Key 时
/// 立刻抛 [AiCallException]，由控制器提示「去配置」，不阻塞其它题型。
class AiAnswerJudgeGateway implements AiAnswerJudge {
  AiAnswerJudgeGateway({
    required AiProviderRepository providers,
    AiGateway? gateway,
    AiMemoryService? memory,
    this.timeout = const Duration(seconds: 45),
  })  : _providers = providers,
        _gateway = gateway ?? AiGateway(maxAttempts: 1),
        _memory = memory;

  final AiProviderRepository _providers;
  final AiGateway _gateway;
  final AiMemoryService? _memory;
  final Duration timeout;

  @override
  Future<AiJudgeVerdict> judge({
    required QuestionType type,
    required String word,
    required String definition,
    String? sourceText,
    required String answer,
  }) async {
    final config = await _providers.active();
    if (config == null) {
      throw const AiCallException(
        kind: AiFailureKind.auth,
        message: '还没有可用的 AI 配置，无法判分。先去设置里配置 AI。',
        retryable: false,
      );
    }
    final String apiKey;
    try {
      apiKey = (await _providers.readKey(config))?.trim() ?? '';
    } on AiKeyUnavailable catch (error) {
      throw AiCallException(
        kind: AiFailureKind.auth,
        message: error.message,
        retryable: false,
      );
    }
    if (apiKey.isEmpty) {
      throw const AiCallException(
        kind: AiFailureKind.auth,
        message: '本机没有保存 API Key，无法判分。去设置里重新填写。',
        retryable: false,
      );
    }

    // 判分只需要词本身；记忆摘要只作为「这位学习者近期在练什么」的背景，
    // 有界注入，没有可用记忆时保持原提示词。合成一条 system 消息，
    // 兼容只接受单条 system 的服务商。
    final memoryDigest = await _memory?.digest() ?? '';
    final systemPrompt = memoryDigest.trim().isEmpty
        ? PromptTemplates.answerJudgeSystem
        : '${PromptTemplates.answerJudgeSystem}\n\n${memoryDigest.trim()}';
    final response = await _gateway.chat(
      baseUrl: config.baseUrl,
      apiKey: apiKey,
      model: config.model,
      messages: [
        AiMessage.system(systemPrompt),
        AiMessage.user(
          PromptTemplates.answerJudgeUser(
            task: type == QuestionType.translation ? '中译英' : '用给定单词造句',
            word: word,
            definition: definition,
            sourceText: sourceText,
            answer: answer,
          ),
        ),
      ],
      options: AiChatOptions(
        maxTokens: 200,
        temperature: 0.2,
        jsonMode: true,
        timeout: timeout,
      ),
    );

    final extracted = const AiJsonParser().extract(response.content);
    final value = extracted.value;
    if (!extracted.isSuccess || value is! Map) {
      throw AiCallException(
        kind: AiFailureKind.emptyResponse,
        message: '判分结果不是可解析的 JSON，请重试。',
        retryable: true,
        rawBody: extracted.raw,
      );
    }
    final correct = _readCorrect(value);
    if (correct == null) {
      throw const AiCallException(
        kind: AiFailureKind.emptyResponse,
        message: '判分结果缺少 correct 字段，请重试。',
        retryable: true,
      );
    }
    final reason = value['reason'];
    return AiJudgeVerdict(
      correct: correct,
      reason: reason is String && reason.trim().isNotEmpty ? reason.trim() : null,
    );
  }

  /// 兼容 `correct` 布尔与 `score` 0~100 两种返回；都读不到返回 null。
  static bool? _readCorrect(Map<dynamic, Object?> value) {
    final flag = value['correct'];
    if (flag is bool) return flag;
    if (flag is num) return flag != 0;
    final score = value['score'];
    if (score is num) return score >= 60;
    return null;
  }
}
