import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/di/ai_providers.dart';
import '../../domain/ai/ai_availability.dart';
import '../common/status_views.dart';
import 'ai_guide.dart';

/// 设置页 AI 工具区：先讲清三种状态（未配置 / Key 读取失败需重填 / 已配置），
/// 再给出三个入口。无 Key 时入口只是引导，不显示成故障。
class AiToolsSection extends ConsumerWidget {
  const AiToolsSection({super.key, required this.availability});

  final AiAvailability availability;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final ready = availability.ready;

    return Column(
      children: [
        if (ready)
          ListTile(
            leading: const Icon(Icons.check_circle_outline, color: Color(0xFF2E7D32)),
            title: const Text('AI 已配置'),
            subtitle: Text(availability.headline),
            trailing: TextButton(
              onPressed: () async {
                await context.push('/settings/ai');
                ref.invalidate(aiAvailabilityProvider);
              },
              child: const Text('修改'),
            ),
          )
        else
          NoticeBar(
            message: '${availability.headline}：${availability.missingReason}'
                '${availability.needsReentry ? '（换机恢复或改锁屏会导致安全存储失效，需要重填。）' : ''}'
                '配置后可用 AI 对话与阅读测试；不配也能正常背单词。',
            severity: availability.needsReentry
                ? NoticeSeverity.warning
                : NoticeSeverity.info,
            actionLabel: availability.actionLabel,
            onAction: () async {
              await context.push('/settings/ai');
              ref.invalidate(aiAvailabilityProvider);
            },
          ),
        ListTile(
          leading: Icon(
            Icons.forum_outlined,
            color: ready ? null : scheme.onSurfaceVariant,
          ),
          title: Text(
            'AI 对话',
            style: TextStyle(color: ready ? null : scheme.onSurfaceVariant),
          ),
          subtitle: Text(
            ready
                ? '问单词辨析、例句、语法；流式回答，可停止与重试。'
                : '需要先配置 AI；点开会有引导，不影响背单词。',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.push('/ai/chat'),
        ),
        ListTile(
          leading: Icon(
            Icons.article_outlined,
            color: ready ? null : scheme.onSurfaceVariant,
          ),
          title: Text(
            'AI 阅读测试',
            style: TextStyle(color: ready ? null : scheme.onSurfaceVariant),
          ),
          subtitle: Text(
            ready
                ? '用已学词生成短文和题目，结果只记录阅读测试，不影响复习计划。'
                : '需要先配置 AI；点开会有引导。',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.push('/ai/reading'),
        ),
        ListTile(
          leading: Icon(
            Icons.quiz_outlined,
            color: ready ? null : scheme.onSurfaceVariant,
          ),
          title: Text(
            'AI 检验（出题 / 掌握度 / 诊断）',
            style: TextStyle(color: ready ? null : scheme.onSurfaceVariant),
          ),
          subtitle: const Text('还在开发中。本版先提供 AI 对话与阅读测试。'),
          trailing: const Text('未开放'),
          onTap: () async {
            final ok = await requireAiConfigured(
              context,
              ref,
              action: '用 AI 检验',
            );
            if (ok && context.mounted) {
              showToast(context, 'AI 检验还在开发中，可以先试试「AI 对话」和「AI 阅读测试」。');
            }
          },
        ),
      ],
    );
  }
}
