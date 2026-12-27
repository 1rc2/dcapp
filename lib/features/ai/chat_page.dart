import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/ai_providers.dart';
import '../../app/di/providers.dart';
import '../../domain/ai/ai_availability.dart';
import '../../domain/ai/ai_chat.dart';
import '../../domain/ai/ai_failure.dart';
import '../../domain/ai/ai_provider.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/entities/word_item.dart';
import '../common/status_views.dart';
import 'ai_guide.dart';
import 'chat_controller.dart';

/// A2 AI 对话：流式渲染、停止保留、重试替换、清空二次确认、单条复制。
///
/// 与词书的关系只体现在「引用 chip」上：词条内容作为一条上下文发出，
/// 对话本身不产生词条、不改释义、不写任何调度字段。
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key, this.wordId, this.bookId});

  final String? wordId;
  final String? bookId;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  ChatController? _controller;
  AiAvailability? _availability;
  String? _bootError;
  WordItem? _reference;
  String? _inputError;
  bool _booting = true;

  @override
  void initState() {
    super.initState();
    _bootstrap();
    _loadReference();
  }

  @override
  void dispose() {
    _controller?.removeListener(_onChanged);
    _controller?.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _bootstrap() async {
    setState(() {
      _booting = true;
      _bootError = null;
    });
    AiAvailability availability;
    try {
      availability = await ref.read(aiAvailabilityProvider.future);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _booting = false;
        _bootError = 'AI 配置读取失败：$error';
      });
      return;
    }
    if (!mounted) return;
    if (!availability.ready) {
      setState(() {
        _availability = availability;
        _booting = false;
      });
      return;
    }
    final config = availability.config as AiProviderConfig;
    try {
      final key = await ref.read(aiProviderRepositoryProvider).readKey(config);
      if (!mounted) return;
      if (key == null || key.trim().isEmpty) {
        setState(() {
          _availability = AiAvailability(
            state: AiConfigState.missingKey,
            config: config,
          );
          _booting = false;
        });
        return;
      }
      // 本地记忆只发有界摘要；读取失败就按空记忆继续，绝不阻塞对话。
      final memoryDigest = await ref.read(aiMemoryServiceProvider).digest();
      if (!mounted) return;
      final controller = ChatController(
        repository: ref.read(chatRepositoryProvider),
        client: ref.read(aiChatStreamClientProvider),
        baseUrl: config.baseUrl,
        apiKey: key,
        model: config.model,
        memoryDigest: memoryDigest,
      );
      await controller.load();
      if (!mounted) {
        controller.dispose();
        return;
      }
      controller.addListener(_onChanged);
      setState(() {
        _controller = controller;
        _availability = availability;
        _booting = false;
      });
      _onChanged();
    } on AiKeyUnavailable catch (error) {
      if (!mounted) return;
      setState(() {
        _availability = AiAvailability(
          state: AiConfigState.keyUnreadable,
          config: config,
          keyError: error.message,
        );
        _booting = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _bootError = 'AI 对话初始化失败：$error';
        _booting = false;
      });
    }
  }

  Future<void> _loadReference() async {
    final wordId = widget.wordId;
    if (wordId == null) return;
    try {
      final item = await ref.read(wordItemRepositoryProvider).findById(wordId);
      if (mounted) setState(() => _reference = item);
    } on Object {
      // 引用词读不到不影响对话，静默降级。
    }
  }

  Future<void> _configure() async {
    await context.push('/settings/ai');
    if (!mounted) return;
    ref.invalidate(aiAvailabilityProvider);
    await _bootstrap();
  }

  Future<void> _send() async {
    final controller = _controller;
    if (controller == null) return;
    final text = _input.text;
    final error = ChatController.validateInput(text);
    if (error != null) {
      setState(() => _inputError = error);
      return;
    }
    final reference = _reference;
    final payload = reference == null
        ? text.trim()
        : '【引用词条】${reference.word}：'
              '${reference.primaryDefinition?.text ?? '（暂无释义）'}'
              '（来源：${_sourceLabel(reference.primaryDefinition?.source)}）\n\n'
              '${text.trim()}';
    _input.clear();
    setState(() {
      _inputError = null;
      _reference = null;
    });
    await controller.send(payload);
  }

  Future<void> _confirmClear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('开始新会话？'),
        content: const Text('当前对话会被清空，不可恢复（不影响词书与学习记录）。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('新会话'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _controller?.clear();
    if (mounted) showToast(context, '已开始新会话');
  }

  void _copy(String content) {
    Clipboard.setData(ClipboardData(text: content));
    showToast(context, '已复制');
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 对话'),
        actions: [
          if (controller != null && controller.messages.isNotEmpty)
            IconButton(
              tooltip: '新会话',
              onPressed: _confirmClear,
              icon: const Icon(Icons.add_comment_outlined),
            ),
        ],
      ),
      body: _booting
          ? const ListSkeleton(count: 3)
          : _bootError != null
          ? ErrorBlock(message: _bootError!, onRetry: _bootstrap)
          : _availability != null && !_availability!.ready
          ? AiGuideCard(
              availability: _availability!,
              onConfigure: _configure,
              onBack: () => context.pop(),
            )
          : _buildChat(controller!),
    );
  }

  Widget _buildChat(ChatController controller) {
    final messages = controller.messages;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Expanded(
          child: messages.isEmpty
              ? const EmptyState(
                  icon: Icons.forum_outlined,
                  title: '问点什么吧',
                  message: '可以问单词辨析、例句、语法，或让 AI 帮你改写句子。'
                      '对话不会写入词书，也不影响复习计划。',
                )
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  itemCount: messages.length + (controller.omittedCount > 0 ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (controller.omittedCount > 0 && index == 0) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(
                          '更早的 ${controller.omittedCount} 条不再作为上下文',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      );
                    }
                    final offset = controller.omittedCount > 0 ? 1 : 0;
                    final message = messages[index - offset];
                    final isLast = index == messages.length + offset - 1;
                    return _MessageBubble(
                      message: message,
                      streaming:
                          controller.sending && isLast && message.isAssistant,
                      showRetry:
                          isLast &&
                          message.isAssistant &&
                          !controller.sending,
                      onCopy: () => _copy(message.content),
                      onRetry: controller.retryLast,
                    );
                  },
                ),
        ),
        if (controller.lastError != null && !controller.sending)
          _FailureBar(
            failure: controller.lastError!,
            onRetry: controller.canRetry ? controller.retryLast : null,
            onConfigure: _configure,
          ),
        if (_reference != null) _ReferenceChip(
          item: _reference!,
          onRemove: () => setState(() => _reference = null),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    minLines: 1,
                    maxLines: 4,
                    maxLength: ChatLimits.maxInputChars,
                    maxLengthEnforcement: MaxLengthEnforcement.none,
                    enabled: !controller.sending,
                    decoration: InputDecoration(
                      hintText: controller.sending ? '正在生成…' : '问点什么…',
                      isDense: true,
                      counterText:
                          '${_input.text.runes.length}/${ChatLimits.maxInputChars}',
                      errorText: _inputError,
                    ),
                    onChanged: (_) => setState(() {
                      _inputError = _input.text.runes.length >
                              ChatLimits.maxInputChars
                          ? '超出 ${ChatLimits.maxInputChars} 字符，请删减后再发。'
                          : null;
                    }),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: controller.sending ? '停止' : '发送',
                  onPressed: controller.sending
                      ? controller.stop
                      : () {
                          if (_inputError != null) return;
                          _send();
                        },
                  icon: Icon(
                    controller.sending
                        ? Icons.stop_circle_outlined
                        : Icons.send,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static String _sourceLabel(DefinitionSource? source) => switch (source) {
    DefinitionSource.userImport => '我导入',
    DefinitionSource.localDict => '内置词库',
    DefinitionSource.ai => 'AI',
    null => '未知',
  };
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.streaming,
    required this.showRetry,
    required this.onCopy,
    required this.onRetry,
  });

  final ChatMessage message;
  final bool streaming;
  final bool showRetry;
  final VoidCallback onCopy;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final assistant = message.isAssistant;
    final content = streaming
        ? '${message.content}▍'
        : message.content.isEmpty
        ? (message.state == ChatMessageState.error ? '（没有生成内容）' : '（空）')
        : message.content;

    return Align(
      alignment: assistant ? Alignment.centerLeft : Alignment.centerRight,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.86,
        ),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        decoration: BoxDecoration(
          color: assistant
              ? scheme.surfaceContainerHighest.withValues(alpha: 0.7)
              : scheme.primaryContainer.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (assistant)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '${message.model ?? 'AI'} · 约 ${estimateTokens(message.content)} tokens',
                  style: TextStyle(
                    fontSize: 10,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            SelectableText(content, style: const TextStyle(fontSize: 14, height: 1.45)),
            if (assistant) ...[
              const SizedBox(height: 2),
              Row(
                children: [
                  if (message.state == ChatMessageState.stopped)
                    Text(
                      '已停止',
                      style: TextStyle(fontSize: 11, color: scheme.error),
                    ),
                  if (message.state == ChatMessageState.error)
                    Text(
                      '回答不完整',
                      style: TextStyle(fontSize: 11, color: scheme.error),
                    ),
                  const Spacer(),
                  if (showRetry)
                    TextButton(
                      onPressed: onRetry,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: const Text('重试'),
                    ),
                  IconButton(
                    tooltip: '复制',
                    onPressed: message.content.isEmpty ? null : onCopy,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.copy_outlined, size: 16),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ReferenceChip extends StatelessWidget {
  const _ReferenceChip({required this.item, required this.onRemove});

  final WordItem item;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final definition = item.primaryDefinition?.text ?? '（暂无释义）';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Row(
        children: [
          InputChip(
            label: Text(
              '${item.word} · $definition',
              overflow: TextOverflow.ellipsis,
            ),
            onDeleted: onRemove,
            deleteIcon: const Icon(Icons.close, size: 16),
          ),
        ],
      ),
    );
  }
}

class _FailureBar extends StatelessWidget {
  const _FailureBar({
    required this.failure,
    required this.onRetry,
    required this.onConfigure,
  });

  final AiCallException failure;
  final VoidCallback? onRetry;
  final VoidCallback onConfigure;

  @override
  Widget build(BuildContext context) {
    final isConfig = failure.kind.isConfigProblem;
    return NoticeBar(
      message: failure.message,
      severity: NoticeSeverity.error,
      actionLabel: isConfig ? '去配置' : '重试',
      onAction: isConfig ? onConfigure : onRetry,
    );
  }
}
