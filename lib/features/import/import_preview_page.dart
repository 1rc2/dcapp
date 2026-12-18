import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../domain/entities/word_definition.dart';
import '../../domain/import/import_models.dart';
import '../../domain/import/import_preview_editor.dart';
import '../common/source_tag.dart';
import '../common/status_views.dart';
import '../ai/ai_guide.dart';
import 'import_flow_args.dart';

enum _PreviewFilter { all, pending, missing, duplicate }

/// P06 导入预览：编辑、删行、自动去重、跳过书内重复，确认后才写入。
class ImportPreviewPage extends ConsumerStatefulWidget {
  const ImportPreviewPage({super.key, required this.args});

  final ImportPreviewArgs args;

  @override
  ConsumerState<ImportPreviewPage> createState() => _ImportPreviewPageState();
}

class _ImportPreviewPageState extends ConsumerState<ImportPreviewPage> {
  static const _editor = ImportPreviewEditor();
  late ImportPreview _preview;
  _PreviewFilter _filter = _PreviewFilter.all;
  bool _committing = false;
  bool _allowPop = false;

  @override
  void initState() {
    super.initState();
    _preview = widget.args.preview;
  }

  List<PreviewRow> get _selected => _preview.rows
      .where((row) => row.selected && row.importable)
      .toList(growable: false);

  int get _skippedBook => _preview.rows
      .where((row) => row.importable && row.duplicateInBook && !row.selected)
      .length;

  int _countBy(DefinitionSource source) => _selected
      .where((row) => !row.missingDefinition && row.definitionSource == source)
      .length;

  int get _missing => _selected.where((row) => row.missingDefinition).length;

  Future<void> _confirmExit() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃本次导入？'),
        content: Text('本次导入的 ${_preview.rows.length} 条还没写入，退出就没了。'),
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

  Future<void> _editRow(PreviewRow row) async {
    final text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _PreviewEditSheet(row: row),
    );
    if (text == null) return;
    setState(
      () => _preview = _editor.updateDefinition(_preview, row.line, text),
    );
  }

  void _deleteRow(PreviewRow row) {
    final before = _preview;
    setState(() => _preview = _editor.deleteRow(_preview, row.line));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('已删除 1 行'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () => setState(() => _preview = before),
          ),
        ),
      );
  }

  Future<void> _dedupe() async {
    final conflicts = _editor.conflictingUserGroups(_preview);
    if (conflicts > 0) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('有释义不一致的重复词'),
          content: Text(
            '有 $conflicts 组重复词的用户释义内容不同。默认保留一条为主释义，其余作为补充释义并存展示，不覆盖任何内容。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('合并（并存展示）'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    }
    final beforeCount = _preview.rows.length;
    final merged = _editor.autoDedupe(_preview);
    if (!mounted) return;
    setState(() => _preview = merged);
    final removed = beforeCount - merged.rows.length;
    showToast(
      context,
      removed == 0 ? '没有可合并的重复行' : '已合并 $removed 行重复；释义已并存，重复的来源只保留一条。',
    );
  }

  Future<void> _commit() async {
    final selected = _selected;
    if (selected.isEmpty) return;
    final remaining = 10000 - widget.args.existingWords;
    var preview = _preview;

    if (selected.length > remaining) {
      final limit = remaining < 0 ? 0 : remaining;
      final dropped = selected.skip(limit).toList(growable: false);
      final lineHint = dropped.take(5).map((row) => row.line).join('、');
      final more = dropped.length > 5 ? ' 等' : '';
      final proceed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('超出单本词书上限'),
          content: Text(
            '这本词书加满只能有 10000 词，本次会超出 ${dropped.length} 条。'
            '超出的行（第 $lineHint$more 行）不会导入，行号可在预览里核对。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: limit == 0 ? null : () => Navigator.pop(context, true),
              child: Text('只导入前 $limit 条'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
      final keep = selected.take(limit).map((row) => row.line).toSet();
      preview = preview.copyWith(
        rows: preview.rows
            .map(
              (row) => row.importable
                  ? row.copyWith(selected: keep.contains(row.line))
                  : row,
            )
            .toList(growable: false),
      );
      setState(() => _preview = preview);
    }

    setState(() => _committing = true);
    try {
      final result = await ref
          .read(importCommitServiceProvider)
          .commit(wordBookId: widget.args.bookId, preview: preview);
      if (!mounted) return;
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(studySummaryProvider);
      ref.invalidate(bookOverviewProvider(widget.args.bookId));
      context.pushReplacement(
        '/import/${widget.args.bookId}/result',
        extra: ImportResultArgs(
          result: result,
          preview: preview,
          bookId: widget.args.bookId,
          bookName: widget.args.bookName,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('写入词书时出错'),
          content: Text('这次写入已整体回滚，词书没有留下半份数据。\n\n$error'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(context);
                _commit();
              },
              child: const Text('重试'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _committing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _selected;
    final user = _countBy(DefinitionSource.userImport);
    final dict = _countBy(DefinitionSource.localDict);
    final missing = _missing;
    final batchDuplicates = _preview.rows
        .where((row) => row.selected && row.importable && row.duplicateInBatch)
        .length;

    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _confirmExit();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('预览 · ${widget.args.bookName}'),
          actions: [
            TextButton(
              onPressed: () async {
                final ok = await requireAiConfigured(
                  context,
                  ref,
                  action: '用 AI 补释义',
                );
                if (ok && context.mounted) {
                  showToast(context, 'AI 补释义还没接通；现在可以导入后在「缺失」筛选里手动补齐。');
                }
              },
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSurfaceVariant,
              ),
              child: const Text('AI 补释义'),
            ),
          ],
        ),
        body: _preview.rows.isEmpty
            ? EmptyState(
                icon: Icons.inbox_outlined,
                title: '没有可导入的单词',
                message: '回去检查一下内容格式吧。',
                primaryLabel: '返回修改',
                onPrimary: () => Navigator.pop(context),
              )
            : Column(
                children: [
                  _StatsBar(
                    total: _preview.rows.length,
                    user: user,
                    dict: dict,
                    missing: missing,
                    duplicate: batchDuplicates,
                    skippedBook: _skippedBook,
                    unitCount: _preview.stats.unitCount,
                    sectionCount: _preview.stats.sectionCount,
                  ),
                  if (_preview.mode == ImportMode.pdf &&
                      _preview.declaredCount != null &&
                      _preview.declaredCount != _preview.rows.length)
                    NoticeBar(
                      message:
                          '识别 ${_preview.rows.length} 词，页眉标注 ${_preview.declaredCount} 词，'
                          '请核对是否有缺漏或重复。',
                      severity: NoticeSeverity.warning,
                    ),
                  if (_preview.mode == ImportMode.pdf)
                    const NoticeBar(
                      message: '来自 PDF 文本层：单元按页眉识别；小节只有在页内出现标题行时才切分。',
                      severity: NoticeSeverity.info,
                    ),
                  if (_preview.ignoredLongSeparators > 0)
                    const NoticeBar(
                      message: '检测到长分隔线，但按规则判定为词条分隔：长线按词条分隔处理，不切分单元。',
                      severity: NoticeSeverity.warning,
                    ),
                  if (widget.args.existingWords + selected.length > 10000)
                    NoticeBar(
                      message:
                          '这本词书加满只能有 10000 词，本次超出 '
                          '${widget.args.existingWords + selected.length - 10000} 条，确认时会让你选择。',
                      severity: NoticeSeverity.error,
                    ),
                  SizedBox(
                    height: 44,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: [
                        for (final filter in const [
                          (_PreviewFilter.all, '全部'),
                          (_PreviewFilter.pending, '待处理'),
                          (_PreviewFilter.missing, '缺失'),
                          (_PreviewFilter.duplicate, '重复'),
                        ])
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(filter.$2),
                              selected: _filter == filter.$1,
                              onSelected: (_) =>
                                  setState(() => _filter = filter.$1),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                      itemCount: _visibleRows.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final row = _visibleRows[index];
                        return _PreviewRowTile(
                          row: row,
                          onEdit: () => _editRow(row),
                          onDelete: () => _deleteRow(row),
                          onToggle: (value) => setState(
                            () => _preview = _editor.setSelected(
                              _preview,
                              row.line,
                              value,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
        bottomNavigationBar: _preview.rows.isEmpty
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _dedupe,
                          child: const Text('自动去重'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: FilledButton(
                          onPressed: selected.isEmpty || _committing
                              ? null
                              : _commit,
                          child: _committing
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text('确认导入 ${selected.length} 条'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  List<PreviewRow> get _visibleRows {
    final rows = _preview.rows;
    return switch (_filter) {
      _PreviewFilter.all => rows,
      _PreviewFilter.pending =>
        rows
            .where(
              (row) =>
                  row.missingDefinition ||
                  row.duplicateInBook ||
                  row.duplicateInBatch,
            )
            .toList(),
      _PreviewFilter.missing =>
        rows.where((row) => row.missingDefinition).toList(),
      _PreviewFilter.duplicate =>
        rows
            .where((row) => row.duplicateInBatch || row.duplicateInBook)
            .toList(),
    };
  }
}

class _StatsBar extends StatelessWidget {
  const _StatsBar({
    required this.total,
    required this.user,
    required this.dict,
    required this.missing,
    required this.duplicate,
    required this.skippedBook,
    required this.unitCount,
    required this.sectionCount,
  });

  final int total;
  final int user;
  final int dict;
  final int missing;
  final int duplicate;
  final int skippedBook;
  final int unitCount;
  final int sectionCount;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '共 $total 条 · 我的释义 $user · 词库补全 $dict · 缺失 $missing · 重复 $duplicate',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          Text(
            '识别到 $unitCount 个单元 / $sectionCount 个小节；单元小节只影响分组展示，学习顺序仍按文件先后。',
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 2),
          Text(
            '与词书已有词重复 $skippedBook 条，默认跳过；缺失释义的词会写入但暂不进入刷题。',
            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _PreviewRowTile extends StatelessWidget {
  const _PreviewRowTile({
    required this.row,
    required this.onEdit,
    required this.onDelete,
    required this.onToggle,
  });

  final PreviewRow row;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (row.hasError) {
      return Container(
        color: scheme.errorContainer.withValues(alpha: 0.25),
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 54,
              child: Text(
                '第 ${row.line} 行',
                style: TextStyle(fontSize: 11, color: scheme.error),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '这一行不会被导入。',
                    style: TextStyle(fontSize: 13, color: scheme.error),
                  ),
                  Text(
                    row.issues
                        .map((issue) => issue.raw)
                        .where((raw) => raw.isNotEmpty)
                        .join(' '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline, size: 18),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 54,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '第 ${row.line} 行',
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (row.duplicateInBatch)
                  Text(
                    '🟡 同批重复',
                    style: TextStyle(
                      fontSize: 10,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        row.word,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (row.duplicateInBook) ...[
                      const SizedBox(width: 6),
                      Text(
                        '🟡 词书已有',
                        style: TextStyle(
                          fontSize: 10,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                if (row.missingDefinition)
                  Text(
                    '🔴 释义缺失，请手动编辑（该词不会排入刷题，直到补上释义）',
                    style: TextStyle(fontSize: 12, color: scheme.error),
                  )
                else
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    runSpacing: 2,
                    children: [
                      Text(
                        row.definition!,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight:
                              row.definitionSource ==
                                  DefinitionSource.userImport
                              ? FontWeight.w700
                              : FontWeight.w400,
                        ),
                      ),
                      if (row.definitionSource != null)
                        SourceTag(source: row.definitionSource!),
                      if (row.supplements.isNotEmpty)
                        Text(
                          '+${row.supplements.length} 条补充',
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                if (row.duplicateInBook)
                  Row(
                    children: [
                      Checkbox(
                        value: row.selected,
                        onChanged: (value) => onToggle(value ?? false),
                        visualDensity: VisualDensity.compact,
                      ),
                      Text(
                        '仍然插入',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          IconButton(
            onPressed: onEdit,
            icon: const Icon(Icons.edit_outlined, size: 18),
          ),
          IconButton(
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline, size: 18),
          ),
        ],
      ),
    );
  }
}

class _PreviewEditSheet extends StatefulWidget {
  const _PreviewEditSheet({required this.row});

  final PreviewRow row;

  @override
  State<_PreviewEditSheet> createState() => _PreviewEditSheetState();
}

class _PreviewEditSheetState extends State<_PreviewEditSheet> {
  late final TextEditingController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.row.definition ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.row.word,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            maxLines: 3,
            maxLength: 200,
            autofocus: true,
            decoration: InputDecoration(
              labelText: '释义',
              hintText: '例如：v.抛弃，放弃',
              errorText: _error,
            ),
          ),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: () {
                    final text = _controller.text.trim();
                    if (text.isEmpty) {
                      setState(() => _error = '释义不能全是空格。');
                      return;
                    }
                    Navigator.pop(context, text);
                  },
                  child: const Text('保存'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
