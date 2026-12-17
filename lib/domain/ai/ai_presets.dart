/// AI 服务商预设与配置校验（纯 Dart，可单测）。
///
/// 四家都兼容 OpenAI 的 `/chat/completions` 协议，因此只需要一个适配器 +
/// 一张配置表；差异集中在 baseUrl、模型名与少量参数上。
///
/// 注意：模型名只是「带出的默认值」，用户必须能改——各家模型迭代很快，
/// 把模型写死成唯一值会让 App 在服务商改名后直接不可用。
library;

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

  bool get isCustom => id == customProviderId;
}

/// 自定义预设的 id：允许用户填自建网关，但仍强制 HTTPS（本机调试除外）。
const String customProviderId = 'custom';

const List<AiProviderPreset> aiProviderPresets = [
  AiProviderPreset(
    id: 'deepseek',
    name: 'DeepSeek（默认）',
    baseUrl: 'https://api.deepseek.com/v1',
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
    name: '通义（百炼）',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    defaultModel: 'qwen-plus',
    modelHint: 'qwen-plus / qwen-turbo',
  ),
  AiProviderPreset(
    id: customProviderId,
    name: '自定义（OpenAI 兼容）',
    baseUrl: 'https://',
    defaultModel: '',
    modelHint: '必须兼容 POST /chat/completions，例如自建 one-api 网关',
  ),
];

AiProviderPreset presetById(String id) => aiProviderPresets.firstWhere(
  (preset) => preset.id == id,
  orElse: () => aiProviderPresets.last,
);

/// 规范化 Base URL：去空格、去尾部 `/`，并兼容用户直接粘贴完整的接口地址。
String normalizeBaseUrl(String input) {
  var url = input.trim();
  while (url.endsWith('/')) {
    url = url.substring(0, url.length - 1);
  }
  const suffix = '/chat/completions';
  if (url.endsWith(suffix)) {
    url = url.substring(0, url.length - suffix.length);
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
  }
  return url;
}

/// 只接受 HTTPS；`http://` 仅允许本机调试地址。
bool isAllowedBaseUrl(String baseUrl) {
  final uri = Uri.tryParse(baseUrl);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  return uri.scheme == 'http' &&
      (uri.host == 'localhost' || uri.host == '127.0.0.1');
}

/// 配置校验结果：`field` 用于 UI 定位输入框。
class AiConfigIssue {
  const AiConfigIssue(this.field, this.message);

  final String field;
  final String message;
}

/// 校验 Base URL / 模型名 / Key。
///
/// [keyRequired] 只在「首次保存」或「Key 被清空后重新填写」时为 true；
/// 已有密钥时留空表示不修改，不能因此拦住保存。
AiConfigIssue? validateAiConfig({
  required String baseUrl,
  required String model,
  required String apiKey,
  bool keyRequired = true,
}) {
  final normalized = normalizeBaseUrl(baseUrl);
  if (normalized.isEmpty) {
    return const AiConfigIssue('baseUrl', '请填写 Base URL。');
  }
  if (!isAllowedBaseUrl(normalized)) {
    return const AiConfigIssue(
      'baseUrl',
      'Base URL 需要以 https:// 开头（本机调试可用 http://localhost）。',
    );
  }
  if (model.trim().isEmpty) {
    return const AiConfigIssue('model', '请填写模型名，例如 deepseek-chat。');
  }
  if (keyRequired && apiKey.trim().isEmpty) {
    return const AiConfigIssue('apiKey', '请填写 API Key。');
  }
  if (apiKey.trim().isNotEmpty && apiKey.trim().length < 8) {
    return const AiConfigIssue('apiKey', 'Key 看起来太短了，请检查是否复制完整。');
  }
  return null;
}

/// 保存后只展示尾 4 位：`sk-****3f2a`。
String maskApiKey(String key) {
  final trimmed = key.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.length <= 4) return '****';
  final prefix = trimmed.startsWith('sk-') ? 'sk-' : '';
  return '$prefix****${trimmed.substring(trimmed.length - 4)}';
}
