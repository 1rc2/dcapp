import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/ai/ai_presets.dart';

void main() {
  test('五个预设：DeepSeek 默认，自定义排最后', () {
    expect(aiProviderPresets, hasLength(5));
    expect(aiProviderPresets.first.id, 'deepseek');
    expect(aiProviderPresets.last.id, customProviderId);
    expect(aiProviderPresets.last.isCustom, isTrue);
    for (final preset in aiProviderPresets) {
      expect(preset.name, isNotEmpty);
      expect(preset.baseUrl, isNotEmpty);
    }
  });

  test('Base URL 规范化：去尾斜杠、兼容完整接口地址', () {
    expect(
      normalizeBaseUrl('https://api.deepseek.com/v1/'),
      'https://api.deepseek.com/v1',
    );
    expect(
      normalizeBaseUrl('https://api.deepseek.com/v1/chat/completions'),
      'https://api.deepseek.com/v1',
    );
    expect(normalizeBaseUrl('  https://a.com/v1//  '), 'https://a.com/v1');
  });

  test('Base URL 只接受 https，本机调试允许 http', () {
    expect(isAllowedBaseUrl('https://api.deepseek.com/v1'), isTrue);
    expect(isAllowedBaseUrl('http://api.deepseek.com'), isFalse);
    expect(isAllowedBaseUrl('http://localhost:8080/v1'), isTrue);
    expect(isAllowedBaseUrl('http://127.0.0.1:8080'), isTrue);
    expect(isAllowedBaseUrl('api.deepseek.com'), isFalse);
    expect(isAllowedBaseUrl(''), isFalse);
  });

  test('配置校验：地址、模型、Key 分别报错', () {
    expect(
      validateAiConfig(baseUrl: '', model: 'm', apiKey: 'sk-12345678')?.field,
      'baseUrl',
    );
    expect(
      validateAiConfig(
        baseUrl: 'http://example.com',
        model: 'm',
        apiKey: 'sk-12345678',
      )?.field,
      'baseUrl',
    );
    expect(
      validateAiConfig(
        baseUrl: 'https://a.com',
        model: '  ',
        apiKey: 'sk-12345678',
      )?.field,
      'model',
    );
    expect(
      validateAiConfig(baseUrl: 'https://a.com', model: 'm', apiKey: '')?.field,
      'apiKey',
    );
    expect(
      validateAiConfig(
        baseUrl: 'https://a.com',
        model: 'm',
        apiKey: 'sk-1',
      )?.field,
      'apiKey',
    );
    // 已有 Key 时留空不拦保存
    expect(
      validateAiConfig(
        baseUrl: 'https://a.com',
        model: 'm',
        apiKey: '',
        keyRequired: false,
      ),
      isNull,
    );
  });

  test('密钥掩码只露尾 4 位', () {
    expect(maskApiKey('sk-1234567890abcd'), 'sk-****abcd');
    expect(maskApiKey('12345678'), '****5678');
    expect(maskApiKey('abc'), '****');
    expect(maskApiKey(''), '');
  });
}
