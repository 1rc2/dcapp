import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/ai_providers.dart';
import '../../domain/ai/ai_connection.dart';
import '../../domain/ai/ai_failure.dart';
import '../../domain/ai/ai_presets.dart';
import '../../domain/ai/ai_provider.dart';
import '../common/status_views.dart';

/// P21 AI 服务商配置。
///
/// 设计口径（06 文档 A1）：
///   * 预设只负责带出 Base URL 与模型名，两者都可编辑；
///   * Key 只写系统安全存储，页面上不再回显明文，只显示尾 4 位；
///   * 测试连接固定 10s 超时，失败必须落到 10 类文案之一；
///   * 没有 Key 时其他 AI 入口统一置灰并引导到这里。
class AiConfigPage extends ConsumerStatefulWidget {
  const AiConfigPage({super.key});

  @override
  ConsumerState<AiConfigPage> createState() => _AiConfigPageState();
}

class _AiConfigPageState extends ConsumerState<AiConfigPage> {
  final _baseUrl = TextEditingController();
  final _model = TextEditingController();
  final _apiKey = TextEditingController();

  AiProviderPreset _preset = aiProviderPresets.first;
  AiProviderConfig? _existing;
  String _savedKeyMask = '';
  // 进入页面时的快照：用于返回时的未保存确认。
  String _initialBaseUrl = '';
  String _initialModel = '';
  String? _keyError;
  String? _fieldError;
  String? _errorField;
  bool _showKey = false;
  bool _loading = true;
  bool _testing = false;
  bool _saving = false;
  AiConnectionResult? _testResult;

  @override
  void initState() {
    super.initState();
    _applyPreset(_preset, overwrite: true);
    _initialBaseUrl = _baseUrl.text.trim();
    _initialModel = _model.text.trim();
    _load();
  }

  @override
  void dispose() {
    _baseUrl.dispose();
    _model.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final repository = ref.read(aiProviderRepositoryProvider);
      final config = await repository.active();
      if (!mounted) return;
      if (config == null) {
        setState(() => _loading = false);
        return;
      }
      final preset = presetById(config.providerId);
      setState(() {
        _existing = config;
        _preset = preset;
        _baseUrl.text = config.baseUrl;
        _model.text = config.model;
        _initialBaseUrl = config.baseUrl.trim();
        _initialModel = config.model.trim();
        _loading = false;
      });
      try {
        final key = await repository.readKey(config);
        if (!mounted) return;
        setState(() => _savedKeyMask = maskApiKey(key ?? ''));
      } on AiKeyUnavailable catch (error) {
        if (!mounted) return;
        setState(() => _keyError = error.message);
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _keyError = '配置读取失败：$error';
      });
    }
  }

  void _applyPreset(AiProviderPreset preset, {bool overwrite = false}) {
    if (preset.isCustom) {
      if (overwrite) _baseUrl.text = '';
      if (overwrite) _model.text = '';
      return;
    }
    if (overwrite) {
      _baseUrl.text = preset.baseUrl;
      _model.text = preset.defaultModel;
    }
  }

  void _onPresetChanged(AiProviderPreset? preset) {
    if (preset == null) return;
    setState(() {
      _preset = preset;
      _applyPreset(preset, overwrite: true);
      _testResult = null;
      _fieldError = null;
      _errorField = null;
    });
  }

  bool get _hasSavedKey => _savedKeyMask.isNotEmpty;

  /// 表单是否改过：Base URL / 模型名与进入时不同，或刚输入了新 Key。
  bool get _isDirty =>
      _baseUrl.text.trim() != _initialBaseUrl ||
      _model.text.trim() != _initialModel ||
      _apiKey.text.trim().isNotEmpty;

  Future<void> _confirmDiscard() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃未保存的修改？'),
        content: const Text('你改过的 Base URL、模型名或 API Key 还没保存，返回后会丢失。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('放弃'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) context.pop();
  }

  AiConfigIssue? _validate() {
    final keyRequired = !_hasSavedKey && _apiKey.text.trim().isEmpty;
    return validateAiConfig(
      baseUrl: _baseUrl.text,
      model: _model.text,
      apiKey: _apiKey.text,
      keyRequired: keyRequired,
    );
  }

  Future<String?> _resolveKey() async {
    final typed = _apiKey.text.trim();
    if (typed.isNotEmpty) return typed;
    final existing = _existing;
    if (existing == null) return null;
    try {
      return await ref.read(aiProviderRepositoryProvider).readKey(existing);
    } on AiKeyUnavailable catch (error) {
      if (mounted) setState(() => _keyError = error.message);
      return null;
    }
  }

  void _showIssue(AiConfigIssue issue) {
    setState(() {
      _fieldError = issue.message;
      _errorField = issue.field;
      _testResult = null;
    });
  }

  Future<void> _test() async {
    final issue = _validate();
    if (issue != null) {
      _showIssue(issue);
      return;
    }
    setState(() {
      _testing = true;
      _testResult = null;
      _fieldError = null;
      _errorField = null;
    });
    final apiKey = await _resolveKey();
    if (!mounted) return;
    if (apiKey == null || apiKey.trim().isEmpty) {
      setState(() {
        _testing = false;
        _keyError = '没有可用的 Key，请重新填写。';
      });
      return;
    }
    final result = await ref
        .read(aiConnectionTesterProvider)
        .test(
          baseUrl: normalizeBaseUrl(_baseUrl.text),
          apiKey: apiKey,
          model: _model.text.trim(),
        );
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testResult = result;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final issue = _validate();
    if (issue != null) {
      _showIssue(issue);
      return;
    }
    setState(() {
      _saving = true;
      _fieldError = null;
      _errorField = null;
    });
    try {
      final repository = ref.read(aiProviderRepositoryProvider);
      final typedKey = _apiKey.text.trim();
      final config = await repository.save(
        AiProviderDraft(
          id: _existing?.id,
          providerId: _preset.id,
          displayName: _preset.name,
          baseUrl: _baseUrl.text,
          model: _model.text,
        ),
        apiKey: typedKey.isEmpty ? null : typedKey,
      );
      if (_testResult != null) {
        await repository.markTested(config.id, ok: _testResult!.ok);
      }
      ref.invalidate(aiAvailabilityProvider);
      if (!mounted) return;
      showToast(context, '已保存并启用「${config.displayName} · ${config.model}」');
      context.pop();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _fieldError = error.toString();
        _errorField = null;
      });
    }
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除 AI 配置？'),
        content: const Text('会从本机安全存储删除这个 Key，并清空 Base URL 与模型名。词书与学习记录不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(aiProviderRepositoryProvider).clear();
    ref.invalidate(aiAvailabilityProvider);
    if (!mounted) return;
    showToast(context, '已清除 AI 配置');
    context.pop();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_isDirty || _saving,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _confirmDiscard();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('AI 服务商')),
        body: _loading
            ? const ListSkeleton(count: 4)
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  if (_keyError != null)
                    NoticeBar(
                      message: _keyError!,
                      severity: NoticeSeverity.warning,
                    ),
                  DropdownButtonFormField<AiProviderPreset>(
                    initialValue: _preset,
                    decoration: const InputDecoration(
                      labelText: '服务商预设',
                      helperText: '预设只带出默认地址与模型，下面两项都可以改。',
                    ),
                    items: [
                      for (final preset in aiProviderPresets)
                        DropdownMenuItem(
                          value: preset,
                          child: Text(preset.name),
                        ),
                    ],
                    onChanged: _testing || _saving ? null : _onPresetChanged,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _baseUrl,
                    enabled: !_testing && !_saving,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Base URL',
                      hintText: 'https://api.deepseek.com/v1',
                      helperText: '只接受 https://；本机调试可用 http://localhost。',
                      errorText: _errorField == 'baseUrl' ? _fieldError : null,
                    ),
                    onChanged: (_) => setState(() => _testResult = null),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _model,
                    enabled: !_testing && !_saving,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: '模型名',
                      hintText: _preset.defaultModel.isEmpty
                          ? 'deepseek-chat'
                          : _preset.defaultModel,
                      helperText: _preset.modelHint ?? '填服务商控制台里列出的模型名。',
                      errorText: _errorField == 'model' ? _fieldError : null,
                    ),
                    onChanged: (_) => setState(() => _testResult = null),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _apiKey,
                    enabled: !_testing && !_saving,
                    obscureText: !_showKey,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'API Key',
                      hintText: _hasSavedKey
                          ? '已保存 $_savedKeyMask，留空表示不修改'
                          : '粘贴你的 API Key',
                      helperText:
                          '只保存在本机安全存储（Keychain / Keystore），不进数据库、不进导出文件、不进日志。',
                      errorText: _errorField == 'apiKey' ? _fieldError : null,
                      suffixIcon: IconButton(
                        tooltip: _showKey ? '隐藏' : '显示',
                        onPressed: () => setState(() => _showKey = !_showKey),
                        icon: Icon(
                          _showKey
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                      ),
                    ),
                    onChanged: (_) => setState(() => _testResult = null),
                  ),
                  if (_fieldError != null && _errorField == null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _fieldError!,
                        style: TextStyle(fontSize: 12, color: scheme.error),
                      ),
                    ),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: _testing || _saving ? null : _test,
                    icon: _testing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.wifi_tethering),
                    label: Text(_testing ? '正在测试（最长 10 秒）…' : '测试连接'),
                  ),
                  if (_testResult != null) ...[
                    const SizedBox(height: 12),
                    _TestBanner(result: _testResult!, onRetry: _test),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _testing || _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.check),
                    label: Text(_saving ? '正在保存…' : '保存并启用'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                  ),
                  if (_existing != null) ...[
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _testing || _saving ? null : _clear,
                      style: TextButton.styleFrom(
                        foregroundColor: scheme.error,
                      ),
                      child: const Text('清除配置与 Key'),
                    ),
                  ],
                  const SizedBox(height: 24),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.6,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '你的 Key 只保存在本机安全存储里，不会上传到我们的服务器。使用 AI 时，'
                      '本次选中的单词与释义会直接发送到你自己配置的服务商，按该服务商的规则计费与处理。'
                      '我们不经手、不代付、不留存这些内容。\n\n'
                      'AI 生成内容可能出错，释义请以词书与原始来源为准；不配置 AI 也能正常背单词。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _TestBanner extends StatelessWidget {
  const _TestBanner({required this.result, required this.onRetry});

  final AiConnectionResult result;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final failure = result.failure;
    if (failure == null) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFE8F5E9),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          '连接正常（${result.model}，延迟 ${result.latency.inMilliseconds}ms）',
          style: const TextStyle(fontSize: 13, color: Color(0xFF1B5E20)),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEBEE),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            failure.message,
            style: TextStyle(fontSize: 13, color: scheme.error),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              if (failure.kind.actionLabel == '重试')
                TextButton(onPressed: onRetry, child: const Text('重试'))
              else
                Text(
                  '下一步：${failure.kind.actionLabel}',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
