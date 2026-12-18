import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/feature_providers.dart';
import '../common/status_views.dart';

/// P03 导入入口：三种方式都先进入预览，确认后才写入。
class ImportEntryPage extends ConsumerWidget {
  const ImportEntryPage({super.key, required this.bookId});

  final String bookId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(bookOverviewProvider(bookId));
    return Scaffold(
      appBar: AppBar(title: const Text('导入词书')),
      body: overview.when(
        loading: () => const ListSkeleton(count: 2),
        error: (error, stack) => ErrorBlock(
          message: '词书信息读取失败。',
          details: error,
          onRetry: () => ref.invalidate(bookOverviewProvider(bookId)),
        ),
        data: (data) {
          if (data == null) {
            return const EmptyState(
              icon: Icons.menu_book_outlined,
              title: '词书不存在',
              message: '请返回词书列表重新选择。',
            );
          }
          final remaining = 10000 - data.stats.total;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '导入到「${data.book.name}」',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '当前 ${data.stats.total} 词，本次最多还能导入 ${remaining < 0 ? 0 : remaining} 词。',
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (remaining <= 0)
                const NoticeBar(
                  message: '这本词书已经达到 10000 词上限，无法继续导入。',
                  severity: NoticeSeverity.error,
                ),
              const SizedBox(height: 8),
              const Text(
                '四种方式都会先进预览页，确认后才写入。',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 16),
              _ModeCard(
                icon: Icons.content_paste,
                title: '粘贴文本',
                subtitle: '一行一个单词，支持「单词|释义」或 Tab 分隔',
                onTap: remaining <= 0 ? null : () => context.push('/import/$bookId/paste'),
              ),
              const SizedBox(height: 12),
              _ModeCard(
                icon: Icons.description_outlined,
                title: 'TXT 文件',
                subtitle: '支持 UTF-8 / GBK；会先预览再写入',
                onTap: remaining <= 0 ? null : () => context.push('/import/$bookId/file'),
              ),
              const SizedBox(height: 12),
              _ModeCard(
                icon: Icons.table_chart_outlined,
                title: 'Excel 文件',
                subtitle: '支持 .xlsx / .xls；只读第 1 张表的 A、B 列',
                onTap: remaining <= 0 ? null : () => context.push('/import/$bookId/file'),
              ),
              const SizedBox(height: 12),
              _ModeCard(
                icon: Icons.picture_as_pdf_outlined,
                title: 'PDF 词表',
                subtitle: '文字版 PDF（序号｜单词｜释义）；扫描件不支持',
                onTap: remaining <= 0 ? null : () => context.push('/import/$bookId/pdf'),
              ),
              const SizedBox(height: 24),
              Text(
                '第三方词书由你自行准备，请确认其版权；本 App 只在本机解析，不对导入内容负责。',
                style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: ListTile(
        enabled: onTap != null,
        onTap: onTap,
        leading: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: scheme.primaryContainer.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: scheme.primary),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
        trailing: const Icon(Icons.chevron_right),
      ),
    );
  }
}
