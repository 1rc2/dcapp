import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/ai_providers.dart';
import '../../domain/ai/ai_availability.dart';
import '../common/status_views.dart';

/// 底部第四个 tab：AI 首页。
///
/// 只做两件事：把当前配置状态说清楚（未配置 / Key 读取失败 / 已配置），
/// 给出两个主入口（对话 / 阅读测试）。未配置时入口仍可点，进去是引导页。
class AiHomePage extends ConsumerWidget {
  const AiHomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final availability = ref.watch(aiAvailabilityProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('AI')),
      body: availability.when(
        loading: () => const ListSkeleton(count: 2),
        error: (error, stack) => ErrorBlock(
          message: 'AI 配置读取失败。',
          details: error,
          onRetry: () => ref.invalidate(aiAvailabilityProvider),
        ),
        data: (value) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            _StatusCard(availability: value),
            const SizedBox(height: 16),
            _EntryCard(
              icon: Icons.insights_outlined,
              title: 'AI 分析',
              subtitle: '真实用时、题型正确率与计划进度（本地统计）；'
                  '配置 AI 后附加诊断、薄弱项与节奏建议，可导出。',
              ready: value.ready,
              onTap: () => context.push('/ai/analysis'),
            ),
            const SizedBox(height: 12),
            _EntryCard(
              icon: Icons.forum_outlined,
              title: 'AI 对话',
              subtitle: value.ready
                  ? '问单词辨析、例句、语法；流式回答，可停止与重试。'
                  : '未配置也可以点开看看；会先带你完成配置。',
              ready: value.ready,
              onTap: () => context.push('/ai/chat'),
            ),
            const SizedBox(height: 12),
            _EntryCard(
              icon: Icons.article_outlined,
              title: '阅读测试',
              subtitle: value.ready
                  ? '用已学词生成短文和题目，结果只记录阅读测试，不影响复习计划。'
                  : '未配置也可以点开看看；会先带你完成配置。',
              ready: value.ready,
              onTap: () => context.push('/ai/reading'),
            ),
            const SizedBox(height: 20),
            Text(
              'AI 只读取学习数据：不会改你的词书、释义、复习计划与错词。'
              '没有 Key 或请求失败都不影响导入、刷题、复习和统计。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusCard extends ConsumerWidget {
  const _StatusCard({required this.availability});

  final AiAvailability availability;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    if (availability.ready) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.primaryContainer.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            const Icon(Icons.check_circle_outline, color: Color(0xFF2E7D32)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'AI 已配置',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    availability.headline,
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () async {
                await context.push('/settings/ai');
                ref.invalidate(aiAvailabilityProvider);
              },
              child: const Text('修改'),
            ),
          ],
        ),
      );
    }

    return NoticeBar(
      message: '${availability.headline}：${availability.missingReason}'
          '${availability.needsReentry ? '（换机恢复或改锁屏会导致安全存储失效，需要重填。）' : ''}',
      severity: availability.needsReentry
          ? NoticeSeverity.warning
          : NoticeSeverity.info,
      actionLabel: availability.actionLabel,
      onAction: () async {
        await context.push('/settings/ai');
        ref.invalidate(aiAvailabilityProvider);
      },
    );
  }
}

class _EntryCard extends StatelessWidget {
  const _EntryCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.ready,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool ready;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: CircleAvatar(
          backgroundColor: ready
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          child: Icon(
            icon,
            color: ready ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
          ),
        ),
        title: Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: ready ? null : scheme.onSurfaceVariant,
          ),
        ),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}

/// tab 下标计算：给路由与测试共用，避免「第四个 tab 点不到」这类回归。
int tabIndexFor(String location) {
  if (location.startsWith('/plan')) return 1;
  if (location.startsWith('/stats')) return 2;
  if (location.startsWith('/ai')) return 3;
  return 0;
}
