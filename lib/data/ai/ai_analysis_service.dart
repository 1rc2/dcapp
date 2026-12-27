import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../core/study_day.dart';
import '../../domain/ai/ai_analysis.dart';
import '../../domain/ai/ai_provider.dart';
import '../../domain/repositories/analysis_repositories.dart';
import '../../domain/study/learning_stats.dart';
import 'ai_gateway.dart';
import 'ai_json_parser.dart';
import 'ai_memory_service.dart';
import 'prompt_templates.dart';

/// AI 学习分析：一次生成一条历史记录，同一天同样统计只生成一次。
///
/// 这里不碰 UI、不碰 SM-2：拿到统计快照 → 注入有界记忆 → 调模型 →
/// 解析成结构化建议 → 幂等落库。失败直接抛出 [AiCallException]，
/// 由页面展示原因并提供重试，本地统计不受影响。
class AiAnalysisService implements AiAnalysisRunner {
  AiAnalysisService({
    required AiProviderRepository providers,
    required AiAnalysisRepository analyses,
    required LearningStatsRepository statsRepository,
    required AiMemoryService memory,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
    AiGateway? gateway,
    this.timeout = const Duration(seconds: 120),
  }) : _providers = providers,
       _analyses = analyses,
       _stats = statsRepository,
       _memory = memory,
       _ids = ids,
       _clock = clock,
       _gateway = gateway ?? AiGateway(maxAttempts: 2);

  final AiProviderRepository _providers;
  final AiAnalysisRepository _analyses;
  final LearningStatsRepository _stats;
  final AiMemoryService _memory;
  final IdGenerator _ids;
  final Clock _clock;
  final AiGateway _gateway;
  final Duration timeout;

  /// 同一份统计 + 同一版本 + 同一模型 → 同一个 triggerKey（幂等）。
  static String triggerKeyFor({
    required LearningStats stats,
    required String model,
    required int promptVersion,
  }) {
    final raw =
        'analysis|v$promptVersion|$model|${stats.days.isEmpty ? '' : stats.days.last.day}|'
        '${stats.fingerprint}';
    return sha256.convert(utf8.encode(raw)).toString();
  }

  @override
  Future<AiAnalysisRecord> generate({LearningStats? stats}) async {
    final current = stats ?? await _stats.load(now: _clock.now());
    final config = await _providers.active();
    if (config == null) {
      throw const AiCallException(
        kind: AiFailureKind.auth,
        message: '还没有配置 AI 服务商，先在设置里填 Base URL、模型与 API Key。',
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
        message: '本机没有保存 API Key，配置好之后再来生成分析。',
        retryable: false,
      );
    }

    final trigger = triggerKeyFor(
      stats: current,
      model: config.model,
      promptVersion: PromptTemplates.analysisVersion,
    );
    final existing = await _analyses.findByTrigger(trigger);
    if (existing != null) return existing;

    // 记忆摘要是有界的：最多 600 字，不会随对话变长把提示词撑爆。
    final memoryBlock = await _memory.digest();
    final response = await _gateway.chat(
      baseUrl: config.baseUrl,
      apiKey: apiKey,
      model: config.model,
      messages: [
        const AiMessage.system(PromptTemplates.analysisSystem),
        AiMessage.user(
          PromptTemplates.analysisUser(
            statsJson: jsonEncode(current.toJson()),
            memoryBlock: memoryBlock,
          ),
        ),
      ],
      options: AiChatOptions(
        maxTokens: 1200,
        temperature: 0.4,
        jsonMode: true,
        timeout: timeout,
      ),
    );

    final extracted = const AiJsonParser().extract(response.content);
    final raw = extracted.value;
    if (!extracted.isSuccess || raw is! Map) {
      throw AiCallException(
        kind: AiFailureKind.emptyResponse,
        message: '分析结果不是可解析的 JSON，可以重试一次。',
        retryable: true,
        rawBody: extracted.raw,
      );
    }
    final result = AiAnalysisResult.fromJson(raw.cast<Object?, Object?>());
    if (!result.hasContent) {
      throw const AiCallException(
        kind: AiFailureKind.emptyResponse,
        message: '模型没有给出可用建议，请重试或换一个模型。',
        retryable: true,
      );
    }

    final now = _clock.now();
    final record = AiAnalysisRecord(
      id: _ids.next(),
      createdAt: now,
      triggerKey: trigger,
      promptVersion: PromptTemplates.analysisVersion,
      model: config.model,
      snapshot: AiAnalysisSnapshot.fromStats(
        current,
        day: studyDayKey(now),
      ),
      result: result,
    );
    final stored = await _analyses.insertIfAbsent(record);
    // 幂等：同一条建议重复写也只会更新同一行记忆。
    await _memory.recordSuggestion(stored);
    return stored;
  }
}
