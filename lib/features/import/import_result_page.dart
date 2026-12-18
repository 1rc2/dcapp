import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/settings_keys.dart';
import '../../domain/entities/word_definition.dart';
import '../common/status_views.dart';
import 'import_flow_args.dart';

/// P07 导入结果：数字与预览统计一致，有缺失时给出补齐引导。
class ImportResultPage extends ConsumerStatefulWidget {
  const ImportResultPage({super.key, required this.args});

  final ImportResultArgs args;

  @override
  ConsumerState<ImportResultPage> createState() => _ImportResultPageState();
}

class _ImportResultPageState extends ConsumerState<ImportResultPage> {
  bool _undoing = false;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_maybeShowStorageNotice);
  }

  /// 撤销本次导入：软删除这一批词，复习流水与其它词不动。
  Future<void> _undo() async {
    final args = widget.args;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('撤销这次导入？'),
        content: Text(
          '会把这批写入的 ${args.result.insertedItems} 个词标记为删除，'
          '词书里原有的词和复习记录不受影响。撤销后可以重新导入。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('撤销导入'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _undoing = true);
    try {
      await ref
          .read(importCommitServiceProvider)
          .undo(args.result.sessionId);
      if (!mounted) return;
      ref.invalidate(booksOverviewProvider);
      ref.invalidate(studySummaryProvider);
      ref.invalidate(bookOverviewProvider(args.bookId));
      showToast(context, '已撤销这次导入');
      context.go('/books/${args.bookId}');
    } on Object catch (error) {
      if (!mounted) return;
      showToast(context, '撤销失败：$error');
    } finally {
      if (mounted) setState(() => _undoing = false);
    }
  }

  Future<void> _maybeShowStorageNotice() async {
    final settings = ref.read(settingsRepositoryProvider);
    final shown = await settings.readBool(SettingKeys.storageNoticeShown, fallback: false);
    if (shown || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('数据只存在这台设备'),
        content: const Text('词书、学习进度和统计都保存在本机。卸载 App 会一起删除，建议定期在设置里导出备份。'),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('知道了')),
        ],
      ),
    );
    await settings.write(SettingKeys.storageNoticeShown, '1');
  }

  @override
  Widget build(BuildContext context) {
    final args = widget.args;
    final rows = args.preview.importableRows;
    final user = rows
        .where((row) => !row.missingDefinition && row.definitionSource == DefinitionSource.userImport)
        .length;
    final dict = rows
        .where((row) => !row.missingDefinition && row.definitionSource == DefinitionSource.localDict)
        .length;
    final missing = rows.where((row) => row.missingDefinition).length;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('导入结果'),
        automaticallyImplyLeading: false,
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 16),
          Icon(Icons.check_circle, size: 64, color: scheme.primary),
          const SizedBox(height: 16),
          Text(
            '已导入 ${args.result.insertedItems} 词到「${args.bookName}」',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _Metric(label: '我的释义', value: user),
              _Metric(label: '词库补全', value: dict),
              _Metric(label: '缺失', value: missing),
            ],
          ),
          if (missing > 0)
            NoticeBar(
              message: '还有 $missing 个词没有释义，它们暂时不会出现在刷题里。现在补一下？',
              actionLabel: '去补齐',
              onAction: () => context.go('/books/${args.bookId}?filter=missing'),
            ),
          if (args.result.skippedRows > 0)
            NoticeBar(
              message: '有 ${args.result.skippedRows} 条被跳过（词书已有重复或未勾选），没有写入。',
              severity: NoticeSeverity.info,
            ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: missing > 0
                ? () => context.go('/books/${args.bookId}?filter=missing')
                : () => context.go('/books/${args.bookId}'),
            child: Text(missing > 0 ? '补齐 $missing 个缺失释义' : '查看词书'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () => context.go('/plan'),
            child: const Text('开始设置计划'),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => context.go('/books'),
            child: const Text('返回词书列表'),
          ),
          TextButton(
            onPressed: _undoing ? null : _undo,
            child: Text(_undoing ? '正在撤销…' : '撤销这次导入'),
          ),
          const SizedBox(height: 8),
          ExpansionTile(
            title: const Text('查看导入明细', style: TextStyle(fontSize: 13)),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '写入 ${args.result.insertedItems} 词，'
                  '释义 ${args.result.insertedDefinitions} 条，'
                  '跳过 ${args.result.skippedRows} 条，'
                  '用时 ${args.result.elapsed.inMilliseconds}ms。',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text('$value', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        Text(label, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ],
    );
  }
}
