import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/providers.dart';
import '../../core/failure.dart';
import '../../domain/entities/word_book.dart';

/// P02 新建词书弹层：名称为空、重名、超 30 字都在行内拦截。
class CreateBookDialog extends ConsumerStatefulWidget {
  const CreateBookDialog({super.key, required this.existingNames});

  final List<String> existingNames;

  @override
  ConsumerState<CreateBookDialog> createState() => _CreateBookDialogState();
}

class _CreateBookDialogState extends ConsumerState<CreateBookDialog> {
  late final TextEditingController _name;
  int _limit = 20;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: '我的词书 ${widget.existingNames.length + 1}');
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '给词书起个名字吧');
      return;
    }
    if (name.runes.length > 30) {
      setState(() => _error = '名称最多 30 个字（当前 ${name.runes.length}）');
      return;
    }
    if (widget.existingNames.any((existing) => existing.trim().toLowerCase() == name.toLowerCase())) {
      setState(() => _error = '已经有同名词书了，换个名字或直接导入到那本');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final book = await ref.read(wordBookRepositoryProvider).create(
            name: name,
            dailyNewLimit: _limit,
          );
      if (!mounted) return;
      Navigator.of(context).pop<WordBook>(book);
    } on ValidationFailure catch (failure) {
      if (mounted) setState(() => _error = failure.message);
    } on Object catch (error) {
      if (mounted) setState(() => _error = '创建失败，请重试。（$error）');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建词书'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: 30,
              decoration: InputDecoration(labelText: '词书名称', errorText: _error),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                const Expanded(child: Text('每日新词上限')),
                IconButton(
                  onPressed: _limit <= 0 ? null : () => setState(() => _limit -= 5),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
                Text('$_limit', style: const TextStyle(fontWeight: FontWeight.w600)),
                IconButton(
                  onPressed: _limit >= 200 ? null : () => setState(() => _limit += 5),
                  icon: const Icon(Icons.add_circle_outline),
                ),
              ],
            ),
            Text(
              '先建空书，之后再导入；上限随时可在计划页调整（0 = 只复习）。',
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('创建'),
        ),
      ],
    );
  }
}
