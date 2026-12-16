/// AI 服务商预设。
///
/// 四家都兼容 OpenAI 的 `/chat/completions` 协议，因此只需要一个适配器 +
/// 一张配置表；差异集中在 baseUrl、模型名与少量参数上。
class AiProviderPreset {
  const AiProviderPreset({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.defaultModel,
    this.modelHint,
    this.supportsJsonMode = true,
  });

  final String id;
  final String name;
  final String baseUrl;
  final String defaultModel;
  final String? modelHint;
  final bool supportsJsonMode;
}

const List<AiProviderPreset> aiProviderPresets = [
  AiProviderPreset(
    id: 'deepseek',
    name: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com',
    defaultModel: 'deepseek-chat',
    modelHint: 'deepseek-chat / deepseek-reasoner',
  ),
  AiProviderPreset(
    id: 'openai',
    name: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
    modelHint: 'gpt-4o-mini / gpt-4.1-mini',
  ),
  AiProviderPreset(
    id: 'doubao',
    name: '豆包（火山方舟）',
    baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
    defaultModel: 'doubao-1-5-lite-32k-250115',
    modelHint: '填写方舟推理接入点 ID（ep-xxxx）或模型名',
  ),
  AiProviderPreset(
    id: 'qwen',
    name: '通义千问',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    defaultModel: 'qwen-plus',
    modelHint: 'qwen-plus / qwen-turbo',
  ),
];

/// 自定义服务商：允许用户填自建网关，但仍强制 HTTPS（除本机调试）。
String normalizeBaseUrl(String input) {
  var url = input.trim();
  if (url.endsWith('/')) url = url.substring(0, url.length - 1);
  if (url.endsWith('/chat/completions')) {
    url = url.substring(0, url.length - '/chat/completions'.length);
  }
  return url;
}

bool isAllowedBaseUrl(String baseUrl) {
  final uri = Uri.tryParse(baseUrl);
  if (uri == null) return false;
  if (uri.scheme == 'https') return true;
  return uri.scheme == 'http' && (uri.host == 'localhost' || uri.host == '127.0.0.1');
}
