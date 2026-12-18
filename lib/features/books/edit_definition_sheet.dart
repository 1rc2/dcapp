import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/providers.dart';
import '../../core/failure.dart';
import '../../core/text/word_normalizer.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/entities/word_item.dart';
import '../common/source_tag.dart';

/// P06a 释义编辑弹层：编辑主释义、删除释义、补缺失释义。
class EditDefinitionSheet extends ConsumerStatefulWidget {
  const EditDefinitionSheet({super.key, required this.item});

  final WordItem item;

  @override
  ConsumerState<EditDefinitionSheet> createState() =>
      _EditDefinitionSheetState();
}

class _EditDefinitionSheetState extends ConsumerState<EditDefinitionSheet> {
  late final TextEditingController _controller;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: widget.item.primaryDefinition?.text ?? '',
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final text = normalizeDefinitionDisplay(_controller.text);
    if (text.isEmpty) {
      setState(() => _error = '释义不能全是空格；想先跳过可以点取消。');
      return;
    }
    if (text.runes.length > 200) {
      setState(() => _error = '最多 200 字，建议精简到一句中文释义。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final repository = ref.read(wordItemRepositoryProvider);
      final primary = widget.item.primaryDefinition;
      if (primary == null) {
        await repository.addDefinition(wordItemId: widget.item.id, text: text);
      } else {
        await repository.updateDefinition(
          wordItemId: widget.item.id,
          definitionId: primary.id,
          text: text,
        );
      }
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context, true);
      messenger.showSnackBar(
        const SnackBar(content: Text('已保存。这条已标记为「我导入」并加粗。')),
      );
    } on ValidationFailure catch (failure) {
      if (mounted) setState(() => _error = failure.message);
    } on Object catch (error) {
      if (mounted) setState(() => _error = '保存失败，内容还在，可以再试一次。（$error）');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete(WordDefinition definition) async {
    final primary = widget.item.primaryDefinition;
    final isPrimary = primary?.id == definition.id;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(isPrimary ? '删除主释义？' : '删除这条释义？'),
        content: Text(
          isPrimary ? '删除后这个词就没有你的释义了，若还有词库释义会自动升为主位。' : '删除后该条释义不再展示。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(wordItemRepositoryProvider).deleteDefinition(definition.id);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.pop(context, true);
    messenger.showSnackBar(const SnackBar(content: Text('已删除这条释义')));
  }

  String get _initialText => widget.item.primaryDefinition?.text ?? '';

  /// 有未保存的修改时，返回/取消都要确认，避免误触丢内容。
  bool get _dirty => _controller.text.trim() != _initialText.trim();

  Future<void> _requestClose() async {
    if (!_dirty) {
      Navigator.pop(context);
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃未保存的修改？'),
        content: const Text('这条释义还没保存，返回后会丢失。'),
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
    if (discard == true && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final primary = item.primaryDefinition;
    final supplements = item.supplementaryDefinitions;
    return PopScope(
      canPop: !_dirty || _saving,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _requestClose();
      },
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      item.word,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (item.phonetic != null)
                    Text(
                      '/${item.phonetic}/',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Text(
                    '主释义',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                  if (primary != null)
                    SourceTag(source: primary.source)
                  else
                    const Text('缺失'),
                  const Spacer(),
                  if (primary != null)
                    IconButton(
                      tooltip: '删除主释义',
                      onPressed: () => _delete(primary),
                      icon: const Icon(Icons.delete_outline, size: 20),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _controller,
                maxLines: 3,
                maxLength: 200,
                decoration: InputDecoration(
                  hintText: '例如：v.抛弃，放弃',
                  errorText: _error,
                  counterText: '${_controller.text.runes.length}/200',
                ),
                onChanged: (_) => setState(() {}),
              ),
              if (supplements.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text(
                  '补充释义（只读，可删除）',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                for (final supplement in supplements)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(
                      supplement.text,
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: SourceTag(source: supplement.source),
                    trailing: IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => _delete(supplement),
                    ),
                  ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _saving ? null : _requestClose,
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('保存'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
