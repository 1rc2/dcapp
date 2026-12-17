import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../domain/import/import_models.dart';
import '../common/status_views.dart';
import 'import_flow_args.dart';

/// P04 粘贴导入：实时统计 + 软/硬上限提示，解析后统一进预览。
class PasteImportPage extends ConsumerStatefulWidget {
  const PasteImportPage({super.key, required this.bookId});

  final String bookId;

  @override
  ConsumerState<PasteImportPage> createState() => _PasteImportPageState();
}

class _PasteImportPageState extends ConsumerState<PasteImportPage> {
  final _controller = TextEditingController();
  bool _parsing = false;
  String? _error;
  bool _showRaw = false;
  bool _allowPop = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 返回/手势退出时保护未提交的草稿：粘贴几百行后误触返回不该直接丢。
  Future<void> _confirmExit() async {
    if (_controller.text.trim().isEmpty) {
      setState(() => _allowPop = true);
      if (mounted) Navigator.pop(context);
      return;
    }
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃这次粘贴？'),
        content: Text('已经粘贴的 ${_lines.length} 行还没导入，退出就没了。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续编辑'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('放弃'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) {
      setState(() => _allowPop = true);
      Navigator.pop(context);
    }
  }

  List<String> get _lines => _controller.text
      .split(RegExp(r'\r\n|\r|\n'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);

  Future<void> _parse() async {
    final text = _controller.text;
    if (text.trim().isEmpty) {
      setState(() => _error = '还没有内容，先粘贴一些单词吧。');
      return;
    }
    setState(() {
      _parsing = true;
      _error = null;
    });
    try {
      final pipeline = await ref.read(importPipelineProvider.future);
      final preview = await pipeline.prepare(
        ImportRequest(mode: ImportMode.paste, pastedText: text),
        wordBookId: widget.bookId,
      );
      if (!mounted) return;
      if (preview.rows.isEmpty) {
        setState(() {
          _error = '没有解析出任何单词，可能分隔符不对。支持「单词」「单词|释义」「单词+Tab+释义」三种写法。';
          _showRaw = false;
        });
        return;
      }
      final overview = await ref.read(
        bookOverviewProvider(widget.bookId).future,
      );
      if (!mounted) return;
      unawaited(
        context.push(
          '/import/${widget.bookId}/preview',
          extra: ImportPreviewArgs(
            preview: preview,
            bookId: widget.bookId,
            bookName: overview?.book.name ?? '',
            existingWords: overview?.stats.total ?? 0,
          ),
        ),
      );
    } on ImportDecodeException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on Object catch (error) {
      if (mounted) setState(() => _error = '解析失败：$error');
    } finally {
      if (mounted) setState(() => _parsing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final overview = ref
        .watch(bookOverviewProvider(widget.bookId))
        .asData
        ?.value;
    final remainingCapacity = (10000 - (overview?.stats.total ?? 0)).clamp(
      0,
      10000,
    );
    final lines = _lines;
    var withDefinition = 0;
    var onlyWord = 0;
    var invalid = 0;
    for (final line in lines) {
      final firstCell = line.split(RegExp(r'[|\t]')).first;
      if (!RegExp(r'[A-Za-z]').hasMatch(firstCell)) {
        invalid++;
      } else if (line.contains('|') || line.contains('\t')) {
        withDefinition++;
      } else {
        onlyWord++;
      }
    }
    final scheme = Theme.of(context).colorScheme;

    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _confirmExit();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('粘贴导入')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _controller,
              minLines: 8,
              maxLines: 14,
              onChanged: (_) => setState(() => _error = null),
              decoration: const InputDecoration(
                hintText:
                    '每行一个单词，例如：\nabandon|v.抛弃，放弃\nability\nabundant\tadj.大量的',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '已识别 ${lines.length} 行 · 带释义 $withDefinition · 仅单词 $onlyWord'
              '${invalid > 0 ? ' · 无法识别 $invalid' : ''}',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            if (lines.length > 5000)
              const NoticeBar(
                message: '粘贴了超过 5000 行，解析大约需要几秒，请稍候。',
                severity: NoticeSeverity.info,
              ),
            if (lines.length > remainingCapacity && remainingCapacity > 0)
              NoticeBar(
                message:
                    '超出词书容量：本次 ${lines.length} 行，词书只剩 $remainingCapacity 词的空间。'
                    '预览页会让你显式选择导入前 $remainingCapacity 条，不会静默截断。',
                severity: NoticeSeverity.error,
              ),
            if (remainingCapacity == 0)
              const NoticeBar(
                message: '这本词书已经达到 10000 词上限，无法继续导入。',
                severity: NoticeSeverity.error,
              ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.errorContainer.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _error!,
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onErrorContainer,
                      ),
                    ),
                    Row(
                      children: [
                        if (_error!.contains('没有解析出任何单词'))
                          TextButton(
                            onPressed: () =>
                                setState(() => _showRaw = !_showRaw),
                            child: const Text('查看原始内容'),
                          ),
                        TextButton(
                          onPressed: () => setState(() => _error = null),
                          child: const Text('知道了'),
                        ),
                      ],
                    ),
                    if (_showRaw)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(8),
                        color: Colors.white,
                        child: Text(
                          _controller.text,
                          style: const TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _parsing ? null : _parse,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              child: _parsing
                  ? const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        SizedBox(width: 8),
                        Text('正在解析…'),
                      ],
                    )
                  : const Text('解析并预览'),
            ),
            const SizedBox(height: 12),
            Text(
              '格式说明：一行一个单词；可用「单词|释义」或「单词 + Tab + 释义」自带释义。'
              '只有单词也可以，会自动用内置词库补释义。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
