import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/ai_providers.dart';
import '../../domain/ai/ai_memory.dart';
import '../common/status_views.dart';

/// 本地记忆页：查看 AI 会收到什么、清除单项或全部。
///
/// 记忆只存本机；注入时走 [MemoryDigestBuilder] 的有界摘要，
/// 页面上直接展示这份摘要，用户能判断到底发出去了多少内容。
class AiMemoryPage extends ConsumerWidget {
  const AiMemoryPage({super.key});

  Future<void> _clearAll(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清除全部记忆？'),
        content: const Text(
          '清除后 AI 不再记得此前的学习摘要与建议反馈；'
          '学习统计、词书进度和错词本都不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('清除全部'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(aiMemoryRepositoryProvider).clearAll();
    ref.invalidate(aiMemoryItemsProvider);
    ref.invalidate(aiMemoryDigestProvider);
    if (context.mounted) showToast(context, '已清除全部本地记忆。');
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    AiMemoryItem item,
  ) async {
    await ref.read(aiMemoryRepositoryProvider).delete(item.id);
    ref.invalidate(aiMemoryItemsProvider);
    ref.invalidate(aiMemoryDigestProvider);
    if (context.mounted) showToast(context, '已清除「${item.title}」。');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(aiMemoryItemsProvider);
    final digest = ref.watch(aiMemoryDigestProvider);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('本地记忆'),
        actions: [
          TextButton(
            key: const ValueKey('memory-clear-all'),
            onPressed: items.maybeWhen(
              data: (value) => value.isEmpty ? null : () => _clearAll(context, ref),
              orElse: () => null,
            ),
            child: const Text('清除全部'),
          ),
        ],
      ),
      body: items.when(
        loading: () => const ListSkeleton(count: 3),
        error: (error, stack) => ErrorBlock(
          message: '记忆读取失败。',
          details: error,
          onRetry: () => ref.invalidate(aiMemoryItemsProvider),
        ),
        data: (value) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(
                  '记忆只保存在本机。调用 AI 时只发送下面这份压缩摘要（有长度上限），'
                  '不会上传完整对话、词书原文或 API Key。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            _DigestCard(digest: digest),
            const SizedBox(height: 8),
            if (value.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '还没有记忆',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '学几局并生成一次 AI 分析后，这里会出现学习摘要、薄弱项与建议反馈。',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              for (final kind in AiMemoryKind.values)
                if (value.any((item) => item.kind == kind)) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 12, 0, 4),
                    child: Text(
                      kind.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                  Card(
                    child: Column(
                      children: [
                        for (final item in value.where((item) => item.kind == kind))
                          ListTile(
                            dense: true,
                            title: Text(item.title),
                            subtitle: Text(
                              '${item.content}\n${_date(item.updatedAt)} 更新',
                              style: const TextStyle(fontSize: 12, height: 1.4),
                            ),
                            isThreeLine: true,
                            trailing: IconButton(
                              tooltip: '清除这一条',
                              onPressed: () => _delete(context, ref, item),
                              icon: const Icon(Icons.delete_outline, size: 20),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
          ],
        ),
      ),
    );
  }

  static String _date(DateTime value) {
    String two(int number) => number.toString().padLeft(2, '0');
    return '${value.month}-${two(value.day)} ${two(value.hour)}:${two(value.minute)}';
  }
}

class _DigestCard extends StatelessWidget {
  const _DigestCard({required this.digest});

  final AsyncValue<String> digest;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: digest.when(
          loading: () => const Text('正在整理摘要…'),
          error: (error, stack) => Text(
            '摘要读取失败：$error',
            style: TextStyle(color: scheme.error, fontSize: 12),
          ),
          data: (text) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    '将发送给 AI 的摘要',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  Text(
                    '${text.length} 字 / 上限 ${MemoryDigestBuilder.defaultMaxChars}',
                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (text.trim().isEmpty)
                Text(
                  '当前没有可发送的记忆（未学习或已清除），调用 AI 时不会附带记忆。',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                )
              else
                SelectableText(
                  text,
                  style: const TextStyle(fontSize: 12, height: 1.5),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
